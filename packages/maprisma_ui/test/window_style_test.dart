import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ui/window_style.dart';

void main() {
  late Directory tmp;
  late Map<String, String> env;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ui-window-style-');
    env = {'HOME': tmp.path, 'XDG_CONFIG_HOME': '${tmp.path}/config', 'XDG_STATE_HOME': '${tmp.path}/state'};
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
}
