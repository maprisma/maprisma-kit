/// Stage verified Windows updates without modifying a running application.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'appimage_swap.dart';
import 'installed.dart';
import 'models.dart';
import 'network.dart';
import 'version.dart';

final class WindowsUpdate {
  WindowsUpdate(this.work, this.parameters);
  final Directory work;
  final Map<String, String> parameters;
}

Future<WindowsUpdate> stageWindowsUpdate({
  required WindowsTarget target,
  required String version,
  required String current,
  required String expectedSha256,
  required int size,
  required Future<void> Function(void Function(List<int> chunk) writeChunk) streamBody,
  required void Function() onVerifying,
  required void Function() onInstalling,
  SignatureVerifier? verifySignature,
}) async {
  final root = target.root..createSync(recursive: true);
  if (FileSystemEntity.typeSync(root.path, followLinks: false) != FileSystemEntityType.directory) {
    throw UpdateSwapException('unsafe_target', 'Invalid Windows staging directory.');
  }
  final work = root.createTempSync('v$version-');
  try {
    final file = File(p.join(work.path, target.asset));
    final writer = file.openSync(mode: FileMode.writeOnly);
    var received = 0;
    try {
      await streamBody((chunk) {
        received += chunk.length;
        if (received > maxUpdateBinaryBytes || (size > 0 && received > size)) {
          throw UpdateSwapException('asset_too_large', 'Windows package exceeds the declared size.');
        }
        writer.writeFromSync(chunk);
      });
      writer.flushSync();
    } finally {
      writer.closeSync();
    }
    onVerifying();
    final digest = (await sha256.bind(file.openRead()).first).toString();
    if (received == 0 || (size > 0 && received != size) || !constantTimeEqualsHex(digest, expectedSha256)) {
      throw UpdateSwapException('checksum_mismatch', 'Windows package failed SHA-256 verification.');
    }
    if (verifySignature != null && !await verifySignature(utf8.encode('$digest  ${target.asset}\n'), null)) {
      throw UpdateSwapException('signature_invalid', 'Windows package signature verification failed.');
    }

    onInstalling();
    final args = {
      'MP_UPDATE_PID': '$pid',
      'MP_UPDATE_KIND': target.kind.name,
      'MP_UPDATE_WORK': work.path,
      'MP_UPDATE_ORIGINAL': p.dirname(target.exe),
      'MP_UPDATE_EXE': p.basename(target.exe),
      'MP_UPDATE_SHA256': digest,
      'MP_UPDATE_FILE': file.path,
    };
    if (target.kind != WindowsInstall.installer) {
      final stage = Directory(p.join(work.path, 'app'))..createSync();
      final path = file.path;
      await _unpackAsync(path, stage.path);
      final exe = p.join(stage.path, p.basename(target.exe));
      final packaged = readInstalledAppVersion(fallback: '', executable: exe);
      if (!File(exe).existsSync() ||
          !File(p.join(stage.path, 'flutter_windows.dll')).existsSync() ||
          !File(p.join(stage.path, 'data', 'app.so')).existsSync() ||
          SemVer.tryParse(packaged)?.normalized != version) {
        throw UpdateSwapException('invalid_package', 'The downloaded bundle does not match this app and version.');
      }
      file.deleteSync();
      if (target.kind == WindowsInstall.managed) {
        final backups = Directory(p.join(root.path, 'Backups'))..createSync();
        if (FileSystemEntity.typeSync(backups.path, followLinks: false) != FileSystemEntityType.directory) {
          throw UpdateSwapException('unsafe_target', 'Invalid Settings backup directory.');
        }
        File(
          p.join(stage.path, windowsReceipt),
        ).writeAsStringSync(jsonEncode({'repo': target.repo, 'tag': 'v$version'}));
        args['MP_UPDATE_BACKUP'] = p.join(backups.path, '${target.repo}-${DateTime.now().microsecondsSinceEpoch}');
        args['MP_UPDATE_CURRENT'] = 'v${SemVer.tryParse(current)!.normalized}';
        args['MP_UPDATE_REPO'] = target.repo;
      }
    }
    return WindowsUpdate(work, args);
  } catch (_) {
    if (work.existsSync()) work.deleteSync(recursive: true);
    rethrow;
  }
}

Future<void> _unpackAsync(String path, String dir) => Isolate.run(() => _unpack(path, dir));

void _unpack(String path, String destination) {
  final input = InputFileStream(path);
  try {
    final files = ZipDecoder().decodeStream(input);
    final names = <String>{};
    var total = 0;
    for (final item in files) {
      final name = item.name.replaceAll('\\', '/').replaceFirst(RegExp(r'/$'), '');
      final parts = name.split('/');
      if (item.isSymbolicLink ||
          !names.add(name.toLowerCase()) ||
          name.toLowerCase() == windowsReceipt ||
          parts.any(
            (part) =>
                part.isEmpty ||
                part.endsWith('.') ||
                part.endsWith(' ') ||
                RegExp(r'[<>:"|?*\x00-\x1f]').hasMatch(part) ||
                RegExp(r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)', caseSensitive: false).hasMatch(part),
          )) {
        throw const FormatException('Unsafe Windows ZIP path.');
      }
      if (!item.isFile) continue;
      total += item.size;
      if (item.size < 0 || item.size > 256 * 1024 * 1024 || total > 1024 * 1024 * 1024 || names.length > 20000) {
        throw const FormatException('Oversized Windows ZIP.');
      }
      final file = File(p.joinAll([destination, ...parts]));
      file.parent.createSync(recursive: true);
      file.createSync(exclusive: true);
      final output = OutputFileStream(file.path);
      try {
        item.writeContent(output);
      } finally {
        output.closeSync();
      }
      if (file.lengthSync() != item.size) throw const FormatException('Invalid Windows ZIP entry.');
    }
  } finally {
    input.closeSync();
  }
}

/// Static script, never interpolate file names or other user data into commands.
/// A separate working directory releases the app folder before the managed swap.
const windowsUpdateScript = r'''
$ErrorActionPreference = 'Stop'
$work = $env:MP_UPDATE_WORK
$current = $env:MP_UPDATE_ORIGINAL
$stage = Join-Path $work 'app'
$backup = $env:MP_UPDATE_BACKUP
$kind = $env:MP_UPDATE_KIND
# Start-Process treats brackets in some paths as wildcards on Windows PowerShell.
function Start-File($file, $folder, $arguments) {
  $info = New-Object System.Diagnostics.ProcessStartInfo
  $info.FileName = $file
  $info.WorkingDirectory = $folder
  $info.Arguments = $arguments
  $info.UseShellExecute = $true
  return [System.Diagnostics.Process]::Start($info)
}
function Start-App($folder) {
  $app = Start-File (Join-Path $folder $env:MP_UPDATE_EXE) $folder ''
  if ($env:GITHUB_ACTIONS -eq 'true') { [void]$app.WaitForExit(3000) }
}
try {
  Set-Location -LiteralPath $work
  $parent = Get-Process -Id $env:MP_UPDATE_PID -ErrorAction SilentlyContinue
  if ($parent -and !$parent.WaitForExit(60000)) { throw 'Close the app before updating.' }
  if ($kind -eq 'installer') {
    $package = $env:MP_UPDATE_FILE
    if ((Get-FileHash -LiteralPath $package -Algorithm SHA256).Hash -ne $env:MP_UPDATE_SHA256) {
      throw 'Windows Setup checksum changed.'
    }
    $dir = '/DIR=' + [char]34 + $current + [char]34
    $setup = Start-File $package $work $dir
    $setup.WaitForExit()
    if ($setup.ExitCode -ne 0) { throw 'Setup did not complete.' }
  } elseif ($kind -eq 'managed') {
    $receipt = Get-Content -LiteralPath (Join-Path $current '.maprisma-settings.json') -Raw | ConvertFrom-Json
    if ($receipt.repo -ne $env:MP_UPDATE_REPO -or $receipt.tag -ne $env:MP_UPDATE_CURRENT) {
      throw 'The installed app changed. Check for updates again.'
    }
    [IO.Directory]::Move($current, $backup)
    try {
      [IO.Directory]::Move($stage, $current)
      try { Start-App $current }
      catch { [IO.Directory]::Move($current, $stage); throw }
    } catch {
      [IO.Directory]::Move($backup, $current)
      throw
    }
  } elseif ($kind -eq 'portable') {
    Start-App $stage
  }
} catch {
  if ($env:GITHUB_ACTIONS -eq 'true') {
    [Console]::Error.WriteLine($_.Exception.Message + $_.ScriptStackTrace)
    exit 1
  }
  Add-Type -AssemblyName System.Windows.Forms
  [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Maprisma Update')
  exit 1
} finally {
  if ($kind -ne 'portable') {
    $container = [IO.Path]::GetDirectoryName($work)
    [Environment]::CurrentDirectory = $container
    Set-Location -LiteralPath $container
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
  }
}
exit 0
''';
