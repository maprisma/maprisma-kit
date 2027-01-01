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

    test('defaults to 2s interval and parses clients JSON once per sample and once per restore try', () async {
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

      expect(keeper.every, const Duration(seconds: 2));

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

    test(
      'lifecycle cancels timer while hidden, keeps last sampled place when unmapped on hide/close, and restores it on resume',
      () async {
        var pos = (100, 100);
        var mapped = true;
        var clientQueries = 0;
        final saves = <(int, int)>[];
        final moves = <String>[];

        final keeper = WindowPlaceKeeper(
          saved: (100, 100),
          every: const Duration(milliseconds: 30),
          environment: hyprEnv,
          processId: 42,
          restoreDelay: const Duration(milliseconds: 5),
          run: (args) async {
            if (args.length == 2 && args[1] == 'clients') {
              clientQueries++;
              if (!mapped) return ProcessResult(0, 0, '[]', '');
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
            if (args.isNotEmpty && args[0] == 'eval') {
              moves.add(args[1]);
            }
            return ProcessResult(0, 0, '', '');
          },
          save: (x, y) async => saves.add((x, y)),
        );
        addTearDown(keeper.dispose);

        keeper.start();

        // Move while shown and wait for periodic sampling to capture (320, 240).
        pos = (320, 240);
        final deadline = DateTime.now().add(const Duration(seconds: 1));
        while (saves.isEmpty && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(saves, [(320, 240)]);

        // On real Hyprland the window is already unmapped when Flutter reports hidden, so clients
        // no longer lists it; the hide-time sample must keep the last sampled place (320, 240).
        pos = (410, 290);
        mapped = false;
        keeper.lifecycle(AppLifecycleStateName.hidden);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(saves, [(320, 240)]);

        final queriesWhileHidden = clientQueries;
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(clientQueries, queriesWhileHidden, reason: 'timer must stay cancelled while hidden');

        // Resume: Hyprland maps the window elsewhere, restore() moves it back to the last sampled
        // place (320, 240), and periodic sampling resumes.
        pos = (10, 20);
        mapped = true;
        keeper.lifecycle(AppLifecycleStateName.resumed);
        await Future<void>.delayed(const Duration(milliseconds: 70));
        expect(moves, isNotEmpty);
        expect(moves.last, contains('x = 320, y = 240'));
        expect(clientQueries, greaterThan(queriesWhileHidden));

        // Explicit flush while still mapped saves immediately.
        pos = (500, 400);
        await keeper.flush();
        expect(saves.last, (500, 400));

        // Flush after unmap on close must keep (500, 400) and never overwrite it.
        mapped = false;
        final savesBeforeUnmappedFlush = List<(int, int)>.from(saves);
        await keeper.flush();
        expect(saves, savesBeforeUnmappedFlush);

        // Restoring again still moves to (500, 400).
        pos = (15, 25);
        mapped = true;
        await keeper.restore();
        expect(moves.last, contains('x = 500, y = 400'));
      },
    );

    test('reads Hyprland IPC request socket for j/clients and j/monitors without spawning hyprctl', () async {
      final tmp = Directory.systemTemp.createTempSync('kit-hypr-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final sigDir = Directory('${tmp.path}/hypr/sig1')..createSync(recursive: true);
      final sockPath = '${sigDir.path}/.socket.sock';

      final received = <String>[];
      final server = await ServerSocket.bind(InternetAddress(sockPath, type: InternetAddressType.unix), 0);
      addTearDown(server.close);
      server.listen((client) {
        final buf = StringBuffer();
        client.listen((chunk) {
          buf.write(utf8.decode(chunk));
          final req = buf.toString();
          if (req == 'j/clients' || req == 'j/monitors') {
            received.add(req);
            final reply = req == 'j/clients'
                ? '[{"pid": 42, "floating": true, "fullscreen": 0, "at": [260, 180], "size": [800, 600]}]'
                : monitorsJson;
            client.write(reply);
            client.close();
          }
        });
      });

      final env = {
        'XDG_CURRENT_DESKTOP': 'Hyprland',
        'XDG_RUNTIME_DIR': tmp.path,
        'HYPRLAND_INSTANCE_SIGNATURE': 'sig1',
      };

      // Default transport (run: null) uses the socket directly.
      final defaultSaves = <(int, int)>[];
      final defaultKeeper = WindowPlaceKeeper(
        saved: null,
        environment: env,
        processId: 42,
        save: (x, y) async => defaultSaves.add((x, y)),
      );
      addTearDown(defaultKeeper.dispose);
      await defaultKeeper.sample();
      expect(defaultSaves, [(260, 180)]);
      expect(received, ['j/clients']);

      // With useSocket: true + fallback run, socket serves j/clients & j/monitors; only eval hits run.
      final fallbackCalls = <List<String>>[];
      final keeper = WindowPlaceKeeper(
        saved: (120, 80),
        environment: env,
        processId: 42,
        restoreDelay: const Duration(milliseconds: 5),
        useSocket: true,
        run: (args) async {
          fallbackCalls.add(args);
          return ProcessResult(0, 0, '', '');
        },
        save: (_, _) async {},
      );
      addTearDown(keeper.dispose);

      await keeper.restore();
      expect(received, ['j/clients', 'j/clients', 'j/monitors']);
      expect(fallbackCalls, hasLength(1));
      expect(fallbackCalls.single.first, 'eval');
    }, skip: Platform.isWindows ? 'Hyprland requires a Unix runtime directory' : false);

    test('falls back to hyprctl when IPC socket is missing, invalid, or signature is unsafe', () async {
      final tmp = Directory.systemTemp.createTempSync('kit-hypr-fb-');
      addTearDown(() => tmp.deleteSync(recursive: true));

      Future<(List<(int, int)>, int)> runSample(Map<String, String> env) async {
        final saves = <(int, int)>[];
        var fallbackCalls = 0;
        final keeper = WindowPlaceKeeper(
          saved: null,
          environment: env,
          processId: 42,
          useSocket: true,
          run: (args) async {
            fallbackCalls++;
            return ProcessResult(
              0,
              0,
              '[{"pid": 42, "floating": true, "fullscreen": 0, "at": [310, 220], "size": [800, 600]}]',
              '',
            );
          },
          save: (x, y) async => saves.add((x, y)),
        );
        addTearDown(keeper.dispose);
        await keeper.sample();
        return (saves, fallbackCalls);
      }

      // 1. Missing socket -> falls back to hyprctl.
      final (savesMissing, callsMissing) = await runSample({
        'XDG_CURRENT_DESKTOP': 'Hyprland',
        'XDG_RUNTIME_DIR': tmp.path,
        'HYPRLAND_INSTANCE_SIGNATURE': 'missing-sig',
      });
      expect(savesMissing, [(310, 220)]);
      expect(callsMissing, 1);

      // 2. Non-JSON reply from socket -> falls back to hyprctl.
      final badDir = Directory('${tmp.path}/hypr/bad-reply')..createSync(recursive: true);
      final badServer = await ServerSocket.bind(
        InternetAddress('${badDir.path}/.socket.sock', type: InternetAddressType.unix),
        0,
      );
      addTearDown(badServer.close);
      badServer.listen((client) {
        client.listen((_) {
          client.write('unknown request');
          client.close();
        });
      });
      final (savesBad, callsBad) = await runSample({
        'XDG_CURRENT_DESKTOP': 'Hyprland',
        'XDG_RUNTIME_DIR': tmp.path,
        'HYPRLAND_INSTANCE_SIGNATURE': 'bad-reply',
      });
      expect(savesBad, [(310, 220)]);
      expect(callsBad, 1);

      // 3. Path traversal in HYPRLAND_INSTANCE_SIGNATURE -> refuses socket, falls back to hyprctl.
      final (savesUnsafe, callsUnsafe) = await runSample({
        'XDG_CURRENT_DESKTOP': 'Hyprland',
        'XDG_RUNTIME_DIR': tmp.path,
        'HYPRLAND_INSTANCE_SIGNATURE': '../bad-reply',
      });
      expect(savesUnsafe, [(310, 220)]);
      expect(callsUnsafe, 1);
    });
  });
}
