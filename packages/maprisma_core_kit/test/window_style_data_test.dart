import 'dart:io';

import 'package:maprisma_core_kit/desktop.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Map<String, String> env;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('kit-window-style-');
    env = {'HOME': tmp.path, 'XDG_CONFIG_HOME': '${tmp.path}/config', 'XDG_STATE_HOME': '${tmp.path}/state'};
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('unset, unknown, oversized, symlink, or directory settings mean Solid', () {
    expect(resolvedWindowStyle(env), 'solid');
    File(windowsFilePath(env))
      ..createSync(recursive: true)
      ..writeAsStringSync('{"style": "rainbow"}');
    expect(chosenWindowStyle(env), 'solid');

    File(windowsFilePath(env)).writeAsStringSync('{"style": "glassy", "pad": "${'x' * 5000}"}');
    expect(chosenWindowStyle(env), 'solid');

    final real = File('${tmp.path}/real.json')..writeAsStringSync('{"style": "glassy"}');
    File(windowsFilePath(env)).deleteSync();
    Link(windowsFilePath(env)).createSync(real.path);
    expect(chosenWindowStyle(env), 'solid');

    Link(windowsFilePath(env)).deleteSync();
    Directory(windowsFilePath(env)).createSync();
    expect(chosenWindowStyle(env), 'solid');
  });

  test('chosen style and alpha; writing preserves other keys', () async {
    await writeWindowsSetting('theme_blur', true, env);
    await writeWindowsSetting('style', 'transparent', env);
    expect(readWindowsFile(env), {'theme_blur': true, 'style': 'transparent'});
    expect(windowAlpha(resolvedWindowStyle(env)), transparentAlpha);
    await writeWindowsSetting('style', 'glassy', env);
    expect(windowAlpha(resolvedWindowStyle(env)), glassyAlpha);
    expect(windowStyleChoices().map((c) => c.$1).toList(), windowStyles);
  });

  test('Follow the desktop: Omarchy toggles, else theme_blur', () async {
    await writeWindowsSetting('style', 'follow', env);
    expect(resolvedWindowStyle(env), 'solid');
    await writeWindowsSetting('theme_blur', true, env);
    expect(resolvedWindowStyle(env), 'glassy');

    final toggles = Directory('${env['XDG_STATE_HOME']}/omarchy/toggles/hypr')..createSync(recursive: true);
    expect(resolvedWindowStyle(env), 'transparent');
    File('${toggles.path}/window-glassy.lua').writeAsStringSync('');
    expect(resolvedWindowStyle(env), 'glassy');
    File('${toggles.path}/window-opaque.lua').writeAsStringSync('');
    expect(resolvedWindowStyle(env), 'solid');
  });
}
