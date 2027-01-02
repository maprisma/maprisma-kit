import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/net.dart';
import 'package:maprisma_core_kit/process.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:maprisma_ui/update.dart';

final class _MockFetcher implements Fetcher {
  _MockFetcher(this.replies);
  final Map<String, Reply> replies;

  @override
  Future<Reply> get(
    String url, {
    Map<String, String> headers = const {},
    int maxBytes = 8 << 20,
    String? etag,
  }) async {
    return replies[url] ?? Reply(404, '');
  }
}

// Widget callbacks start real file operations. Wait for the observable
// result while advancing both the real event loop and Flutter's fake clock.
Future<void> _pumpUntil(WidgetTester tester, Future<bool> Function() ready) async {
  final deadline = Stopwatch()..start();
  while (deadline.elapsed < const Duration(seconds: 5)) {
    await tester.pump(const Duration(milliseconds: 10));
    if (await ready()) {
      await tester.pumpAndSettle();
      return;
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  fail('Update operation did not complete within five seconds');
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('maprisma-ui-update-test-');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  UpdatePaths makePaths(String name) => UpdatePaths(
    configFile: '${tmp.path}/$name/config/updates.json',
    cacheDir: '${tmp.path}/$name/cache',
  );

  testWidgets('UpdateHeaderButton hides when ok, shows Update available with menu & Update needed when compat hit', (tester) async {
    final fetcher = _MockFetcher({
      defaultReleasesUrl: Reply(
        200,
        jsonEncode({
          'ok': true,
          'repos': {
            'maprisma/launcher': {
              'version': 'v0.6.0',
              'releaseUrl': 'https://github.com/maprisma/launcher/releases/tag/v0.6.0',
            },
          },
        }),
      ),
      defaultCompatFeedUrl: Reply(200, jsonEncode({'schema': 1, 'advisories': []})),
    });

    final updater = Updater(
      UpdateApp(id: 'launcher', repo: 'maprisma/launcher', assetPrefix: 'Maprisma-Launcher', version: '0.5.8'),
      fetcher: fetcher,
      paths: makePaths('header1'),
      environment: const {'XDG_CURRENT_DESKTOP': 'COSMIC'},
      processRunner: FakeProcessRunner(),
    );
    addTearDown(updater.dispose);

    var settingsOpened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            actions: [
              UpdateHeaderButton(
                updater: updater,
                onOpenSettings: () => settingsOpened = true,
              ),
            ],
          ),
        ),
      ),
    );

    // Initially hidden when status is unknown/no update.
    expect(find.byKey(const ValueKey('maprisma-update-header-button')), findsNothing);

    // After check finds v0.6.0, button appears with "Update available".
    await tester.runAsync(() => updater.checkNow(force: true));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('maprisma-update-header-button')), findsOneWidget);
    expect(find.text('Update available'), findsOneWidget);

    // Open menu and tap "Update settings…".
    await tester.tap(find.byKey(const ValueKey('maprisma-update-header-button')));
    await tester.pumpAndSettle();
    expect(find.text('Release notes'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('maprisma-update-menu-settings')));
    await tester.pumpAndSettle();
    expect(settingsOpened, isTrue);
    updater.dispose();
  });

  testWidgets('UpdateHeaderButton shows Update needed when compat advisory requires fix', (tester) async {
    final fetcher = _MockFetcher({
      defaultReleasesUrl: Reply(200, jsonEncode({'ok': true, 'repos': {}})),
      defaultCompatFeedUrl: Reply(
        200,
        jsonEncode({
          'schema': 1,
          'advisories': [
            {
              'id': 'cosmic-fix',
              'severity': 'warning',
              'status': 'fix_available',
              'desktops': ['cosmic'],
              'trigger': {'package': 'cosmic-comp', 'min_version': '1.12.0'},
              'affected_apps': [{'id': 'launcher', 'fixed_in': '0.6.0'}],
              'title': {'en': 'COSMIC 1.12 panel fix'},
              'hint': {'en': 'Update to 0.6.0'},
            },
          ],
        }),
      ),
    });

    final updater = Updater(
      UpdateApp(id: 'launcher', repo: 'maprisma/launcher', assetPrefix: 'Maprisma-Launcher', version: '0.5.8'),
      fetcher: fetcher,
      paths: makePaths('compat1'),
      environment: const {'XDG_CURRENT_DESKTOP': 'COSMIC'},
      processRunner: FakeProcessRunner(fallback: const RunOutput(exitCode: 0))
        ..prints('pacman', 'cosmic-comp 1:1.12.0-1.1\n'),
      which: (cmd) => cmd == 'pacman' ? '/usr/bin/pacman' : null,
    );
    addTearDown(updater.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(actions: [UpdateHeaderButton(updater: updater)]),
        ),
      ),
    );
    await tester.runAsync(() => updater.checkNow(force: true));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('maprisma-update-header-button')), findsOneWidget);
    expect(find.text('Update needed'), findsOneWidget);
    updater.dispose();
  });

  testWidgets('UpdateSettingsSection lets user change schedule, toggle compat, and check now', (tester) async {
    final fetcher = _MockFetcher({
      defaultReleasesUrl: Reply(200, jsonEncode({'ok': true, 'repos': {}})),
      defaultCompatFeedUrl: Reply(200, jsonEncode({'schema': 1, 'advisories': []})),
    });

    final updater = Updater(
      UpdateApp(id: 'launcher', repo: 'maprisma/launcher', assetPrefix: 'Maprisma-Launcher', version: '0.5.8'),
      fetcher: fetcher,
      paths: makePaths('settings1'),
      environment: const {'XDG_CURRENT_DESKTOP': 'COSMIC'},
      processRunner: FakeProcessRunner(),
    );
    addTearDown(updater.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [UpdateSettingsSection(updater: updater)],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('maprisma-update-settings-section')), findsOneWidget);
    expect(find.text('Check for updates'), findsOneWidget);
    expect(find.text('Desktop compatibility hints'), findsOneWidget);

    await tester.tap(find.text('Daily'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weekly').last);
    await _pumpUntil(tester, () async => (await updater.prefs()).schedule == UpdateSchedule.weekly);
    expect((await updater.prefs()).schedule, UpdateSchedule.weekly);

    // Toggle compat switch off and verify persistence.
    await tester.tap(find.byKey(const ValueKey('maprisma-update-compat-toggle')));
    await _pumpUntil(tester, () async => !(await updater.prefs()).compat);
    expect((await updater.prefs()).compat, isFalse);

    // Tap Check now.
    await tester.tap(find.byKey(const ValueKey('maprisma-update-check-now')));
    await _pumpUntil(tester, () async => updater.current.checkedAt != null && !updater.current.checking);
    expect(updater.current.checkedAt, isNotNull);
    expect((await updater.prefs()).schedule, UpdateSchedule.weekly);
    updater.dispose();
  });

  testWidgets('showUpdateProgressDialog shows manual restart message instead of exiting when relaunch returns false', (tester) async {
    final fetcher = _MockFetcher({
      defaultReleasesUrl: Reply(
        200,
        jsonEncode({
          'ok': true,
          'repos': {
            'maprisma/settings': {
              'version': 'v0.6.0',
              'releaseUrl': 'https://github.com/maprisma/settings/releases/tag/v0.6.0',
            },
          },
        }),
      ),
      defaultCompatFeedUrl: Reply(200, jsonEncode({'schema': 1, 'advisories': []})),
    });

    var exited = false;
    final updater = Updater(
      UpdateApp(id: 'settings', repo: 'maprisma/settings', assetPrefix: 'Maprisma-Settings', version: '0.5.8'),
      fetcher: fetcher,
      paths: makePaths('manual_restart'),
      environment: const {'XDG_CURRENT_DESKTOP': 'COSMIC'},
      exePath: '/usr/bin/maprisma-settings',
      customUpdate: () async {},
      processRunner: FakeProcessRunner(),
    );
    addTearDown(updater.dispose);
    await tester.runAsync(() => updater.checkNow(force: true));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showUpdateProgressDialog(
                context,
                updater,
                onExit: () => exited = true,
              ),
              child: const Text('Start'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();

    expect(exited, isFalse);
    expect(find.text('Update complete'), findsOneWidget);
    expect(find.text('Restart the app to finish.'), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('maprisma-update-progress-dialog')), findsNothing);
    updater.dispose();
  });

  testWidgets('managed Linux updates report when Settings starts or fails to launch', (tester) async {
    final exe = '${tmp.path}/.local/lib/maprisma-theme/maprisma-theme';
    final receipt = File('${tmp.path}/.local/state/maprisma-settings/installed/theme.json');
    receipt.parent.createSync(recursive: true);
    receipt.writeAsStringSync(jsonEncode({
      'schema': 1,
      'id': 'theme',
      'paths': [{'path': exe}],
    }));
    var launches = 0;
    final updater = Updater(
      UpdateApp(id: 'theme', repo: 'maprisma/theme', assetPrefix: 'Maprisma-Theme', version: '0.8.16'),
      fetcher: _MockFetcher({
        defaultReleasesUrl: Reply(200, '{"repos":{"maprisma/theme":{"version":"v0.8.17"}}}'),
        defaultCompatFeedUrl: Reply(200, '{"schema":1,"advisories":[]}'),
      }),
      paths: makePaths('managed'),
      environment: {'HOME': tmp.path},
      exePath: exe,
      which: (cmd) => cmd == 'maprisma-settings-core' ? '/usr/bin/$cmd' : null,
      processRunner: FakeProcessRunner(),
      spawnDetached: (_, args, env) async {
        expect(args, ['update', 'theme']);
        expect(env['MAPRISMA_UPDATE_TARGET'], '0.8.17');
        if (++launches > 1) throw const ProcessException('cli', []);
      },
    );
    addTearDown(updater.dispose);
    await updater.checkNow(force: true);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ListView(children: [UpdateSettingsSection(updater: updater)])),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Update now'), findsOneWidget);
    for (final message in [
      'Update started in Maprisma Settings.',
      'Could not start the update in Maprisma Settings.',
    ]) {
      await tester.tap(find.byKey(const ValueKey('maprisma-update-action-now')));
      await tester.pumpAndSettle();
      expect(find.text(message), findsOneWidget);
    }
    expect(launches, 2);
  }, skip: !Platform.isLinux);

  testWidgets('pacmanHint uses short "How to update" label and shows full hint in SnackBar', (tester) async {
    final fetcher = _MockFetcher({
      defaultReleasesUrl: Reply(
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
      ),
      defaultCompatFeedUrl: Reply(200, jsonEncode({'schema': 1, 'advisories': []})),
    });

    final updater = Updater(
      UpdateApp(id: 'theme', repo: 'maprisma/theme', assetPrefix: 'Maprisma-Theme', version: '0.5.8'),
      fetcher: fetcher,
      paths: makePaths('pacman_hint'),
      operatingSystem: 'linux',
      environment: const {'XDG_CURRENT_DESKTOP': 'COSMIC'},
      exePath: '/usr/bin/maprisma-theme',
      which: (_) => null,
      processRunner: FakeProcessRunner(),
    );
    addTearDown(updater.dispose);
    await tester.runAsync(() => updater.checkNow(force: true));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [UpdateSettingsSection(updater: updater)],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('How to update'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('maprisma-update-action-now')));
    await tester.pumpAndSettle();
    expect(find.text('Update with your system package manager (e.g. sudo pacman -Syu).'), findsOneWidget);
    updater.dispose();
  });

  testWidgets('UpdateSettingsSection rolls back toggle when setPrefs fails on newer schema', (tester) async {
    final paths = makePaths('schema_rollback');
    Directory(File(paths.configFile).parent.path).createSync(recursive: true);
    if (!Platform.isWindows) Process.runSync('chmod', ['700', File(paths.configFile).parent.path]);
    File(paths.configFile).writeAsStringSync('{"schema": 2}\n');
    if (!Platform.isWindows) Process.runSync('chmod', ['600', paths.configFile]);

    final updater = Updater(
      UpdateApp(id: 'launcher', repo: 'maprisma/launcher', assetPrefix: 'Maprisma-Launcher', version: '0.5.8'),
      fetcher: _MockFetcher({}),
      paths: paths,
      environment: const {'XDG_CURRENT_DESKTOP': 'COSMIC'},
      processRunner: FakeProcessRunner(),
    );
    addTearDown(updater.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [UpdateSettingsSection(updater: updater)],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Initially compat is true (default). Tapping tries to write over schema 2, fails, and rolls back to true.
    Switch switchWidget() => tester.widget<Switch>(find.descendant(
      of: find.byKey(const ValueKey('maprisma-update-compat-toggle')),
      matching: find.byType(Switch),
    ));
    expect(switchWidget().value, isTrue);
    expect(switchWidget().onChanged, isNotNull);

    await tester.tap(find.byKey(const ValueKey('maprisma-update-compat-toggle')));
    await _pumpUntil(tester, () async => switchWidget().value);
    expect(switchWidget().value, isTrue);
    expect(File(paths.configFile).readAsStringSync(), '{"schema": 2}\n');
    updater.dispose();
  });
}
