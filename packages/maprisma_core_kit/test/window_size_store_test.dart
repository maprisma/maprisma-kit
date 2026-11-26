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
}
