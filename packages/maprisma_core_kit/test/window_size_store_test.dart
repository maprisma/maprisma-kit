import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/desktop.dart';
import 'package:test/test.dart';

void main() {
  test('parseWindowSize and sizeToSave clamp minimums and reject invalid data', () {
    expect(parseWindowSize(null), isNull);
    expect(parseWindowSize('900x700'), isNull);
    expect(parseWindowSize([0, 700]), isNull);
    expect(parseWindowSize([double.nan, 700]), isNull);
    expect(parseWindowSize([90000, 700]), isNull);
    expect(parseWindowSize([900.4, 700.6]), (900, 701));
    expect(parseWindowSize([100, 50]), (minWindowWidth, minWindowHeight));

    final geo = {'width': 1000, 'height': 720, 'free': true};
    expect(sizeToSave(geo, null), (1000, 720));
    expect(sizeToSave(geo, (1000, 720)), isNull);
    expect(sizeToSave({...geo, 'free': false}, null), isNull);
  });

  test('parseWindowPosition, hyprPosition, hyprNotUsers, and onAMonitor', () {
    expect(parseWindowPosition([120, 80]), (120, 80));
    expect(parseWindowPosition([200000, 0]), isNull);
    expect(parseWindowPosition(['120', 80]), isNull);

    const clients = '''[
      {"pid": 10, "floating": true, "fullscreen": 0, "at": [100, 200], "size": [800, 600]},
      {"pid": 11, "floating": false, "fullscreen": 0, "at": [0, 0], "size": [960, 1080]},
      {"pid": 12, "floating": true, "fullscreen": 1, "at": [0, 0], "size": [1920, 1080]}
    ]''';
    expect(hyprNotUsers(clients, 10), isFalse);
    expect(hyprNotUsers(clients, 11), isTrue);
    expect(hyprNotUsers(clients, 12), isTrue);
    expect(hyprNotUsers(clients, 99), isNull);
    expect(hyprPosition(clients, 10), (100, 200));
    expect(hyprPosition(clients, 11), isNull);

    const monitors = '[{"x": 0, "y": 0, "width": 1920, "height": 1080, "scale": 1.0}]';
    expect(onAMonitor(monitors, (100, 100), (800, 600)), isTrue);
    expect(onAMonitor(monitors, (3000, 100), (800, 600)), isFalse);
  });

  test('tiledByMaprismaTiling reads KDE kwinrc script and floatingClasses', () {
    final home = Directory.systemTemp.createTempSync('kit-kwin-');
    addTearDown(() => home.deleteSync(recursive: true));
    Map<String, String> env([String desktop = 'KDE']) => {'HOME': home.path, 'XDG_CURRENT_DESKTOP': desktop};
    void kwinrc(String text) => File('${home.path}/.config/kwinrc')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);

    expect(tiledByMaprismaTiling('com.maprisma.Settings', environment: env(), systemData: '${home.path}/none'), isFalse);
    kwinrc('[Plugins]\nmaprisma-tilingEnabled=true\n');
    expect(tiledByMaprismaTiling('com.maprisma.Settings', environment: env(), systemData: '${home.path}/none'), isTrue);
    expect(tiledByMaprismaTiling('com.maprisma.Launcher', environment: env(), systemData: '${home.path}/none'), isFalse);
    expect(tiledByMaprismaTiling('com.maprisma.Settings', environment: env('COSMIC'), systemData: '${home.path}/none'), isFalse);
  });

  group('WindowPlaceKeeper performance & lifecycle', () {
    const hyprEnv = {'XDG_CURRENT_DESKTOP': 'Hyprland'};
    const monitorsJson = '[{"x": 0, "y": 0, "width": 1920, "height": 1080, "scale": 1.0}]';

    test('defaults to 10s interval and parses clients JSON once per sample and once per restore try', () async {
      var decodeCalls = 0;
      var clientQueries = 0;
      final moves = <String>[];
      final saves = <(int, int)>[];

      final keeper = WindowPlaceKeeper(
        saved: (120, 80),
        environment: hyprEnv,
        processId: 42,
        restoreDelay: const Duration(milliseconds: 5),
        decodeJson: (text) {
          decodeCalls++;
          return jsonDecode(text);
        },
        run: (args) async {
          if (args.length == 2 && args[1] == 'clients') {
            clientQueries++;
            // Unmapped on try 1 & 2, mapped at (10, 20) on try 3, moved to (250, 300) on try 4.
            if (clientQueries <= 2) return ProcessResult(0, 0, '[]', '');
            if (clientQueries == 3) {
              return ProcessResult(
                0,
                0,
                '[{"pid": 42, "floating": true, "fullscreen": 0, "at": [10, 20], "size": [800, 600]}]',
                '',
              );
            }
            return ProcessResult(
              0,
              0,
              '[{"pid": 42, "floating": true, "fullscreen": 0, "at": [250, 300], "size": [800, 600]}]',
              '',
            );
          }
          if (args.length == 2 && args[1] == 'monitors') {
            return ProcessResult(0, 0, monitorsJson, '');
          }
          if (args.isNotEmpty && args[0] == 'eval') {
            moves.add(args[1]);
          }
          return ProcessResult(0, 0, '', '');
        },
        save: (x, y) async => saves.add((x, y)),
      );
      addTearDown(keeper.dispose);

      expect(keeper.every, const Duration(seconds: 10));

      // restore(): 3 client queries (2 retries + 1 mapped) -> exactly 3 JSON decodes of clients.
      await keeper.restore();
      expect(clientQueries, 3);
      expect(decodeCalls, 3);
      expect(moves, hasLength(1));
      expect(moves.single, contains('x = 120, y = 80'));

      // sample(): 1 client query -> exactly 1 JSON decode.
      decodeCalls = 0;
      await keeper.sample();
      expect(decodeCalls, 1);
      expect(saves, [(250, 300)]);
    });

    test('start() is idempotent and does not leak a second timer', () async {
      var sampleRuns = 0;
      final keeper = WindowPlaceKeeper(
        saved: null,
        every: const Duration(milliseconds: 35),
        environment: hyprEnv,
        processId: 42,
        run: (args) async {
          if (args.length == 2 && args[1] == 'clients') sampleRuns++;
          return ProcessResult(
            0,
            0,
            '[{"pid": 42, "floating": true, "fullscreen": 0, "at": [100, 100], "size": [800, 600]}]',
            '',
          );
        },
        save: (_, _) async {},
      );
      addTearDown(keeper.dispose);

      keeper.start();
      keeper.start();
      keeper.start();

      // Over ~90ms with a 35ms period, one timer ticks 2 times (3 timers would tick 6+ times).
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(sampleRuns, inInclusiveRange(1, 3));

      // After dispose, no leaked timer keeps firing.
      keeper.dispose();
      final afterDispose = sampleRuns;
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(sampleRuns, afterDispose);
    });

    test('lifecycle cancels timer while hidden, saves position on hide/close, and resumes when shown', () async {
      var pos = (100, 100);
      var clientQueries = 0;
      final saves = <(int, int)>[];

      final keeper = WindowPlaceKeeper(
        saved: (100, 100),
        every: const Duration(milliseconds: 30),
        environment: hyprEnv,
        processId: 42,
        restoreDelay: const Duration(milliseconds: 5),
        run: (args) async {
          if (args.length == 2 && args[1] == 'clients') {
            clientQueries++;
            return ProcessResult(
              0,
              0,
              '[{"pid": 42, "floating": true, "fullscreen": 0, "at": [${pos.$1}, ${pos.$2}], "size": [800, 600]}]',
              '',
            );
          }
          if (args.length == 2 && args[1] == 'monitors') {
            return ProcessResult(0, 0, monitorsJson, '');
          }
          return ProcessResult(0, 0, '', '');
        },
        save: (x, y) async => saves.add((x, y)),
      );
      addTearDown(keeper.dispose);

      keeper.start();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Move window and hide: must save the new position AND cancel the periodic timer.
      pos = (320, 240);
      keeper.lifecycle(AppLifecycleStateName.hidden);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(saves, [(320, 240)]);

      final queriesWhileHidden = clientQueries;
      await Future<void>.delayed(const Duration(milliseconds: 110));
      expect(clientQueries, queriesWhileHidden, reason: 'timer must stay cancelled while hidden');

      // Resume: restarts timer and restores.
      keeper.lifecycle(AppLifecycleStateName.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(clientQueries, greaterThan(queriesWhileHidden));

      // Move window and flush on close: position is saved immediately.
      pos = (500, 400);
      await keeper.flush();
      expect(saves.last, (500, 400));
    });
  });
}
