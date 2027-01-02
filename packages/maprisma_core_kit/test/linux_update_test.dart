@TestOn('linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/net.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:maprisma_core_kit/update.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late UpdatePaths paths;
  late UpdateApp theme;
  late Map<String, String> env;
  late String executable;
  late Map<String, Reply> replies;
  const api = 'https://api.github.com/repos/maprisma/theme/releases/latest';

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('kit-linux-update-');
    paths = UpdatePaths(configFile: '${tmp.path}/updates.json', cacheDir: '${tmp.path}/cache');
    env = {'HOME': tmp.path, 'PATH': '/usr/bin', 'XDG_STATE_HOME': '${tmp.path}/state'};
    executable = '${tmp.path}/.local/lib/maprisma-theme/maprisma-theme';
    theme = UpdateApp(id: 'theme', repo: 'maprisma/theme', assetPrefix: 'Maprisma-Theme', version: '0.8.16');
    replies = {
      defaultCompatFeedUrl: Reply(200, '{"schema":1,"advisories":[]}'),
      defaultReleasesUrl: Reply(200, '{"repos":{"maprisma/theme":{"version":"v0.8.17"}}}'),
    };
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  Updater makeUpdater({UpdateApp? app, DetachedProcessSpawner? spawn, String os = 'linux'}) {
    final updater = Updater(
      app ?? theme,
      paths: paths,
      operatingSystem: os,
      environment: env,
      exePath: executable,
      fetcher: FakeFetcher(replies, Reply(404, '')),
      which: (_) => null,
      processRunner: FakeProcessRunner(),
      spawnDetached: spawn,
    );
    addTearDown(updater.dispose);
    return updater;
  }

  Reply github(String version, {String suffix = 'x86_64.AppImage', bool draft = false}) {
    final name = 'Maprisma-Theme-$version-$suffix';
    return Reply(
      200,
      jsonEncode({
        'tag_name': 'v$version',
        'draft': draft,
        'prerelease': false,
        'assets': [
          {
            'name': name,
            'size': 10,
            'url': 'https://api.github.com/repos/maprisma/theme/releases/assets/1',
            'browser_download_url': 'https://github.com/maprisma/theme/releases/download/v$version/$name',
          },
        ],
      }),
    );
  }

  void receipt(String id, {String? package, String? executablePath}) {
    final file = File('${tmp.path}/state/maprisma-settings/installed/$id.json');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      jsonEncode({
        'schema': 1,
        'id': id,
        if (package != null) 'package': {'name': package},
        'paths': [
          {'path': executablePath ?? executable},
        ],
      }),
    );
    final cli = File('${tmp.path}/.local/bin/maprisma-settings-core');
    cli.createSync(recursive: true);
    Process.runSync('chmod', ['700', cli.path]);
  }

  test('reads the packaged version and rejects missing, malformed or oversized metadata', () {
    final file = File('${File(executable).parent.path}/data/flutter_assets/version.json');
    String read() => readInstalledAppVersion(fallback: '0.8.16', executable: executable);
    expect(read(), '0.8.16');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('{"version":"0.8.19","build_number":"45"}');
    expect(read(), '0.8.19');
    expect(readInstalledAppVersion(fallback: '0.0.0-dev', executable: executable), '0.8.19');
    file.writeAsStringSync('{"version":"bad"}');
    expect(read(), '0.8.16');
    file.writeAsStringSync('{"version":"0.8.12"}${' ' * 4096}');
    expect(read(), '0.8.16');
  });

  test('missing build version never makes a cached or fresh release look newer', () async {
    await makeUpdater().checkNow(force: true);
    final app = UpdateApp(id: 'theme', repo: 'maprisma/theme', assetPrefix: 'Maprisma-Theme', version: '0.0.0-dev');
    final updater = makeUpdater(app: app);
    await updater.start();
    expect(updater.current.hasUpdate, isFalse);
    expect((await updater.checkNow(force: true)).hasUpdate, isFalse);
  });

  test('old, equal, cross-platform and draft releases do not trigger updates', () async {
    replies[defaultReleasesUrl] = Reply(429, '');
    for (final reply in [
      github('0.8.12'),
      github('0.8.16'),
      github('0.8.20', suffix: 'Windows.exe'),
      github('0.8.20', draft: true),
    ]) {
      replies[api] = reply;
      final status = await makeUpdater().checkNow(force: true);
      expect(status.hasUpdate, isFalse);
    }
  });

  test('stale HTTP 200, HTTP failure and missing entry recover from pinned GitHub assets', () async {
    replies[api] = github('0.8.19');
    for (final feed in [
      Reply(200, '{"stale":true,"rateLimited":true,"repos":{"maprisma/theme":{"version":"v0.8.14"}}}'),
      Reply(200, '{"repos":{}}'),
      Reply(503, ''),
      Reply(429, ''),
    ]) {
      replies[defaultReleasesUrl] = feed;
      final status = await makeUpdater().checkNow(force: true);
      expect(status.latest?.version, '0.8.19');
      expect(status.latest?.assets.single.url.host, 'github.com');
      expect(status.error, isNull);
      expect(UpdateStore(paths).readAppCache('theme')?.backoffUntil, isNull);
    }
  });

  test('GitHub rate limits preserve backoff and cached update', () async {
    await makeUpdater().checkNow(force: true);
    replies[defaultReleasesUrl] = Reply(503, '');
    replies[api] = Reply(429, '');
    final status = await makeUpdater().checkNow(force: true);
    expect(status.latest?.version, '0.8.17');
    expect(status.error, isNotNull);
    expect(UpdateStore(paths).readAppCache('theme')?.backoffUntil, isNotNull);
  });

  test('fallback is limited to Windows and Linux', () async {
    replies[defaultReleasesUrl] = Reply(503, '');
    replies[api] = github('0.8.19', suffix: 'Windows.exe');
    expect((await makeUpdater(os: 'macos').checkNow(force: true)).hasUpdate, isFalse);
  });

  test('Settings must own this exact executable, even when PATH omits user bin', () async {
    env['APPIMAGE'] = '/tmp/other.AppImage';
    env['APPDIR'] = '/tmp/other';
    var starts = 0;
    final updater = makeUpdater(
      spawn: (exe, args, child) async {
        starts++;
        expect(exe, '${tmp.path}/.local/bin/maprisma-settings-core');
        expect(args, ['update', 'theme']);
        expect(child['MAPRISMA_UPDATE_FROM_APP'], 'theme');
        expect(child['MAPRISMA_UPDATE_TARGET'], '0.8.17');
        expect(child.containsKey('APPDIR'), isFalse);
        expect(child.containsKey('APPIMAGE'), isFalse);
      },
    );
    receipt('theme', executablePath: '/wrong');
    expect((await updater.checkNow()).action, UpdateAction.openReleasePage);
    await expectLater(updater.launchSettingsUpdate(), throwsStateError);
    receipt('theme');
    expect((await updater.checkNow()).action, UpdateAction.viaSettings);
    await updater.launchSettingsUpdate();
    expect(starts, 1);
    await updater.skip('0.8.17');
    await expectLater(updater.launchSettingsUpdate(), throwsStateError);
  });

  test('only Settings-managed maprisma-bin can update a system package', () async {
    executable = '/usr/lib/maprisma/maprisma';
    final app = UpdateApp(id: 'maprisma', repo: 'maprisma/maprisma', assetPrefix: 'Maprisma', version: '3.2.0');
    replies[defaultReleasesUrl] = Reply(200, '{"repos":{"maprisma/maprisma":{"version":"v3.2.1"}}}');
    final updater = makeUpdater(app: app);
    receipt('maprisma', package: 'other');
    expect((await updater.checkNow()).action, UpdateAction.pacmanHint);
    receipt('maprisma', package: 'maprisma-bin');
    expect((await updater.checkNow()).action, UpdateAction.viaSettings);
  });
}
