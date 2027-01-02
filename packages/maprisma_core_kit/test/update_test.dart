import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:maprisma_core_kit/net.dart';
import 'package:maprisma_core_kit/update.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final class _FakeFetcher implements Fetcher {
  final Map<String, Reply> replies = {};
  final List<String> requestedUrls = [];
  final List<String?> receivedEtags = [];
  Future<Reply> Function(String url, String? etag)? handler;

  @override
  Future<Reply> get(
    String url, {
    Map<String, String> headers = const {},
    int maxBytes = 8 << 20,
    String? etag,
  }) async {
    requestedUrls.add(url);
    receivedEtags.add(etag);
    if (handler != null) {
      return handler!(url, etag);
    }
    final r = replies[url];
    if (r == null) throw FetchError('not mocked: $url');
    return r;
  }
}

void main() {
  group('SemVer & compat versions', () {
    test('strict semver rejects prereleases for updates and compares accurately', () {
      expect(SemVer.tryParse('v1.2.3')?.normalized, '1.2.3');
      expect(SemVer.tryParse('1.2.3-rc.1')?.isPreRelease, isTrue);
      expect(SemVer.tryParse('not-a-version'), isNull);
      expect(isNewerStableVersion('0.5.9', '0.5.8'), isTrue);
      expect(isNewerStableVersion('0.5.8', '0.5.8'), isFalse);
      expect(isNewerStableVersion('0.5.7', '0.5.8'), isFalse);
      expect(isNewerStableVersion('0.6.0-rc1', '0.5.8'), isFalse);
    });

    test('compat version normalization strips Arch epoch and pkgrel', () {
      expect(normalizeCompatVersion('1:1.12.0-1.1'), '1.12.0');
      expect(compareCompatVersions('1:1.12.0-1.1', '1.12.0'), 0);
      expect(compareCompatVersions('1:1.12.0-1.1', '1.11.0'), greaterThan(0));
    });
  });

  group('Host allowlist & SHA-256 parsing', () {
    test('allows only trusted HTTPS hosts', () {
      expect(isAllowedUpdateUri(Uri.parse('https://maprisma.com/api/releases.php')), isTrue);
      expect(isAllowedUpdateUri(Uri.parse('https://api.github.com/repos/maprisma/launcher/releases/latest')), isTrue);
      expect(isAllowedUpdateUri(Uri.parse('https://github.com/maprisma/launcher/releases/download/v0.5.8/Maprisma-Launcher-0.5.8-x86_64.AppImage')), isTrue);
      expect(isAllowedUpdateUri(Uri.parse('https://objects.githubusercontent.com/abc')), isFalse);
      expect(isAllowedUpdateUri(Uri.parse('https://objects.githubusercontent.com/abc'), isRedirect: true), isTrue);
      expect(isAllowedUpdateUri(Uri.parse('https://release-assets.githubusercontent.com/abc'), isRedirect: true), isTrue);
      expect(isAllowedUpdateUri(Uri.parse('http://maprisma.com/api/releases.php')), isFalse);
      expect(isAllowedUpdateUri(Uri.parse('https://evil.example.com/app.AppImage')), isFalse);
      expect(isAllowedUpdateUri(Uri.parse('https://maprisma.com.evil.com/api/releases.php')), isFalse);
    });

    test('pins GitHub release asset URLs strictly to app.repo and version', () {
      const repo = 'maprisma/launcher';
      const version = '0.5.9';
      const asset = 'Maprisma-Launcher-0.5.9-x86_64.AppImage';

      expect(
        isPinnedGitHubReleaseAssetUri(
          Uri.parse('https://github.com/maprisma/launcher/releases/download/v0.5.9/$asset'),
          repo: repo,
          version: version,
          assetName: asset,
        ),
        isTrue,
      );
      expect(
        isPinnedGitHubReleaseAssetUri(
          Uri.parse('https://github.com/Maprisma/Launcher/releases/download/v0.5.9/$asset'),
          repo: repo,
          version: version,
          assetName: asset,
        ),
        isTrue,
      );
      // Reject maprisma.com, other repos, wrong version, wrong asset, query, non-443 port, http.
      expect(
        isPinnedGitHubReleaseAssetUri(
          Uri.parse('https://maprisma.com/maprisma/launcher/releases/download/v0.5.9/$asset'),
          repo: repo,
          version: version,
          assetName: asset,
        ),
        isFalse,
      );
      expect(
        isPinnedGitHubReleaseAssetUri(
          Uri.parse('https://github.com/evil/launcher/releases/download/v0.5.9/$asset'),
          repo: repo,
          version: version,
          assetName: asset,
        ),
        isFalse,
      );
      expect(
        isPinnedGitHubReleaseAssetUri(
          Uri.parse('https://github.com/maprisma/launcher/releases/download/v0.5.8/$asset'),
          repo: repo,
          version: version,
          assetName: asset,
        ),
        isFalse,
      );
      expect(
        isPinnedGitHubReleaseAssetUri(
          Uri.parse('https://github.com/maprisma/launcher/releases/download/v0.5.9/$asset?evil=1'),
          repo: repo,
          version: version,
          assetName: asset,
        ),
        isFalse,
      );
      expect(
        isPinnedGitHubReleaseAssetUri(
          Uri.parse('https://github.com:8443/maprisma/launcher/releases/download/v0.5.9/$asset'),
          repo: repo,
          version: version,
          assetName: asset,
        ),
        isFalse,
      );
      expect(
        isPinnedGitHubReleaseAssetUri(
          Uri.parse('http://github.com/maprisma/launcher/releases/download/v0.5.9/$asset'),
          repo: repo,
          version: version,
          assetName: asset,
        ),
        isFalse,
      );
    });

    test('clamps Retry-After HTTP-date and x-ratelimit-reset to now + 24h', () {
      final now = DateTime.utc(2026, 12, 7, 12, 0, 0);
      final maxDeadline = now.add(const Duration(hours: 24));

      // Far-future HTTP-date (year 2030) must be clamped to now + 24h.
      final fromHttpDate = parseRateLimitBackoff(
        retryAfter: HttpDate.format(DateTime.utc(2030, 1, 1)),
        now: now,
      );
      expect(fromHttpDate, maxDeadline);

      // Far-future x-ratelimit-reset epoch must be clamped to now + 24h.
      final farEpoch = (DateTime.utc(2030, 1, 1).millisecondsSinceEpoch ~/ 1000).toString();
      final fromReset = parseRateLimitBackoff(rateLimitReset: farEpoch, now: now);
      expect(fromReset, maxDeadline);

      // Normal 10-minute reset stays exact.
      final soonEpoch = (now.add(const Duration(minutes: 10)).millisecondsSinceEpoch ~/ 1000).toString();
      expect(parseRateLimitBackoff(rateLimitReset: soonEpoch, now: now), now.add(const Duration(minutes: 10)));
    });

    test('parses strict single-line .sha256 sidecar files', () {
      final hash = 'a' * 64;
      expect(parseSha256Sidecar('$hash  Maprisma-Launcher-0.5.9-x86_64.AppImage\n', 'Maprisma-Launcher-0.5.9-x86_64.AppImage'), hash);
      expect(parseSha256Sidecar('$hash  Other.AppImage\n', 'Maprisma-Launcher-0.5.9-x86_64.AppImage'), isNull);
      expect(parseSha256Sidecar('$hash  A\n$hash  B\n', 'A'), isNull);
    });
  });

  group('Compat advisory evaluation', () {
    test('skips resolved and draft, distinguishes updateNeeded vs note', () {
      final manifest = <String, dynamic>{
        'schema': 1,
        'advisories': [
          {
            'id': 'draft-adv',
            'severity': 'breaking',
            'status': 'draft',
            'desktops': ['cosmic'],
            'trigger': {'package': 'cosmic-comp', 'min_version': '1.12.0'},
            'affected_apps': [{'id': 'launcher', 'fixed_in': '0.6.0'}],
            'title': {'en': 'Draft'},
          },
          {
            'id': 'resolved-adv',
            'severity': 'breaking',
            'status': 'resolved',
            'desktops': ['cosmic'],
            'trigger': {'package': 'cosmic-comp', 'min_version': '1.12.0'},
            'affected_apps': [{'id': 'launcher', 'fixed_in': '0.6.0'}],
            'title': {'en': 'Resolved'},
          },
          {
            'id': 'investigating-note',
            'severity': 'warning',
            'status': 'investigating',
            'desktops': ['cosmic'],
            'trigger': {'package': 'cosmic-comp', 'min_version': '1.12.0'},
            'affected_apps': [{'id': 'wlan', 'fixed_in': null}],
            'title': {'en': 'Minor note'},
            'hint': {'en': 'Checking'},
          },
          {
            'id': 'real-fix',
            'severity': 'warning',
            'status': 'fix_available',
            'desktops': ['cosmic'],
            'trigger': {'package': 'cosmic-comp', 'min_version': '1.12.0'},
            'affected_apps': [{'id': 'launcher', 'fixed_in': '0.6.0'}],
            'title': {'en': 'COSMIC 1.12 fix'},
            'hint': {'en': 'Update to 0.6.0'},
          },
        ],
      };

      final launcherRes = evaluateAppCompat(
        manifest: manifest,
        desktop: 'cosmic',
        installedPackages: const {'cosmic-comp': '1:1.12.0-1.1'},
        appIds: const ['launcher'],
        appVersion: '0.5.8',
      );
      expect(launcherRes.state, CompatState.updateNeeded);
      expect(launcherRes.fixedIn, '0.6.0');
      expect(launcherRes.hits.length, 1);

      final launcherFixed = evaluateAppCompat(
        manifest: manifest,
        desktop: 'cosmic',
        installedPackages: const {'cosmic-comp': '1:1.12.0-1.1'},
        appIds: const ['launcher'],
        appVersion: '0.6.0',
      );
      expect(launcherFixed.state, CompatState.ok);

      final wlanNote = evaluateAppCompat(
        manifest: manifest,
        desktop: 'cosmic',
        installedPackages: const {'cosmic-comp': '1:1.12.0-1.1'},
        appIds: const ['wlan'],
        appVersion: '0.4.2',
      );
      expect(wlanNote.state, CompatState.note);
      expect(wlanNote.hits.single.status, 'investigating');
    });
  });

  group('Config & cache store + Updater AppImage swap security', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('maprisma-update-test-');
      if (!Platform.isWindows) Process.runSync('chmod', ['700', tmp.path]);
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('prefs round-trip, per-app override merges with global default, corrupt file falls back safely', () async {
      final paths = UpdatePaths(
        configFile: p.join(tmp.path, 'config', 'updates.json'),
        cacheDir: p.join(tmp.path, 'cache'),
      );
      final store = UpdateStore(paths);

      expect(store.readConfig().prefsFor('launcher'), const UpdatePrefs(schedule: UpdateSchedule.daily, compat: true));
      await store.writeAppPrefs('launcher', const UpdatePrefs(schedule: UpdateSchedule.weekly, compat: false));
      expect(store.readConfig().prefsFor('launcher'), const UpdatePrefs(schedule: UpdateSchedule.weekly, compat: false));
      expect(store.readConfig().prefsFor('theme'), const UpdatePrefs(schedule: UpdateSchedule.daily, compat: true));

      // Corrupt config must not throw.
      File(paths.configFile).writeAsStringSync('{not valid json');
      expect(store.readConfig().prefsFor('launcher'), const UpdatePrefs(schedule: UpdateSchedule.daily, compat: true));
    });

    test('AppImage atomic swap: happy path, hash mismatch leaves original untouched, symlink & inode-swap refused', () async {
      final appDir = Directory(p.join(tmp.path, 'Apps'))..createSync();
      Process.runSync('chmod', ['700', appDir.path]);
      final appImage = File(p.join(appDir.path, 'Maprisma-Launcher-0.5.8-x86_64.AppImage'))
        ..writeAsBytesSync(utf8.encode('old-appimage-v0.5.8'));
      Process.runSync('chmod', ['755', appImage.path]);

      final newBytes = Uint8List.fromList(utf8.encode('new-appimage-v0.5.9-binary-payload'));
      final newSha = sha256.convert(newBytes).toString();
      const assetName = 'Maprisma-Launcher-0.5.9-x86_64.AppImage';
      const sidecarName = '$assetName.sha256';
      const assetUrl = 'https://github.com/maprisma/launcher/releases/download/v0.5.9/$assetName';
      const sidecarUrl = 'https://github.com/maprisma/launcher/releases/download/v0.5.9/$sidecarName';

      final fetcher = _FakeFetcher()
        ..replies[defaultReleasesUrl] = Reply(
          200,
          jsonEncode({
            'ok': true,
            'repos': {
              'maprisma/launcher': {
                'version': 'v0.5.9',
                'releaseUrl': 'https://github.com/maprisma/launcher/releases/tag/v0.5.9',
                'assets': [
                  {
                    'name': assetName,
                    'size': newBytes.length,
                    'url': assetUrl,
                    'sha256': newSha,
                  },
                  {
                    'name': sidecarName,
                    'size': 128,
                    'url': sidecarUrl,
                  },
                ],
              },
            },
          }),
        )
        ..replies[sidecarUrl] = Reply(200, '$newSha  $assetName\n')
        ..replies[defaultCompatFeedUrl] = Reply(200, jsonEncode({'schema': 1, 'advisories': []}));

      final paths = UpdatePaths(
        configFile: p.join(tmp.path, 'config', 'updates.json'),
        cacheDir: p.join(tmp.path, 'cache'),
      );
      final app = UpdateApp(
        id: 'launcher',
        repo: 'maprisma/launcher',
        assetPrefix: 'Maprisma-Launcher',
        version: '0.5.8',
      );
      final env = {'APPIMAGE': appImage.path, 'XDG_CURRENT_DESKTOP': 'COSMIC'};

      // 1. Hash mismatch refuses swap and leaves original untouched.
      final badUpdater = Updater(
        app,
        fetcher: fetcher,
        paths: paths,
        environment: env,
        exePath: appImage.path,
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
        downloader: (url, {required maxBytes, required onChunk, onProgress}) async {
          onChunk(utf8.encode('tampered-bytes'));
        },
      );
      final st1 = await badUpdater.checkNow(force: true);
      expect(st1.hasUpdate, isTrue);
      expect(st1.action, UpdateAction.updateNow);
      final badEvents = await badUpdater.updateNow().toList();
      expect(badEvents.last, isA<UpdateFailed>());
      expect(appImage.readAsStringSync(), 'old-appimage-v0.5.8');
      badUpdater.dispose();

      // 2. Happy path atomically replaces AppImage and prepares detached relaunch.
      String? spawnedExe;
      Map<String, String>? spawnedEnv;
      final goodUpdater = Updater(
        app,
        fetcher: fetcher,
        paths: paths,
        environment: env,
        exePath: appImage.path,
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
        downloader: (url, {required maxBytes, required onChunk, onProgress}) async {
          onChunk(newBytes);
          onProgress?.call(newBytes.length, newBytes.length);
        },
        spawnDetached: (exe, args, spawnEnv) async {
          spawnedExe = exe;
          spawnedEnv = spawnEnv;
        },
      );
      await goodUpdater.checkNow(force: true);
      final goodEvents = await goodUpdater.updateNow().toList();
      expect(goodEvents.last, isA<UpdateRestarting>());
      expect(appImage.readAsBytesSync(), newBytes);
      final relaunched = await goodUpdater.relaunch();
      expect(relaunched, isTrue);
      expect(spawnedExe, appImage.path);
      expect(spawnedEnv?['MAPRISMA_UPDATED_FROM'], '0.5.8');
      expect(spawnedEnv?.containsKey('APPIMAGE'), isFalse);
      goodUpdater.dispose();

      // 3. Symlink target is refused as unsafe AppImage target.
      final symPath = p.join(appDir.path, 'link.AppImage');
      Link(symPath).createSync(appImage.path);
      expect(
        detectInstallMode(
          app,
          probe: InstallProbeEnv(environment: {'APPIMAGE': symPath}, exePath: symPath),
        ),
        isNot(InstallMode.appImage),
      );
    }, skip: Platform.isWindows ? 'Linux AppImage installation and POSIX filesystem semantics' : false);

    test('relaunch loop guard records failed:not-applied and degrades to openReleasePage after 2 failures', () async {
      final appDir = Directory(p.join(tmp.path, 'Apps2'))..createSync();
      if (!Platform.isWindows) Process.runSync('chmod', ['700', appDir.path]);
      final appImage = File(p.join(appDir.path, 'Maprisma-Launcher-0.5.8-x86_64.AppImage'))
        ..writeAsBytesSync(utf8.encode('old'));
      if (!Platform.isWindows) Process.runSync('chmod', ['755', appImage.path]);

      final paths = UpdatePaths(
        configFile: p.join(tmp.path, 'config2', 'updates.json'),
        cacheDir: p.join(tmp.path, 'cache2'),
      );
      final store = UpdateStore(paths);
      final now = DateTime.utc(2026, 12, 7, 15, 0);
      store.writeAppCache(
        'launcher',
        AppUpdateCache(
          current: '0.5.8',
          latest: '0.5.9',
          releaseUrl: Uri.parse('https://github.com/maprisma/launcher/releases/tag/v0.5.9'),
          lastAttempt: UpdateAttempt(version: '0.5.9', result: 'failed:not-applied', at: now, count: 1),
        ),
      );

      final app = UpdateApp(
        id: 'launcher',
        repo: 'maprisma/launcher',
        assetPrefix: 'Maprisma-Launcher',
        version: '0.5.8',
      );
      final updater = Updater(
        app,
        paths: paths,
        clock: () => now.add(const Duration(seconds: 5)),
        environment: {
          'APPIMAGE': appImage.path,
          'MAPRISMA_UPDATED_FROM': '0.5.8',
        },
        exePath: appImage.path,
      );
      await updater.start();
      final cache = store.readAppCache('launcher');
      expect(cache?.lastAttempt?.result, 'failed:not-applied');
      expect(cache?.lastAttempt?.count, 2);
      expect(updater.current.action, UpdateAction.openReleasePage);
      updater.dispose();
    });

    test('H1: concurrent checkNow calls share single in-flight request and lock timeout falls back to cache', () async {
      final paths = UpdatePaths(
        configFile: p.join(tmp.path, 'h1', 'config', 'updates.json'),
        cacheDir: p.join(tmp.path, 'h1', 'cache'),
      );
      final gate = Completer<void>();
      var releasesCalls = 0;

      final fetcher = _FakeFetcher()
        ..handler = (url, etag) async {
          if (url == defaultReleasesUrl) {
            releasesCalls++;
            await gate.future;
            return Reply(
              200,
              jsonEncode({
                'ok': true,
                'repos': {
                  'maprisma/launcher': {
                    'version': 'v0.5.9',
                    'releaseUrl': 'https://github.com/maprisma/launcher/releases/tag/v0.5.9',
                  },
                },
              }),
            );
          }
          return Reply(200, jsonEncode({'schema': 1, 'advisories': []}));
        };

      final app = UpdateApp(id: 'launcher', repo: 'maprisma/launcher', assetPrefix: 'Maprisma-Launcher', version: '0.5.8');
      final updater = Updater(
        app,
        fetcher: fetcher,
        paths: paths,
        environment: const {'XDG_CURRENT_DESKTOP': 'COSMIC'},
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
        lockTimeout: const Duration(milliseconds: 200),
        lockRetryInterval: const Duration(milliseconds: 20),
      );
      addTearDown(updater.dispose);

      // Fire two concurrent checks on the same Updater — must share one HTTP call and never hang.
      final f1 = updater.checkNow(force: true);
      final f2 = updater.checkNow(force: true);
      gate.complete();
      final results = await Future.wait([f1, f2]);
      expect(releasesCalls, 1);
      expect(results[0].latest?.version, '0.5.9');
      expect(results[1].latest?.version, '0.5.9');

      // Shared feed cache must be written compactly (no pretty indentation).
      final rawReleasesCache = File(paths.releasesCacheFile).readAsStringSync();
      expect(rawReleasesCache.contains('\n  '), isFalse);

      // Hold _fetch.lock externally and verify checkNow falls back to cached feed on timeout without freezing.
      final lockHeld = Completer<void>();
      final releaseLock = Completer<void>();
      final holder = tryWithFileLock(paths.fetchLockFile, () async {
        lockHeld.complete();
        await releaseLock.future;
      });
      await lockHeld.future;

      final fallbackUpdater = Updater(
        app,
        fetcher: fetcher,
        paths: paths,
        environment: const {'XDG_CURRENT_DESKTOP': 'COSMIC'},
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
        lockTimeout: const Duration(milliseconds: 120),
        lockRetryInterval: const Duration(milliseconds: 20),
      );
      addTearDown(fallbackUpdater.dispose);

      final fallbackStatus = await fallbackUpdater.checkNow(force: true);
      expect(fallbackStatus.latest?.version, '0.5.9');
      expect(releasesCalls, 1);

      releaseLock.complete();
      await holder;
    });

    test('H2+M2+M3: rejects maprisma.com/other-repo assets, requires GitHub .sha256 sidecar, and omits If-None-Match on GH check', () async {
      final appDir = Directory(p.join(tmp.path, 'AppsH2'))..createSync();
      Process.runSync('chmod', ['700', appDir.path]);
      final appImage = File(p.join(appDir.path, 'Maprisma-Launcher-0.5.8-x86_64.AppImage'))
        ..writeAsBytesSync(utf8.encode('old-v0.5.8'));
      Process.runSync('chmod', ['700', appImage.path]);

      final newBytes = Uint8List.fromList(utf8.encode('new-v0.5.9-bytes'));
      final newSha = sha256.convert(newBytes).toString();
      final otherSha = sha256.convert(utf8.encode('different')).toString();
      const assetName = 'Maprisma-Launcher-0.5.9-x86_64.AppImage';
      const sidecarName = '$assetName.sha256';
      const pinnedAssetUrl = 'https://github.com/maprisma/launcher/releases/download/v0.5.9/$assetName';
      const pinnedSidecarUrl = 'https://github.com/maprisma/launcher/releases/download/v0.5.9/$sidecarName';
      const ghApiUrl = 'https://api.github.com/repos/maprisma/launcher/releases/latest';

      final app = UpdateApp(id: 'launcher', repo: 'maprisma/launcher', assetPrefix: 'Maprisma-Launcher', version: '0.5.8');
      final env = {'APPIMAGE': appImage.path, 'XDG_CURRENT_DESKTOP': 'COSMIC'};

      // 1. M3: sidecar returns 404 -> hard checksum_fetch failure even when inline sha256 is present.
      final paths1 = UpdatePaths(configFile: p.join(tmp.path, 'h2a/c.json'), cacheDir: p.join(tmp.path, 'h2a/cache'));
      final fetcher1 = _FakeFetcher()
        ..replies[defaultReleasesUrl] = Reply(
          200,
          jsonEncode({
            'ok': true,
            'repos': {
              'maprisma/launcher': {
                'version': 'v0.5.9',
                'assets': [
                  {'name': assetName, 'size': newBytes.length, 'url': pinnedAssetUrl, 'sha256': newSha},
                  {'name': sidecarName, 'size': 100, 'url': pinnedSidecarUrl},
                ],
              },
            },
          }),
        )
        ..replies[pinnedSidecarUrl] = Reply(404, 'Not Found')
        ..replies[defaultCompatFeedUrl] = Reply(200, jsonEncode({'schema': 1, 'advisories': []}));

      final u1 = Updater(
        app,
        fetcher: fetcher1,
        paths: paths1,
        environment: env,
        exePath: appImage.path,
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
      );
      await u1.checkNow(force: true);
      final e1 = await u1.updateNow().toList();
      expect(e1.last, isA<UpdateFailed>().having((f) => f.code, 'code', 'checksum_fetch'));
      u1.dispose();

      // 2. H2: inline sha256 disagrees with GitHub .sha256 sidecar -> checksum_mismatch.
      final paths2 = UpdatePaths(configFile: p.join(tmp.path, 'h2b/c.json'), cacheDir: p.join(tmp.path, 'h2b/cache'));
      final fetcher2 = _FakeFetcher()
        ..replies[defaultReleasesUrl] = Reply(
          200,
          jsonEncode({
            'ok': true,
            'repos': {
              'maprisma/launcher': {
                'version': 'v0.5.9',
                'assets': [
                  {'name': assetName, 'size': newBytes.length, 'url': pinnedAssetUrl, 'sha256': otherSha},
                  {'name': sidecarName, 'size': 100, 'url': pinnedSidecarUrl},
                ],
              },
            },
          }),
        )
        ..replies[pinnedSidecarUrl] = Reply(200, '$newSha  $assetName\n')
        ..replies[defaultCompatFeedUrl] = Reply(200, jsonEncode({'schema': 1, 'advisories': []}));

      final u2 = Updater(
        app,
        fetcher: fetcher2,
        paths: paths2,
        environment: env,
        exePath: appImage.path,
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
      );
      await u2.checkNow(force: true);
      final e2 = await u2.updateNow().toList();
      expect(e2.last, isA<UpdateFailed>().having((f) => f.code, 'code', 'checksum_mismatch'));
      u2.dispose();

      // 3. H2 + M2: feed serves maprisma.com URL (dropped) -> falls back to GitHub API with NO If-None-Match ETag,
      //    downloads from pinned GitHub URL, and preserves 0700 mode on swapped AppImage.
      final paths3 = UpdatePaths(configFile: p.join(tmp.path, 'h2c/c.json'), cacheDir: p.join(tmp.path, 'h2c/cache'));
      // Pre-seed stale gh_latest ETag in cache to verify it is NOT sent on GH call.
      UpdateStore(paths3).writeAppCache(
        'launcher',
        const AppUpdateCache(etags: {'gh_latest': '"stale-etag"'}),
      );
      final fetcher3 = _FakeFetcher()
        ..replies[defaultReleasesUrl] = Reply(
          200,
          jsonEncode({
            'ok': true,
            'repos': {
              'maprisma/launcher': {
                'version': 'v0.5.9',
                'assets': [
                  // Malicious maprisma.com hosted asset — must be ignored!
                  {
                    'name': assetName,
                    'size': newBytes.length,
                    'url': 'https://maprisma.com/evil/$assetName',
                    'sha256': newSha,
                  },
                ],
              },
            },
          }),
        )
        ..replies[ghApiUrl] = Reply(
          200,
          jsonEncode({
            'tag_name': 'v0.5.9',
            'prerelease': false,
            'draft': false,
            'assets': [
              {
                'name': assetName,
                'size': newBytes.length,
                'url': 'https://api.github.com/repos/maprisma/launcher/releases/assets/123',
                'browser_download_url': pinnedAssetUrl,
              },
              {'name': sidecarName, 'size': 100, 'browser_download_url': pinnedSidecarUrl},
            ],
          }),
        )
        ..replies[pinnedSidecarUrl] = Reply(200, '$newSha  $assetName\n')
        ..replies[defaultCompatFeedUrl] = Reply(200, jsonEncode({'schema': 1, 'advisories': []}));

      Uri? downloadedUrl;
      final u3 = Updater(
        app,
        fetcher: fetcher3,
        paths: paths3,
        environment: env,
        exePath: appImage.path,
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
        downloader: (url, {required maxBytes, required onChunk, onProgress}) async {
          downloadedUrl = url;
          onChunk(newBytes);
        },
      );
      await u3.checkNow(force: true);
      final e3 = await u3.updateNow().toList();
      expect(e3.last, isA<UpdateRestarting>());
      expect(downloadedUrl.toString(), pinnedAssetUrl);
      // Verify GH API call sent null ETag (no If-None-Match).
      final ghIdx = fetcher3.requestedUrls.indexOf(ghApiUrl);
      expect(ghIdx, greaterThanOrEqualTo(0));
      expect(fetcher3.receivedEtags[ghIdx], isNull);
      // Original AppImage was 0700 -> swapped AppImage must preserve 0700 (not force 0755).
      final modeAfter = fileIdentity(appImage.path, noFollow: true)!.mode & 0x1ff;
      expect(modeAfter, 0x1c0);
      u3.dispose();
    }, skip: Platform.isWindows ? 'Linux AppImage installation and POSIX filesystem semantics' : false);

    test('M1: malformed cache JSON (non-list assets/missing_libs/hits) safely returns null without TypeError', () async {
      final paths = UpdatePaths(configFile: p.join(tmp.path, 'm1/c.json'), cacheDir: p.join(tmp.path, 'm1/cache'));
      final store = UpdateStore(paths);
      Directory(paths.cacheDir).createSync(recursive: true);
      if (!Platform.isWindows) Process.runSync('chmod', ['700', paths.cacheDir]);
      File(paths.appCacheFile('launcher')).writeAsStringSync(
        jsonEncode({
          'schema': 1,
          'assets': 'not-a-list',
          'compat': {
            'state': 'note',
            'missing_libs': 42,
            'hits': {'wrong': true},
          },
        }),
      );
      if (!Platform.isWindows) Process.runSync('chmod', ['600', paths.appCacheFile('launcher')]);

      final parsed = store.readAppCache('launcher');
      expect(parsed, isNotNull);
      expect(parsed!.assets, isEmpty);
      expect(parsed.compat.missingLibs, isEmpty);
      expect(parsed.compat.hits, isEmpty);
    });

    test('M4: tray app persists pending_from/pending_target and breaks update loop on unchanged restart', () async {
      final appDir = Directory(p.join(tmp.path, 'AppsTray'))..createSync();
      Process.runSync('chmod', ['700', appDir.path]);
      final appImage = File(p.join(appDir.path, 'Maprisma-Tray-0.5.8-x86_64.AppImage'))
        ..writeAsBytesSync(utf8.encode('old-tray'));
      Process.runSync('chmod', ['755', appImage.path]);

      final newBytes = Uint8List.fromList(utf8.encode('new-tray-0.5.9'));
      final newSha = sha256.convert(newBytes).toString();
      const assetName = 'Maprisma-Tray-0.5.9-x86_64.AppImage';
      const sidecarName = '$assetName.sha256';
      const assetUrl = 'https://github.com/maprisma/tray/releases/download/v0.5.9/$assetName';
      const sidecarUrl = 'https://github.com/maprisma/tray/releases/download/v0.5.9/$sidecarName';

      final paths = UpdatePaths(configFile: p.join(tmp.path, 'm4/c.json'), cacheDir: p.join(tmp.path, 'm4/cache'));
      final store = UpdateStore(paths);
      final fetcher = _FakeFetcher()
        ..replies[defaultReleasesUrl] = Reply(
          200,
          jsonEncode({
            'ok': true,
            'repos': {
              'maprisma/tray': {
                'version': 'v0.5.9',
                'assets': [
                  {'name': assetName, 'size': newBytes.length, 'url': assetUrl},
                  {'name': sidecarName, 'size': 100, 'url': sidecarUrl},
                ],
              },
            },
          }),
        )
        ..replies[sidecarUrl] = Reply(200, '$newSha  $assetName\n')
        ..replies[defaultCompatFeedUrl] = Reply(200, jsonEncode({'schema': 1, 'advisories': []}));

      final trayApp = UpdateApp(
        id: 'tray',
        repo: 'maprisma/tray',
        assetPrefix: 'Maprisma-Tray',
        version: '0.5.8',
        isTray: true,
      );
      var spawned = false;
      final u1 = Updater(
        trayApp,
        fetcher: fetcher,
        paths: paths,
        environment: {'APPIMAGE': appImage.path},
        exePath: appImage.path,
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
        downloader: (url, {required maxBytes, required onChunk, onProgress}) async => onChunk(newBytes),
        spawnDetached: (_, _, _) async => spawned = true,
      );
      await u1.checkNow(force: true);
      final events = await u1.updateNow().toList();
      expect(events.last, isA<UpdateRestarting>());
      expect(await u1.relaunch(), isTrue);
      expect(spawned, isFalse);
      final beforeRestart = store.readAppCache('tray');
      expect(beforeRestart?.pendingFrom, '0.5.8');
      expect(beforeRestart?.pendingTarget, '0.5.9');
      u1.dispose();

      // Panel restarts OLD binary v0.5.8 WITHOUT MAPRISMA_UPDATED_FROM env var -> loop guard fires!
      final u2 = Updater(
        trayApp,
        fetcher: fetcher,
        paths: paths,
        environment: {'APPIMAGE': appImage.path},
        exePath: appImage.path,
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
      );
      await u2.start();
      final afterRestart = store.readAppCache('tray');
      expect(afterRestart?.pendingFrom, isNull);
      expect(afterRestart?.pendingTarget, isNull);
      expect(afterRestart?.lastAttempt?.result, 'failed:not-applied');
      expect(u2.current.action, UpdateAction.openReleasePage);
      u2.dispose();
    }, skip: Platform.isWindows ? 'Linux AppImage installation and POSIX filesystem semantics' : false);

    test('M5+M6: sanitized child env strips old APPDIR entries for relaunch/openReleasePage/launchSettingsUpdate and relaunch returns false when nothing spawned', () async {
      final paths = UpdatePaths(configFile: p.join(tmp.path, 'm5/c.json'), cacheDir: p.join(tmp.path, 'm5/cache'));
      final rawEnv = {
        'APPIMAGE': '/home/uwe/Apps/Maprisma-Launcher-0.5.8-x86_64.AppImage',
        'APPDIR': '/tmp/.mount_MaprismaABC',
        'ARGV0': 'Maprisma-Launcher.AppImage',
        'OWD': '/home/uwe',
        'MAPRISMA_UPDATED_FROM': '0.5.7',
        'MAPRISMA_UPDATE_JOB': 'launcher',
        'LD_LIBRARY_PATH': '/tmp/.mount_MaprismaABC/usr/lib:/tmp/.mount_MaprismaABC2/lib:/usr/local/lib',
        'PATH': '/tmp/.mount_MaprismaABC/usr/bin:/usr/bin:/bin',
        'XDG_DATA_DIRS': '/tmp/.mount_MaprismaABC/usr/share:/usr/share',
        'GSETTINGS_SCHEMA_DIR': '/tmp/.mount_MaprismaABC/usr/share/glib-2.0/schemas',
        'GDK_PIXBUF_MODULE_FILE': '/tmp/.mount_MaprismaABC/usr/lib/gdk-pixbuf/loaders.cache',
        'QT_PLUGIN_PATH': '/tmp/.mount_MaprismaABC/usr/plugins',
        'HOME': '/home/uwe',
      };

      final spawned = <({String exe, List<String> args, Map<String, String> env})>[];
      final fetcher = _FakeFetcher()
        ..replies[defaultReleasesUrl] = Reply(
          200,
          jsonEncode({
            'ok': true,
            'repos': {
              'maprisma/theme': {
                'version': 'v0.6.0',
                'releaseUrl': 'https://github.com/maprisma/theme/releases/tag/v0.6.0',
              },
            },
          }),
        )
        ..replies[defaultCompatFeedUrl] = Reply(200, jsonEncode({'schema': 1, 'advisories': []}));

      final app = UpdateApp(id: 'theme', repo: 'maprisma/theme', assetPrefix: 'Maprisma-Theme', version: '0.5.8');
      final updater = Updater(
        app,
        fetcher: fetcher,
        paths: paths,
        environment: rawEnv,
        exePath: '/usr/bin/maprisma-theme',
        which: (cmd) => '/usr/bin/$cmd',
        customUpdate: () async {},
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
        spawnDetached: (exe, args, env) async => spawned.add((exe: exe, args: args, env: env)),
      );
      addTearDown(updater.dispose);

      // M8: inherited APPIMAGE from parent Launcher must NOT make /usr/bin/maprisma-theme unknown!
      expect(updater.installMode, InstallMode.system);

      await updater.checkNow(force: true);
      await updater.openReleasePage();
      // An unrelated system package cannot be passed to the Settings CLI.
      await expectLater(updater.launchSettingsUpdate(), throwsStateError);
      expect(spawned.length, 1);

      for (final call in spawned) {
        expect(call.env.containsKey('APPIMAGE'), isFalse);
        expect(call.env.containsKey('APPDIR'), isFalse);
        expect(call.env.containsKey('ARGV0'), isFalse);
        expect(call.env.containsKey('OWD'), isFalse);
        expect(call.env.containsKey('MAPRISMA_UPDATED_FROM'), isFalse);
        expect(call.env.containsKey('MAPRISMA_UPDATE_JOB'), isFalse);
        expect(call.env['LD_LIBRARY_PATH'], '/tmp/.mount_MaprismaABC2/lib:/usr/local/lib');
        expect(call.env['PATH'], '/usr/bin:/bin');
        expect(call.env['XDG_DATA_DIRS'], '/usr/share');
        expect(call.env.containsKey('GSETTINGS_SCHEMA_DIR'), isFalse);
        expect(call.env.containsKey('GDK_PIXBUF_MODULE_FILE'), isFalse);
        expect(call.env.containsKey('QT_PLUGIN_PATH'), isFalse);
        expect(call.env['HOME'], '/home/uwe');
      }

      // M6: non-AppImage customUpdate completes, then relaunch() returns false and spawns nothing.
      final events = await updater.updateNow().toList();
      expect(events.last, isA<UpdateRestarting>());
      final didSpawn = await updater.relaunch();
      expect(didSpawn, isFalse);
      expect(spawned.length, 1);
    });

    test('M7: preserves unknown updates.json fields & auto_install, and refuses overwriting schema > 1', () async {
      final paths = UpdatePaths(configFile: p.join(tmp.path, 'm7/updates.json'), cacheDir: p.join(tmp.path, 'm7/cache'));
      final store = UpdateStore(paths);
      Directory(p.dirname(paths.configFile)).createSync(recursive: true);
      if (!Platform.isWindows) Process.runSync('chmod', ['700', p.dirname(paths.configFile)]);

      // Seed schema 1 file with Rust-written extra fields and auto_install: true.
      File(paths.configFile).writeAsStringSync(
        jsonEncode({
          'schema': 1,
          'extra_top': 'keep-me',
          'default': {'schedule': 'daily', 'compat': true, 'auto_install': false, 'rust_default': 7},
          'apps': {
            'launcher': {'schedule': 'daily', 'compat': true, 'auto_install': true, 'rust_meta': 'stay'},
            'other': {'schedule': 'weekly', 'custom_key': [1, 2]},
          },
        }),
      );
      if (!Platform.isWindows) Process.runSync('chmod', ['600', paths.configFile]);

      await store.writeAppPrefs('launcher', const UpdatePrefs(schedule: UpdateSchedule.weekly, compat: false));
      final saved = jsonDecode(File(paths.configFile).readAsStringSync()) as Map<String, dynamic>;
      expect(saved['extra_top'], 'keep-me');
      expect((saved['default'] as Map)['rust_default'], 7);
      final launcherEntry = (saved['apps'] as Map)['launcher'] as Map;
      expect(launcherEntry['schedule'], 'weekly');
      expect(launcherEntry['compat'], isFalse);
      expect(launcherEntry['auto_install'], isTrue);
      expect(launcherEntry['rust_meta'], 'stay');
      expect(((saved['apps'] as Map)['other'] as Map)['custom_key'], [1, 2]);

      // Newer schema (schema: 2) must read safely as defaults and REFUSE writes.
      const newerJson = '{"schema": 2, "future_field": true}\n';
      File(paths.configFile).writeAsStringSync(newerJson);
      expect(store.readConfig().hasNewerSchema, isTrue);
      expect(store.readConfig().prefsFor('launcher'), const UpdatePrefs());
      await expectLater(
        () => store.writeAppPrefs('launcher', const UpdatePrefs(schedule: UpdateSchedule.off)),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        () => store.writeDefaultPrefs(const UpdatePrefs(schedule: UpdateSchedule.off)),
        throwsA(isA<StateError>()),
      );
      expect(File(paths.configFile).readAsStringSync(), newerJson);
    });

    test('M8+Low: install mode handles inherited APPIMAGE, custom TMPDIR APPDIR, and stops dev walk at /tmp, /run, HOME', () {
      final app = UpdateApp(id: 'theme', repo: 'maprisma/theme', assetPrefix: 'Maprisma-Theme', version: '0.5.8');

      // 1. Inherited APPIMAGE on ~/.local install falls through to userTarball.
      final localMode = detectInstallMode(
        app,
        probe: InstallProbeEnv(
          environment: {
            'HOME': '/home/uwe',
            'APPIMAGE': '/home/uwe/Apps/Maprisma-Launcher.AppImage',
            'APPDIR': '/tmp/.mount_Launcher123',
          },
          exePath: '/home/uwe/.local/bin/maprisma-theme',
          euid: 1000,
          readIdentity: (_, {noFollow = true}) => (uid: 1000, links: 1, mode: 0x81ed, inode: 1, device: 1, size: 100),
          exists: (_) => false,
        ),
      );
      expect(localMode, InstallMode.userTarball);

      // 2. AppImage under custom $TMPDIR ($APPDIR) works even without /tmp/.mount_ prefix,
      //    and /tmp/pubspec.yaml or /run/pubspec.yaml or $HOME/.git do NOT force dev mode.
      final appDir = Directory(p.join(tmp.path, 'AppsM8'))..createSync();
      Process.runSync('chmod', ['700', appDir.path]);
      final appImage = File(p.join(appDir.path, 'Maprisma-Theme-0.5.8-x86_64.AppImage'))
        ..writeAsBytesSync(utf8.encode('bin'));
      Process.runSync('chmod', ['755', appImage.path]);

      final customTmpMode = detectInstallMode(
        app,
        probe: InstallProbeEnv(
          environment: {
            'HOME': '/home/uwe',
            'APPIMAGE': appImage.path,
            'APPDIR': '/var/tmp/.mount_ThemeXYZ',
          },
          exePath: '/var/tmp/.mount_ThemeXYZ/usr/bin/maprisma-theme',
          exists: (path) => path == '/tmp/pubspec.yaml' || path == '/run/pubspec.yaml' || path == '/home/uwe/.git',
        ),
      );
      expect(customTmpMode, InstallMode.appImage);

      // Even under /tmp/.mount_..., a rogue /tmp/pubspec.yaml must NOT force InstallMode.dev.
      final tmpMountMode = detectInstallMode(
        app,
        probe: InstallProbeEnv(
          environment: {
            'HOME': '/home/uwe',
            'APPIMAGE': appImage.path,
            'APPDIR': '/tmp/.mount_ThemeXYZ',
          },
          exePath: '/tmp/.mount_ThemeXYZ/usr/bin/maprisma-theme',
          exists: (path) => path == '/tmp/pubspec.yaml',
        ),
      );
      expect(tmpMountMode, InstallMode.appImage);
    }, skip: Platform.isWindows ? 'Linux AppImage installation and POSIX filesystem semantics' : false);

    test('M9: concurrent skip() during checkNow is preserved when checkNow writes cache', () async {
      final paths = UpdatePaths(configFile: p.join(tmp.path, 'm9/c.json'), cacheDir: p.join(tmp.path, 'm9/cache'));
      final started = Completer<void>();
      final proceed = Completer<void>();
      final fetcher = _FakeFetcher()
        ..handler = (url, etag) async {
          if (url == defaultReleasesUrl) {
            started.complete();
            await proceed.future;
            return Reply(
              200,
              jsonEncode({
                'ok': true,
                'repos': {
                  'maprisma/launcher': {
                    'version': 'v0.5.9',
                    'releaseUrl': 'https://github.com/maprisma/launcher/releases/tag/v0.5.9',
                  },
                },
              }),
            );
          }
          return Reply(200, jsonEncode({'schema': 1, 'advisories': []}));
        };

      final app = UpdateApp(id: 'launcher', repo: 'maprisma/launcher', assetPrefix: 'Maprisma-Launcher', version: '0.5.8');
      final updater = Updater(
        app,
        fetcher: fetcher,
        paths: paths,
        environment: const {'XDG_CURRENT_DESKTOP': 'COSMIC'},
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
      );
      addTearDown(updater.dispose);

      final checkFuture = updater.checkNow(force: true);
      await started.future;
      await updater.skip('0.5.9');
      proceed.complete();
      final status = await checkFuture;

      expect(status.skippedVersion, '0.5.9');
      expect(status.hasUpdate, isFalse);
      expect(UpdateStore(paths).readAppCache('launcher')?.skipped, '0.5.9');
    });

    test('Low: stale staging cleanup only deletes matching .<basename>.update-<pid>-<8 alnum> and probeSelfLdd resolves /proc/self/exe', () async {
      final dir = Directory(p.join(tmp.path, 'stale'))..createSync();
      Process.runSync('chmod', ['700', dir.path]);
      final staleMatch = File(p.join(dir.path, '.Maprisma-Launcher.AppImage.update-12345-ab12cd34'))..writeAsStringSync('x');
      final unrelatedDot = File(p.join(dir.path, '.OtherFile.update-12345-ab12cd34'))..writeAsStringSync('y');
      final badPattern = File(p.join(dir.path, '.Maprisma-Launcher.AppImage.update-notpid'))..writeAsStringSync('z');

      final futureClock = DateTime.now().toUtc().add(const Duration(days: 2));
      final removed = cleanupStaleAppImageStaging(
        dir.path,
        appImageBaseName: 'Maprisma-Launcher.AppImage',
        clock: () => futureClock,
      );
      expect(removed, 1);
      expect(staleMatch.existsSync(), isFalse);
      expect(unrelatedDot.existsSync(), isTrue);
      expect(badPattern.existsSync(), isTrue);

      // probeSelfLdd resolves /proc/self/exe before invoking ldd.
      List<String>? seenCmd;
      await probeSelfLdd(
        which: (cmd) => cmd == 'ldd' ? '/usr/bin/ldd' : null,
        run: (cmd, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async {
          seenCmd = cmd;
          return '';
        },
      );
      expect(seenCmd, isNotNull);
      expect(seenCmd![0], '/usr/bin/ldd');
      expect(seenCmd![1], isNot('/proc/self/exe'));
      expect(seenCmd![1].startsWith('/'), isTrue);
    }, skip: Platform.isWindows ? 'Linux AppImage installation and POSIX filesystem semantics' : false);

    test('atomicSwapAppImage runs post-write fsync + multi-chunk SHA-256 readback off the calling isolate', () async {
      final appDir = Directory(p.join(tmp.path, 'AppsOffIsolate'))..createSync();
      Process.runSync('chmod', ['700', appDir.path]);
      final appImage = File(p.join(appDir.path, 'Maprisma-Test-0.4.0-x86_64.AppImage'))
        ..writeAsBytesSync(utf8.encode('old-binary'));
      Process.runSync('chmod', ['755', appImage.path]);

      // > 3 * 64 KiB + uneven tail to exercise full-chunk and partial-chunk zero-copy hashing.
      final payload = Uint8List.fromList(List<int>.generate(200 * 1024 + 137, (i) => (i * 31 + 7) & 0xff));
      final expectedSha = sha256.convert(payload).toString();

      var eventLoopTickedDuringVerify = false;
      var installingSeen = false;

      await atomicSwapAppImage(
        appImagePath: appImage.path,
        expectedSha256: expectedSha,
        streamBody: (writeChunk) async {
          for (var offset = 0; offset < payload.length; offset += 16384) {
            final end = (offset + 16384).clamp(0, payload.length);
            writeChunk(Uint8List.sublistView(payload, offset, end));
          }
        },
        onVerifying: () {
          // If fsync + SHA-256 readback ran synchronously on the calling isolate,
          // this Timer.run would not fire until after onInstalling.
          Timer.run(() {
            if (!installingSeen) eventLoopTickedDuringVerify = true;
          });
        },
        onInstalling: () {
          installingSeen = true;
        },
      );

      expect(installingSeen, isTrue);
      expect(eventLoopTickedDuringVerify, isTrue);
      expect(appImage.readAsBytesSync(), payload);
      expect(fileIdentity(appImage.path, noFollow: true)!.mode & 0x1ff, 0x1ed);
    }, skip: Platform.isWindows ? 'Linux AppImage installation and POSIX filesystem semantics' : false);

    test('platform asset filtering ignores cross-OS releases from feed and cache', () async {
      ReleaseAsset mkAsset(String name, {String version = '0.6.0'}) => ReleaseAsset(
        name: name,
        size: 1024,
        url: Uri.parse('https://github.com/maprisma/radio/releases/download/v$version/$name'),
      );

      // Direct helper checks.
      expect(hasAssetsForCurrentPlatform(const [], operatingSystem: 'linux'), isTrue);
      expect(hasAssetsForCurrentPlatform(const [], operatingSystem: 'windows'), isTrue);
      expect(
        hasAssetsForCurrentPlatform(
          [mkAsset('Maprisma-Radio-0.6.0-Windows-x64.zip'), mkAsset('Maprisma-Radio-0.6.0-Setup.exe')],
          operatingSystem: 'linux',
        ),
        isFalse,
      );
      expect(
        hasAssetsForCurrentPlatform(
          [
            mkAsset('Maprisma-Radio-0.6.0-macos-arm64.tar.gz'),
            mkAsset('Maprisma-Radio-0.6.0-darwin-x64.tar.gz'),
          ],
          operatingSystem: 'linux',
        ),
        isFalse,
      );
      expect(
        hasAssetsForCurrentPlatform(
          [mkAsset('Maprisma-Radio-0.6.0-x86_64.AppImage.sha256')],
          operatingSystem: 'linux',
        ),
        isFalse,
      );
      expect(
        hasAssetsForCurrentPlatform(
          [mkAsset('Maprisma-Radio-0.6.0-x86_64.AppImage')],
          operatingSystem: 'linux',
        ),
        isTrue,
      );
      expect(
        hasAssetsForCurrentPlatform(
          [mkAsset('Maprisma-Radio-0.6.0-linux.tar.gz')],
          operatingSystem: 'linux',
        ),
        isTrue,
      );
      expect(
        hasAssetsForCurrentPlatform(
          [mkAsset('Maprisma-Radio-0.6.0-x86_64.AppImage'), mkAsset('Maprisma-Radio-0.6.0.tar.gz')],
          operatingSystem: 'windows',
        ),
        isFalse,
      );
      expect(
        hasAssetsForCurrentPlatform(
          [mkAsset('Maprisma-Radio-0.6.0-Windows-x64.zip')],
          operatingSystem: 'windows',
        ),
        isTrue,
      );
      expect(
        hasAssetsForCurrentPlatform(
          [mkAsset('Maprisma-Radio-0.6.0.dmg')],
          operatingSystem: 'macos',
        ),
        isTrue,
      );
      expect(
        hasAssetsForCurrentPlatform(
          [mkAsset('Maprisma-Radio-0.6.0.exe')],
          operatingSystem: 'freebsd',
        ),
        isTrue,
      );

      final app = UpdateApp(
        id: 'radio',
        repo: 'maprisma/radio',
        assetPrefix: 'Maprisma-Radio',
        version: '0.5.8',
      );

      // 1. Linux ignores pre-existing cached Windows-only release on start() and from feed on checkNow().
      final linuxPaths = UpdatePaths(
        configFile: p.join(tmp.path, 'plat_linux/updates.json'),
        cacheDir: p.join(tmp.path, 'plat_linux/cache'),
      );
      final linuxStore = UpdateStore(linuxPaths);
      linuxStore.writeAppCache(
        'radio',
        AppUpdateCache(
          current: '0.5.8',
          latest: '0.6.0',
          releaseUrl: Uri.parse('https://github.com/maprisma/radio/releases/tag/v0.6.0'),
          assets: [
            mkAsset('Maprisma-Radio-0.6.0-Windows-x64.zip'),
            mkAsset('Maprisma-Radio-0.6.0-Setup.exe'),
          ],
        ),
      );

      final linuxFetcher = _FakeFetcher()
        ..replies[defaultReleasesUrl] = Reply(
          200,
          jsonEncode({
            'ok': true,
            'repos': {
              'maprisma/radio': {
                'version': 'v0.6.0',
                'releaseUrl': 'https://github.com/maprisma/radio/releases/tag/v0.6.0',
                'assets': [
                  {
                    'name': 'Maprisma-Radio-0.6.0-Windows-x64.zip',
                    'size': 2048,
                    'url': 'https://github.com/maprisma/radio/releases/download/v0.6.0/Maprisma-Radio-0.6.0-Windows-x64.zip',
                  },
                  {
                    'name': 'Maprisma-Radio-0.6.0-Setup.exe',
                    'size': 4096,
                    'url': 'https://github.com/maprisma/radio/releases/download/v0.6.0/Maprisma-Radio-0.6.0-Setup.exe',
                  },
                ],
              },
            },
          }),
        )
        ..replies[defaultCompatFeedUrl] = Reply(200, jsonEncode({'schema': 1, 'advisories': []}));

      final linuxUpdater = Updater(
        app,
        fetcher: linuxFetcher,
        paths: linuxPaths,
        operatingSystem: 'linux',
        environment: const {'XDG_CURRENT_DESKTOP': 'COSMIC'},
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
      );
      addTearDown(linuxUpdater.dispose);

      // Even before checkNow(), start() must ignore the cached Windows-only release.
      await linuxUpdater.start();
      expect(linuxUpdater.current.hasUpdate, isFalse);
      expect(linuxUpdater.current.latest, isNull);

      final linuxFeedStatus = await linuxUpdater.checkNow(force: true);
      expect(linuxFeedStatus.hasUpdate, isFalse);
      expect(linuxFeedStatus.latest, isNull);
      expect(linuxStore.readAppCache('radio')?.latest, isNull);

      // 2. Linux accepts .AppImage, .tar.gz, and empty assets.
      for (final assetList in [
        [
          {
            'name': 'Maprisma-Radio-0.6.1-x86_64.AppImage',
            'size': 2048,
            'url': 'https://github.com/maprisma/radio/releases/download/v0.6.1/Maprisma-Radio-0.6.1-x86_64.AppImage',
          },
        ],
        [
          {
            'name': 'Maprisma-Radio-0.6.1-linux-x64.tar.gz',
            'size': 2048,
            'url': 'https://github.com/maprisma/radio/releases/download/v0.6.1/Maprisma-Radio-0.6.1-linux-x64.tar.gz',
          },
        ],
        <Map<String, dynamic>>[],
      ]) {
        linuxFetcher.replies[defaultReleasesUrl] = Reply(
          200,
          jsonEncode({
            'ok': true,
            'repos': {
              'maprisma/radio': {
                'version': 'v0.6.1',
                'releaseUrl': 'https://github.com/maprisma/radio/releases/tag/v0.6.1',
                'assets': assetList,
              },
            },
          }),
        );
        final st = await linuxUpdater.checkNow(force: true);
        expect(st.hasUpdate, isTrue);
        expect(st.latest?.version, '0.6.1');
      }

      // 3. Windows ignores Linux-only .AppImage/.tar.gz release and accepts .exe/-Windows-x64.zip.
      final winPaths = UpdatePaths(
        configFile: p.join(tmp.path, 'plat_win/updates.json'),
        cacheDir: p.join(tmp.path, 'plat_win/cache'),
      );
      final winFetcher = _FakeFetcher()
        ..replies[defaultReleasesUrl] = Reply(
          200,
          jsonEncode({
            'ok': true,
            'repos': {
              'maprisma/radio': {
                'version': 'v0.6.2',
                'releaseUrl': 'https://github.com/maprisma/radio/releases/tag/v0.6.2',
                'assets': [
                  {
                    'name': 'Maprisma-Radio-0.6.2-x86_64.AppImage',
                    'size': 2048,
                    'url': 'https://github.com/maprisma/radio/releases/download/v0.6.2/Maprisma-Radio-0.6.2-x86_64.AppImage',
                  },
                  {
                    'name': 'Maprisma-Radio-0.6.2-linux.tar.gz',
                    'size': 2048,
                    'url': 'https://github.com/maprisma/radio/releases/download/v0.6.2/Maprisma-Radio-0.6.2-linux.tar.gz',
                  },
                ],
              },
            },
          }),
        )
        ..replies[defaultCompatFeedUrl] = Reply(200, jsonEncode({'schema': 1, 'advisories': []}));

      final winUpdater = Updater(
        app,
        fetcher: winFetcher,
        paths: winPaths,
        operatingSystem: 'windows',
        environment: const {},
        runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
      );
      addTearDown(winUpdater.dispose);

      final winLinuxOnly = await winUpdater.checkNow(force: true);
      expect(winLinuxOnly.hasUpdate, isFalse);
      expect(winLinuxOnly.latest, isNull);

      winFetcher.replies[defaultReleasesUrl] = Reply(
        200,
        jsonEncode({
          'ok': true,
          'repos': {
            'maprisma/radio': {
              'version': 'v0.6.2',
              'releaseUrl': 'https://github.com/maprisma/radio/releases/tag/v0.6.2',
              'assets': [
                {
                  'name': 'Maprisma-Radio-0.6.2-Windows-x64.zip',
                  'size': 2048,
                  'url': 'https://github.com/maprisma/radio/releases/download/v0.6.2/Maprisma-Radio-0.6.2-Windows-x64.zip',
                },
              ],
            },
          },
        }),
      );
      final winZip = await winUpdater.checkNow(force: true);
      expect(winZip.hasUpdate, isTrue);
      expect(winZip.latest?.version, '0.6.2');

      winFetcher.replies[defaultReleasesUrl] = Reply(
        200,
        jsonEncode({
          'ok': true,
          'repos': {
            'maprisma/radio': {
              'version': 'v0.6.3',
              'releaseUrl': 'https://github.com/maprisma/radio/releases/tag/v0.6.3',
              'assets': [
                {
                  'name': 'Maprisma-Radio-0.6.3-Setup.exe',
                  'size': 2048,
                  'url': 'https://github.com/maprisma/radio/releases/download/v0.6.3/Maprisma-Radio-0.6.3-Setup.exe',
                },
              ],
            },
          },
        }),
      );
      final winExe = await winUpdater.checkNow(force: true);
      expect(winExe.hasUpdate, isTrue);
      expect(winExe.latest?.version, '0.6.3');
    });
  });
}
