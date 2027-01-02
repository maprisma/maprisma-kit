/// Installation metadata used to identify the running app and its manager.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../files/paths.dart' show xdgStateHome;
import 'models.dart';
import 'version.dart';

Map<String, dynamic>? _readObject(String path, int maxBytes) {
  try {
    if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) return null;
    final file = File(path).openSync();
    try {
      final bytes = file.readSync(maxBytes + 1);
      if (bytes.length > maxBytes) return null;
      final data = jsonDecode(utf8.decode(bytes));
      return data is Map<String, dynamic> ? data : null;
    } finally {
      file.closeSync();
    }
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

/// Reads Flutter's build metadata beside the executable, including inside
/// an AppImage. A development run or an older bundle may have no manifest.
String readInstalledAppVersion({required String fallback, String? executable}) {
  if (!Platform.isLinux && !Platform.isWindows) return fallback;
  final dir = p.dirname(executable ?? Platform.resolvedExecutable);
  final data = _readObject(p.join(dir, 'data', 'flutter_assets', 'version.json'), 4096);
  final version = data?['version'];
  if (version is! String || SemVer.tryParse(version) == null) return fallback;
  return version.trim();
}

/// A local receipt must identify this executable. Never dispatch a system
/// package to Settings unless it is the supported maprisma-bin installation.
bool settingsManagesApp(UpdateApp app, String exe, InstallMode mode, Map<String, String> env) {
  if (mode != InstallMode.userTarball && mode != InstallMode.system) return false;
  final id = app.catalogId;
  final path = p.join(xdgStateHome(env), 'maprisma-settings', 'installed', '$id.json');
  final receipt = _readObject(path, 1024 * 1024);
  if (receipt == null || receipt['id'] != id || receipt['schema'] != 1) return false;
  if (mode == InstallMode.system) {
    final package = receipt['package'];
    if (id != 'maprisma' ||
        exe != '/usr/lib/maprisma/maprisma' ||
        package is! Map ||
        package['name'] != 'maprisma-bin') {
      return false;
    }
  }
  final paths = receipt['paths'];
  return paths is List && paths.any((entry) => entry is Map && entry['path'] == exe);
}

enum WindowsInstall { installer, managed, portable }

const windowsReceipt = '.maprisma-settings.json';

/// Restrict automatic updates to recognized Flutter bundles. Managed updates
/// additionally require an exact receipt and layout, never just a marker file.
final class WindowsTarget {
  WindowsTarget._(this.kind, this.exe, this.repo, this.asset, this.root);

  final WindowsInstall kind;
  final String exe;
  final String repo;
  final String asset;
  final Directory root;

  static WindowsTarget? detect(UpdateApp app, String exe, Map<String, String> env) {
    final local = env['LOCALAPPDATA'];
    if (local == null || !p.isAbsolute(local) || !p.isAbsolute(exe)) return null;
    final repo = app.repo?.split('/').last;
    if (!const {'settings', 'maprisma', 'ai-monitor', 'radio', 'mail', 'chords'}.contains(repo) ||
        repo == null ||
        app.repo != 'maprisma/$repo') {
      return null;
    }
    final name = repo == 'maprisma' ? 'maprisma' : 'maprisma_${repo.replaceAll('-', '_')}';
    if (p.basename(exe).toLowerCase() != '$name.exe') return null;
    final dir = p.dirname(exe);
    bool regular(String file) =>
        FileSystemEntity.typeSync(p.join(dir, file), followLinks: false) == FileSystemEntityType.file;
    if (!regular(p.basename(exe)) || !regular('flutter_windows.dll') || !regular(p.join('data', 'app.so'))) return null;
    final apps = Directory(p.join(local, 'Maprisma', 'Settings', 'Apps'));
    final zip = '${app.assetPrefix}-Windows-x64.zip';
    if (p.equals(dir, p.join(apps.path, repo))) {
      final receipt = _readObject(p.join(dir, windowsReceipt), 4096);
      if (receipt?['repo'] != repo ||
          receipt?['tag'] != 'v${SemVer.tryParse(app.version)?.normalized}' ||
          FileSystemEntity.typeSync(dir, followLinks: false) != FileSystemEntityType.directory ||
          FileSystemEntity.typeSync(apps.path, followLinks: false) != FileSystemEntityType.directory) {
        return null;
      }
      return WindowsTarget._(WindowsInstall.managed, exe, repo, zip, apps);
    }
    if (p.isWithin(apps.path, dir) || regular(windowsReceipt)) return null;
    if (regular('unins000.exe') && regular('unins000.dat')) {
      return WindowsTarget._(
        WindowsInstall.installer,
        exe,
        repo,
        '${app.assetPrefix}-Setup-Windows-x64.exe',
        Directory(p.join(local, 'Maprisma', 'Updates')),
      );
    }
    return WindowsTarget._(
      WindowsInstall.portable,
      exe,
      repo,
      zip,
      Directory(p.join(local, 'Maprisma', 'Portable', repo)),
    );
  }
}
