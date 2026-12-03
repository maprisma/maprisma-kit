// v0.3.2 review (agy round 1): bounded hyprctl and a failing position save, malformed addresses as
// FetchError, windows.json through the pinned folder, non-blocking kwinrc / COSMIC reads, finite
// COSMIC rounding, and runBounded with a failing stopWhen.
import 'dart:io';

import 'package:maprisma_core_kit/maprisma_core_kit.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('kit-032-'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('WindowPlaceKeeper: a failing save is no unhandled error, the next sample saves again', () async {
    final saved = <(int, int)>[];
    var fail = true;
    final keeper = WindowPlaceKeeper(
      saved: null,
      processId: 10,
      environment: const {},
      run: (_) async => ProcessResult(0, 0, '[{"pid": 10, "floating": true, "fullscreen": 0, "at": [5, 6]}]', ''),
      save: (x, y) async {
        if (fail) throw const FileSystemException('disk full');
        saved.add((x, y));
      },
    );
    await keeper.sample(); // must not throw
    fail = false;
    await keeper.sample();
    expect(saved, [(5, 6)]);
  });

  test('IoFetcher: a malformed address is a FetchError', () async {
    final fetcher = IoFetcher();
    addTearDown(fetcher.close);
    await expectLater(fetcher.get('https://[::1'), throwsA(isA<FetchError>()));
  });

  group('windows.json', () {
    late Map<String, String> env;
    setUp(() => env = {'HOME': tmp.path, 'XDG_CONFIG_HOME': '${tmp.path}/config', 'XDG_STATE_HOME': '${tmp.path}/state'});

    test('a group-writable maprisma folder is refused for writing', () async {
      final dir = Directory('${tmp.path}/config/maprisma')..createSync(recursive: true);
      Process.runSync('chmod', ['0777', dir.path]);
      await expectLater(writeWindowsSetting('style', 'glassy', env), throwsA(isA<FileSystemException>()));
      expect(File(windowsFilePath(env)).existsSync(), isFalse);
    });

    test('a hard-linked or group-writable windows.json is not read, and replaced on write', () async {
      await writeWindowsSetting('style', 'glassy', env);
      expect(chosenWindowStyle(env), 'glassy');
      final other = File('${tmp.path}/other.json')..writeAsStringSync('{"style": "transparent"}');
      File(windowsFilePath(env)).deleteSync();
      Link(windowsFilePath(env)).createSync(other.path); // never followed
      expect(chosenWindowStyle(env), 'solid');
      Link(windowsFilePath(env)).deleteSync();
      Process.runSync('ln', [other.path, windowsFilePath(env)]);
      expect(chosenWindowStyle(env), 'solid', reason: 'two hard links');
      await writeWindowsSetting('style', 'glassy', env);
      expect(other.readAsStringSync(), '{"style": "transparent"}', reason: 'the linked file is untouched');
      expect(chosenWindowStyle(env), 'glassy');
      Process.runSync('chmod', ['0666', windowsFilePath(env)]);
      expect(chosenWindowStyle(env), 'solid', reason: 'writable by others');
    });
  });

  test('tiledByMaprismaTiling: a FIFO at kwinrc never blocks', () {
    final config = Directory('${tmp.path}/config')..createSync();
    expect(Process.runSync('mkfifo', ['${config.path}/kwinrc']).exitCode, 0);
    final env = {'XDG_CURRENT_DESKTOP': 'KDE', 'XDG_CONFIG_HOME': config.path, 'XDG_DATA_HOME': '${tmp.path}/data'};
    expect(tiledByMaprismaTiling('com.maprisma.Chords', environment: env, systemData: '${tmp.path}/none'), isFalse);
  });

  test('COSMIC rounding: an endless radius falls back, a huge one is clamped', () {
    LookPaths paths() => LookPaths(
      config: p.join(tmp.path, '.config'),
      state: p.join(tmp.path, '.local', 'state'),
      cosmicSystem: p.join(tmp.path, 'system'),
    );
    void radius(String v) => File(p.join(tmp.path, '.config/cosmic/com.system76.CosmicTheme.Dark/v2/corner_radii'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('(\n    radius_s: ($v, 1.0, 1.0, 1.0),\n)');
    radius('9' * 400);
    expect(desktopLook(desktop: DesktopId.cosmic, paths: paths())['rounding'], 8);
    radius('900.0');
    expect(desktopLook(desktop: DesktopId.cosmic, paths: paths())['rounding'], 64);
  });

  test('runBounded: a throwing stopWhen stops nothing and raises nothing', () async {
    final (code, text) = await runBounded(
      ['/bin/sh', '-c', 'sleep 0.7; echo done'],
      timeout: const Duration(seconds: 5),
      stopWhen: () async => throw StateError('check failed'),
    );
    expect(code, 0);
    expect(text.trim(), 'done');
  });
}
