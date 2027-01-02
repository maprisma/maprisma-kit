import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:maprisma_core_kit/net.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:maprisma_core_kit/update.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  const api = 'https://api.github.com/repos/maprisma/radio/releases?per_page=20';
  const base = 'https://github.com/maprisma/radio/releases/download';
  const installer = 'Maprisma-Audio-Atlas-Setup-Windows-x64.exe';
  const zip = 'Maprisma-Audio-Atlas-Windows-x64.zip';
  const exe = 'maprisma_radio.exe';
  const marker = '.maprisma-settings.json';
  late Directory root;
  late Directory bundle;
  late Map<String, Reply> replies;
  late List<int> bytes;
  late String launched;
  late List<String> options;
  late Map<String, String> params;

  setUp(() {
    root = Directory.systemTemp.createTempSync("maprisma test [1] ' ");
    bundle = Directory(p.join(root.path, 'apps', 'radio'));
    replies = {defaultReleasesUrl: Reply(200, '{"rateLimited":true,"repos":{"maprisma/radio":{"version":"v5.0.0"}}}')};
    launched = '';
    params = {};
    options = [];
    bytes = [77, 90, 1, 2, 3];
  });
  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  File create(String name, [String body = 'old']) {
    final f = File(p.join(bundle.path, name))..createSync(recursive: true);
    return f..writeAsStringSync(body);
  }

  Map<String, Object> release(String version, String name, {bool draft = false, String host = base}) {
    final url = '$host/v$version/$name';
    final digest = sha256.convert(bytes);
    replies['$url.sha256'] = Reply(200, '$digest  $name\r\n');
    return {
      'tag_name': 'v$version',
      'draft': draft,
      'assets': [
        {'name': name, 'browser_download_url': url, 'digest': 'sha256:$digest', 'size': bytes.length},
        {'name': '$name.sha256', 'browser_download_url': '$url.sha256'},
      ],
    };
  }

  void publish(String asset) {
    replies[api] = Reply(
      200,
      jsonEncode([
        release('6.0.0', asset, draft: true),
        release('5.0.0', 'Maprisma-Radio-5.0.0-x86_64.AppImage'),
        release('4.0.0', asset, host: 'https://github.com/maprisma/mail/releases/download'),
        release('3.0.0-rc.1', asset),
        release('1.0.1', asset),
        release('2.0.0', asset),
      ]),
    );
  }

  void makeZip({String version = '2.0.0', String? extra}) {
    final archive = Archive()
      ..addFile(
        ArchiveFile.bytes(
          exe,
          Platform.isWindows
              ? File(p.join(Platform.environment['SystemRoot']!, 'System32', 'whoami.exe')).readAsBytesSync()
              : [1],
        ),
      )
      ..addFile(ArchiveFile.string('flutter_windows.dll', 'test'))
      ..addFile(ArchiveFile.string('data/app.so', 'test'))
      ..addFile(ArchiveFile.string('data/flutter_assets/version.json', '{"version":"$version"}'));
    if (extra != null) archive.addFile(ArchiveFile.string(extra, 'bad'));
    bytes = ZipEncoder().encode(archive);
    publish(zip);
  }

  Updater updater({
    bool Function()? canUpdate,
    String version = '1.0.0',
    bool managed = false,
    bool setup = false,
    bool badReceipt = false,
  }) {
    if (managed) {
      bundle = Directory(p.join(root.path, 'Maprisma', 'Settings', 'Apps', 'radio'));
      create(marker, jsonEncode({'repo': badReceipt ? 'mail' : 'radio', 'tag': 'v1.0.0'}));
    }
    if (setup) {
      create('unins000.dat');
      create('unins000.exe');
    }
    create('flutter_windows.dll');
    create(p.join('data', 'app.so'));
    create(p.join('data', 'flutter_assets', 'version.json'), '{"version":"$version"}');
    final path = create(exe).path;
    final controller = Updater(
      UpdateApp(
        id: 'radio',
        repo: 'maprisma/radio',
        assetPrefix: 'Maprisma-Audio-Atlas',
        version: readInstalledAppVersion(fallback: '0.0.0-dev', executable: path),
      ),
      exePath: path,
      canUpdate: canUpdate,
      paths: UpdatePaths(configFile: p.join(root.path, 'updates.json'), cacheDir: p.join(root.path, 'cache')),
      operatingSystem: 'windows',
      environment: {
        'LOCALAPPDATA': root.path,
        'HOME': root.path,
        'SystemRoot': Platform.environment['SystemRoot'] ?? r'C:\Windows',
      },
      fetcher: FakeFetcher(replies, Reply(404, '')),
      downloader: (url, {required maxBytes, required onChunk, onProgress}) async {
        expect(url.toString(), '$base/v2.0.0/${setup ? installer : zip}');
        onChunk(bytes);
      },
      spawnDetached: (cmd, args, env) async {
        launched = cmd;
        options = args;
        params = env;
      },
    );
    addTearDown(controller.dispose);
    return controller;
  }

  Future<void> start(Updater controller) async {
    final status = await controller.checkNow(force: true);
    expect(status.latest?.version, '2.0.0', reason: status.error);
    expect(status.action, UpdateAction.updateNow);
    final events = await controller.updateNow().toList();
    expect(
      events.last,
      isA<UpdateRestarting>(),
      reason: events.whereType<UpdateFailed>().map((e) => '${e.code} ${e.message}').join(),
    );
    expect(launched, isEmpty);
    expect(await controller.relaunch(), isTrue);
    expect(launched, endsWith('powershell.exe'));
    expect(options.last, isNot(contains(root.path)));
  }

  test('selects latest matching stable Windows release and stages a checksum-verified Setup', () async {
    publish(installer);
    final c = updater(setup: true);
    expect(c.windowsInstall, WindowsInstall.installer);
    await start(c);
    expect(params['MP_UPDATE_KIND'], 'installer');
    expect(File(params['MP_UPDATE_FILE']!).readAsBytesSync(), bytes);
  });
  test('download corruption cannot invoke Setup or leave staged payloads', () async {
    publish(installer);
    final c = updater(setup: true);
    await c.checkNow(force: true);
    bytes[0] ^= 1;
    final events = await c.updateNow().toList();
    expect((events.last as UpdateFailed).code, 'checksum_mismatch');
    expect(await c.relaunch(), isFalse);
    expect(Directory(p.join(root.path, 'Maprisma', 'Updates')).listSync(), isEmpty);
  });
  for (final allowFirst in [false, true]) {
    test('busy app blocks update even after download (allow first check: $allowFirst)', () async {
      publish(installer);
      var checks = 0;
      final c = updater(setup: true, canUpdate: () => checks++ == 0 && allowFirst);
      await c.checkNow(force: true);
      expect(((await c.updateNow().toList()).last as UpdateFailed).code, 'busy');
      expect(await c.relaunch(), isFalse);
      expect(launched, isEmpty);
    });
  }
  test('unknown build never advertises an upgrade', () async {
    publish(installer);
    expect((await updater(setup: true, version: '0.0.0-dev').checkNow(force: true)).hasUpdate, isFalse);
  });
  test('a managed receipt for another app never authorizes a swap', () async {
    makeZip();
    final c = updater(managed: true, badReceipt: true);
    expect(c.windowsInstall, isNull);
    expect((await c.checkNow(force: true)).action, UpdateAction.openReleasePage);
  });
  test('portable ZIP runs in a fresh versioned folder without touching original files', () async {
    makeZip();
    await start(updater());
    expect(params['MP_UPDATE_KIND'], 'portable');
    expect(File(p.join(bundle.path, exe)).readAsStringSync(), 'old');
    final updated = p.join(params['MP_UPDATE_WORK']!, 'app', exe);
    expect(readInstalledAppVersion(fallback: '', executable: updated), '2.0.0');
  });
  test('Settings managed ZIP stages a receipt and retains the original until exit', () async {
    makeZip();
    await start(updater(managed: true));
    expect(params['MP_UPDATE_KIND'], 'managed');
    expect(File(p.join(bundle.path, exe)).readAsStringSync(), 'old');
    final updated = File(p.join(params['MP_UPDATE_WORK']!, 'app', marker));
    expect(jsonDecode(updated.readAsStringSync()), {'repo': 'radio', 'tag': 'v2.0.0'});
    expect(p.dirname(params['MP_UPDATE_BACKUP']!), p.join(bundle.parent.path, 'Backups'));
  });
  for (final extra in ['../bad', r'..\bad', 'C:/bad', 'con.txt', 'data/app.so:bad', marker, null]) {
    test('rejects unsafe ZIP entry or wrong embedded version ($extra)', () async {
      makeZip(extra: extra, version: extra == null ? '1.0.1' : '2.0.0');
      final c = updater(managed: true);
      await c.checkNow(force: true);
      expect((await c.updateNow().toList()).last, isA<UpdateFailed>());
      expect(await c.relaunch(), isFalse);
      expect(File(p.join(bundle.path, exe)).readAsStringSync(), 'old');
      expect(bundle.parent.listSync().length, 1);
    });
  }
  if (Platform.isWindows) {
    test('native managed handoff activates the bundle and preserves the previous app', () async {
      makeZip();
      await start(updater(managed: true));
      final result = await Process.run(
        launched,
        options,
        workingDirectory: params['MP_UPDATE_WORK'],
        environment: {...params, 'MP_UPDATE_PID': '2147483647'},
      );
      expect(result.exitCode, 0, reason: '${result.stdout} ${result.stderr}');
      expect(File(p.join(params['MP_UPDATE_BACKUP']!, exe)).readAsStringSync(), 'old');
      expect(readInstalledAppVersion(fallback: '', executable: p.join(bundle.path, exe)), '2.0.0');
    }, timeout: const Timeout(Duration(seconds: 45)));
  }
}
