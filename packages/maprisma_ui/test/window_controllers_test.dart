import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/process.dart' show RunOutput;
import 'package:maprisma_core_kit/testing.dart' show FakeProcessRunner;
import 'package:maprisma_ui/testing.dart';
import 'package:maprisma_ui/window.dart';
import 'package:maprisma_ui/window_style.dart';

Future<bool> _notOnHyprland() async => false;

void main() {
  group('WindowSizeController', () {
    testWidgets('restore resizes to a usable saved size only', (tester) async {
      final window = FakeWindowChannel();
      await WindowSizeController.restore(window, [900, 700]);
      await WindowSizeController.restore(window, [100, 50]);
      await WindowSizeController.restore(window, 'junk');
      await WindowSizeController.restore(window, null);
      expect(window.calls.map((c) => c.method), ['size', 'size']);
      expect(window.argumentsOf('size'), [
        [900, 700],
        [minWindowWidth, minWindowHeight],
      ]);
    });

    testWidgets('metrics changes save [w, h] under the key half a second later', (tester) async {
      final window = FakeWindowChannel(geometryAnswer: {'width': 1000, 'height': 720, 'free': true});
      final store = <String, Object?>{'size': [900, 700]};
      final reads = <String>[];
      final size = WindowSizeController(
        window: window,
        read: (k) {
          reads.add(k);
          return store[k];
        },
        write: (k, v) => store[k] = v,
        key: 'size',
        notUsers: _notOnHyprland,
      )..start();
      addTearDown(size.dispose);
      expect(reads, ['size']);
      expect(size.keeper.saved, (900, 700));
      tester.binding.handleMetricsChanged();
      await tester.pump(const Duration(milliseconds: 300));
      expect(store['size'], [900, 700]);
      await tester.pump(const Duration(milliseconds: 250));
      expect(store['size'], [1000, 720]);
      expect(store.keys, ['size']);
    });

    testWidgets('flush saves a pending resize at once; a not-free size is not saved', (tester) async {
      final window = FakeWindowChannel(geometryAnswer: {'width': 1100, 'height': 800, 'free': true});
      final saves = <Object?>[];
      final size = WindowSizeController(
        window: window,
        read: (_) => null,
        write: (k, v) async => saves.add(v),
        notUsers: _notOnHyprland,
      );
      addTearDown(size.dispose);
      size.resized();
      await tester.pump(const Duration(milliseconds: 10));
      await size.flush();
      expect(saves, [
        [1100, 800],
      ]);
      window.geometryAnswer = {'width': 1920, 'height': 1080, 'free': false};
      size.resized();
      await tester.pump(const Duration(milliseconds: 600));
      expect(saves, hasLength(1));
    });

    testWidgets('tiled (Maprisma Tiling) or Hyprland-owned sizes are not saved', (tester) async {
      final window = FakeWindowChannel(geometryAnswer: {'width': 1000, 'height': 720, 'free': true});
      final saves = <Object?>[];
      var tiled = true;
      var notUsers = false;
      final size = WindowSizeController(
        window: window,
        read: (_) => null,
        write: (k, v) => saves.add(v),
        tiled: () => tiled,
        notUsers: () async => notUsers,
      );
      addTearDown(size.dispose);
      size.resized();
      await tester.pump(const Duration(milliseconds: 600));
      expect(saves, isEmpty);
      tiled = false;
      notUsers = true;
      size.resized();
      await tester.pump(const Duration(milliseconds: 600));
      expect(saves, isEmpty);
      notUsers = false;
      size.resized();
      await tester.pump(const Duration(milliseconds: 600));
      expect(saves, hasLength(1));
    });

    testWidgets('dispose stops following metrics', (tester) async {
      final window = FakeWindowChannel(geometryAnswer: {'width': 1000, 'height': 720, 'free': true});
      final saves = <Object?>[];
      final size = WindowSizeController(window: window, read: (_) => null, write: (k, v) => saves.add(v), notUsers: _notOnHyprland)
        ..start()
        ..start();
      size.dispose();
      tester.binding.handleMetricsChanged();
      await tester.pump(const Duration(milliseconds: 600));
      expect(saves, isEmpty);
      expect(window.calls, isEmpty);
    });
  });

  group('WindowPlaceController', () {
    const clients = '[{"pid": 42, "floating": true, "fullscreen": 0, "at": [300, 200], "size": [800, 600]}]';
    WindowPlaceKeeper hypr({required (int, int)? saved, required Future<void> Function(int x, int y) save}) {
      final runner = FakeProcessRunner(fallback: const RunOutput(exitCode: 0, stdout: '[]', stderr: ''))
        ..on(['hyprctl', '-j', 'clients'], const RunOutput(exitCode: 0, stdout: clients, stderr: ''));
      return WindowPlaceKeeper(
        saved: saved,
        save: save,
        environment: const {'XDG_CURRENT_DESKTOP': 'Hyprland'},
        processRunner: runner,
        processId: 42,
        every: const Duration(seconds: 30),
        restoreDelay: const Duration(milliseconds: 1),
      );
    }

    testWidgets('reads the saved place under the key and saves samples as [x, y]', (tester) async {
      final store = <String, Object?>{'pos': [10, 20]};
      final place = WindowPlaceController(read: (k) => store[k], write: (k, v) => store[k] = v, key: 'pos', keeper: hypr);
      addTearDown(place.dispose);
      expect(place.keeper.active, isTrue);
      await tester.runAsync(() => place.flush());
      expect(store, {
        'pos': [300, 200],
      });
    });

    testWidgets('the place saved under the key counts: the same place is not written again', (tester) async {
      final writes = <Object?>[];
      final place = WindowPlaceController(
        read: (k) => k == 'pos' ? [300, 200] : null,
        write: (k, v) => writes.add(v),
        key: 'pos',
        keeper: hypr,
      );
      addTearDown(place.dispose);
      await tester.runAsync(() => place.flush());
      expect(writes, isEmpty);
    });

    testWidgets('hiding (lifecycle via the observer) samples the place', (tester) async {
      final store = <String, Object?>{};
      final place = WindowPlaceController(read: (k) => store[k], write: (k, v) => store[k] = v, keeper: hypr);
      addTearDown(place.dispose);
      place.start();
      await tester.runAsync(() async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        for (var i = 0; i < 50 && store.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      expect(store['window_position'], [300, 200]);
      place.dispose();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });

    testWidgets('inactive off Hyprland: nothing read from a desktop, nothing saved', (tester) async {
      final store = <String, Object?>{};
      final place = WindowPlaceController(read: (k) => store[k], write: (k, v) => store[k] = v)..start();
      addTearDown(place.dispose);
      expect(place.keeper.active, isFalse);
      await place.flush();
      expect(store, isEmpty);
    });
  });

  group('LookRefresher', () {
    testWidgets('reload: a different look goes to onChanged, the same or a failed read does not', (tester) async {
      var next = <String, dynamic>{'colors': {'background': '#000000'}};
      var fail = false;
      final changes = <Map<String, dynamic>>[];
      final looks = LookRefresher(
        read: () async => fail ? throw const FileSystemException('gone') : next,
        initial: const {'colors': {'background': '#000000'}},
        onChanged: changes.add,
      );
      addTearDown(looks.dispose);
      await looks.reload();
      expect(changes, isEmpty);
      next = {'colors': {'background': '#ffffff'}};
      await looks.reload();
      expect(changes, [next]);
      expect(looks.look, next);
      fail = true;
      await looks.reload();
      expect(changes, hasLength(1));
      expect(looks.look, next);
      looks.dispose();
    });

    testWidgets('every: read on the timer, and a WindowStyleWatcher while it runs', (tester) async {
      var reads = 0;
      final created = <WindowStyleWatcher>[];
      final looks = LookRefresher(
        read: () async {
          reads++;
          return const {};
        },
        initial: const {},
        onChanged: (_) {},
        every: const Duration(seconds: 5),
        createWindowStyle: () {
          final w = WindowStyleWatcher(watchDirectory: false, env: const {'XDG_CONFIG_HOME': '/nonexistent-maprisma'});
          created.add(w);
          return w;
        },
      )..start();
      expect(looks.windowStyle, same(created.single));
      await tester.pump(const Duration(seconds: 5));
      expect(reads, 1);
      await tester.pump(const Duration(seconds: 5));
      expect(reads, 2);
      looks.dispose();
      await tester.pump(const Duration(seconds: 10));
      expect(reads, 2);
    });

    testWidgets('no every: no timer and no window style watcher; watchWindowStyle false: none either', (tester) async {
      var reads = 0;
      final a = LookRefresher(read: () async => {'n': ++reads}, initial: const {}, onChanged: (_) {})..start();
      addTearDown(a.dispose);
      await tester.pump(const Duration(minutes: 1));
      expect(reads, 0);
      expect(a.windowStyle, isNull);
      final b = LookRefresher(
        read: () async => const {},
        initial: const {},
        onChanged: (_) {},
        every: const Duration(seconds: 1),
        watchWindowStyle: false,
        createWindowStyle: () => throw StateError('not wanted'),
      )..start();
      expect(b.windowStyle, isNull);
      a.dispose();
      b.dispose();
    });

    testWidgets('a platform brightness change reads the look', (tester) async {
      var reads = 0;
      final looks = LookRefresher(read: () async => {'n': ++reads}, initial: const {}, onChanged: (_) {})..start();
      addTearDown(looks.dispose);
      tester.binding.handlePlatformBrightnessChanged();
      await tester.pump();
      expect(reads, 1);
      looks.dispose();
    });

    testWidgets('resumed reads the look unless a read started under 2 s ago', (tester) async {
      var reads = 0;
      final looks = LookRefresher(read: () async => {'n': ++reads}, initial: const {}, onChanged: (_) {})..start();
      addTearDown(looks.dispose);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(reads, 1);
      expect(looks.isCooling, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(reads, 1, reason: 'cooling');
      await tester.pump(const Duration(seconds: 2));
      expect(looks.isCooling, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(reads, 2);
      // only resumed reads
      looks.lifecycle(AppLifecycleState.inactive);
      looks.lifecycle(AppLifecycleState.hidden);
      await tester.pump(const Duration(seconds: 3));
      expect(reads, 2);
    });

    testWidgets('after dispose a read in flight changes nothing', (tester) async {
      final gate = Completer<Map<String, dynamic>>();
      final changes = <Object>[];
      final looks = LookRefresher(read: () => gate.future, initial: const {}, onChanged: changes.add);
      final pending = looks.reload();
      looks.dispose();
      gate.complete({'colors': {}});
      await pending;
      expect(changes, isEmpty);
      await looks.reload();
      expect(changes, isEmpty);
    });
  });

  group('TitlebarSync', () {
    ThemeData themeFor(Brightness b) => ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff3366cc), brightness: b).copyWith(
        surface: const Color(0xff101820),
        onSurface: const Color(0xffe0e0e0),
        outlineVariant: const Color(0xff404040),
      ),
    );

    test('bool form: titlebar(dark) from the theme for the platform brightness', () async {
      final window = FakeWindowChannel();
      var platform = Brightness.dark;
      final seen = <Brightness>[];
      final sync = TitlebarSync(
        window: window,
        theme: (b) {
          seen.add(b);
          return themeFor(b);
        },
        platformBrightness: () => platform,
      );
      await sync.sync();
      platform = Brightness.light;
      await sync.sync();
      expect(seen, [Brightness.dark, Brightness.light]);
      expect(window.argumentsOf('titlebar'), [true, false]);
    });

    test('the theme decides dark, not the platform', () async {
      final window = FakeWindowChannel();
      final sync = TitlebarSync(window: window, theme: (_) => themeFor(Brightness.light), platformBrightness: () => Brightness.dark);
      await sync.sync();
      expect(window.argumentsOf('titlebar'), [false]);
    });

    test('colours: surface, onSurface, outlineVariant as #rrggbb', () async {
      final window = FakeWindowChannel();
      final sync = TitlebarSync(window: window, theme: themeFor, colors: true, platformBrightness: () => Brightness.dark);
      await sync.sync();
      expect(window.argumentsOf('titlebar'), [
        {'dark': true, 'background': '#101820', 'foreground': '#e0e0e0', 'border': '#404040'},
      ]);
    });

    testWidgets('default platform brightness comes from the binding', (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final window = FakeWindowChannel();
      Brightness? seen;
      await TitlebarSync(
        window: window,
        theme: (b) {
          seen = b;
          return themeFor(b);
        },
      ).sync();
      expect(seen, Brightness.dark);
    });
  });
}
