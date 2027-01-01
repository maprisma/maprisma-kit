import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/window_style.dart';

void main() {
  late Directory tmp;
  late Map<String, String> env;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ui-window-style-');
    env = {
      'HOME': tmp.path,
      if (Platform.isWindows) 'USERPROFILE': tmp.path,
      'XDG_CONFIG_HOME': '${tmp.path}/config',
      'XDG_STATE_HOME': '${tmp.path}/state',
    };
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('WindowStyleWatcher resolves initial alpha and updates on refreshAll', () async {
    final watcher = WindowStyleWatcher(every: const Duration(hours: 1), env: env);
    addTearDown(watcher.dispose);
    expect(watcher.value, 1.0);

    await writeWindowsSetting('style', 'glassy', env);
    WindowStyleWatcher.refreshAll();
    expect(watcher.value, glassyAlpha);

    await writeWindowsSetting('style', 'transparent', env);
    watcher.refresh();
    expect(watcher.value, transparentAlpha);
  });

  test('WindowStyleWatcher.refreshAll tolerates a listener disposing another watcher', () async {
    final w1 = WindowStyleWatcher(every: const Duration(hours: 1), env: env);
    final w2 = WindowStyleWatcher(every: const Duration(hours: 1), env: env);
    final w3 = WindowStyleWatcher(every: const Duration(hours: 1), env: env);
    addTearDown(w1.dispose);
    addTearDown(w3.dispose);
    var disposed = false;
    w1.addListener(() {
      if (!disposed) {
        disposed = true;
        w2.dispose();
      }
    });

    await writeWindowsSetting('style', 'glassy', env);
    expect(() => WindowStyleWatcher.refreshAll(), returnsNormally);
    expect(disposed, isTrue);
    expect(w1.value, glassyAlpha);
    expect(w3.value, glassyAlpha);
  });

  test('withWindowAlpha scales scaffold/cards and keeps floating dialogs/menus solid', () {
    final base = ThemeData.dark();
    expect(identical(withWindowAlpha(base, 1.0), base), isTrue);

    final glassy = withWindowAlpha(base, glassyAlpha);
    expect(glassy.scaffoldBackgroundColor.a, closeTo(glassyAlpha, 1e-6));
    expect(glassy.colorScheme.surfaceContainer.a, closeTo((1 + glassyAlpha) / 2, 1e-6));
    expect(glassy.dialogTheme.backgroundColor!.a, 1.0);
    expect(glassy.popupMenuTheme.color!.a, 1.0);
  });

  test('WindowStyleWatcher skips re-reading unchanged windows.json and notifies only on alpha change', () async {
    await writeWindowsSetting('style', 'glassy', env);
    var reads = 0;
    var notifications = 0;
    final watcher = WindowStyleWatcher(
      every: const Duration(milliseconds: 25),
      env: env,
      watchDirectory: false,
      readSettings: (e) {
        reads++;
        return readWindowsFile(e);
      },
    );
    addTearDown(watcher.dispose);
    watcher.addListener(() => notifications++);

    expect(watcher.value, glassyAlpha);
    expect(reads, 1);

    // Several timer ticks and explicit refreshes without file changes must not re-read or notify.
    await Future<void>.delayed(const Duration(milliseconds: 90));
    watcher.refresh();
    watcher.refresh();
    expect(reads, 1);
    expect(notifications, 0);

    // Rewriting an unrelated key changes the file (1 re-read), but resolved alpha stays glassy -> no notification.
    await writeWindowsSetting('theme_blur', true, env);
    watcher.refresh();
    expect(reads, 2);
    expect(notifications, 0);

    // Changing style changes resolved alpha -> re-reads once and notifies once.
    await writeWindowsSetting('style', 'transparent', env);
    watcher.refresh();
    expect(reads, 3);
    expect(watcher.value, transparentAlpha);
    expect(notifications, 1);
  });

  test('WindowStyleWatcher pause() stops polling and resume() catches up', () async {
    await writeWindowsSetting('style', 'solid', env);
    var stats = 0;
    var reads = 0;
    final watcher = WindowStyleWatcher(
      every: const Duration(milliseconds: 20),
      env: env,
      watchDirectory: false,
      statFile: (path) {
        stats++;
        return fileStatStamp(path, noFollow: true);
      },
      readSettings: (e) {
        reads++;
        return readWindowsFile(e);
      },
    );
    addTearDown(watcher.dispose);

    watcher.pause();
    expect(watcher.paused, isTrue);
    final statsAtPause = stats;
    final readsAtPause = reads;

    await writeWindowsSetting('style', 'glassy', env);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(stats, statsAtPause);
    expect(reads, readsAtPause);
    expect(watcher.value, 1.0);

    watcher.resume();
    expect(watcher.paused, isFalse);
    expect(watcher.value, glassyAlpha);
    expect(reads, readsAtPause + 1);
  });

  test('WindowStyleWatcher Directory.watch picks up atomic rename without waiting for timer', () async {
    await writeWindowsSetting('style', 'solid', env);
    final watcher = WindowStyleWatcher(every: const Duration(hours: 1), env: env);
    addTearDown(watcher.dispose);
    expect(watcher.value, 1.0);

    await writeWindowsSetting('style', 'glassy', env);
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (watcher.value != glassyAlpha && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(watcher.value, glassyAlpha);
  });

  test('WindowStyleWatcher follow mode updates on Omarchy toggle change without re-reading windows.json', () async {
    await writeWindowsSetting('style', 'follow', env);
    final toggles = Directory('${env['XDG_STATE_HOME']}/omarchy/toggles/hypr')..createSync(recursive: true);
    var reads = 0;
    final watcher = WindowStyleWatcher(
      every: const Duration(hours: 1),
      env: env,
      watchDirectory: false,
      readSettings: (e) {
        reads++;
        return readWindowsFile(e);
      },
    );
    addTearDown(watcher.dispose);

    expect(watcher.value, transparentAlpha);
    expect(reads, 1);

    File('${toggles.path}/window-glassy.lua').writeAsStringSync('');
    watcher.refresh();
    expect(watcher.value, glassyAlpha);
    expect(reads, 1);
  });

  testWidgets('WindowStyleWatcher pauses while app lifecycle is hidden and resumes on resumed', (tester) async {
    await tester.runAsync(() => writeWindowsSetting('style', 'solid', env));
    var stats = 0;
    final watcher = WindowStyleWatcher(
      every: const Duration(milliseconds: 50),
      env: env,
      watchDirectory: false,
      statFile: (path) {
        stats++;
        return fileStatStamp(path, noFollow: true);
      },
    );
    try {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(watcher.paused, isTrue);
      final statsWhileHidden = stats;

      await tester.pump(const Duration(milliseconds: 250));
      expect(stats, statsWhileHidden);

      await tester.runAsync(() => writeWindowsSetting('style', 'glassy', env));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(watcher.paused, isFalse);
      expect(watcher.value, glassyAlpha);
    } finally {
      watcher.dispose();
    }
  });
}
