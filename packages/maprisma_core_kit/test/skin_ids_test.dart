import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/desktop.dart';
import 'package:maprisma_core_kit/skin.dart';
import 'package:test/test.dart';

void main() {
  test('ids and key', () {
    expect(skinKey, 'skin');
    expect(followSkin, 'follow');
    expect(appSkins, ['native', 'synthwave', 'cozy', 'terminal', 'disco', 'zen']);
    expect(perAppSkins, ['follow', 'native', 'synthwave', 'cozy', 'terminal', 'disco', 'zen']);
  });

  test('normalizeSkin trims, lower-cases and falls back to native', () {
    expect(normalizeSkin(null), 'native');
    expect(normalizeSkin(''), 'native');
    expect(normalizeSkin('  Synthwave '), 'synthwave');
    expect(normalizeSkin('ZEN'), 'zen');
    expect(normalizeSkin('neon'), 'native');
    expect(normalizeSkin('native'), 'native');
    for (final id in appSkins) {
      expect(normalizeSkin(id), id);
    }
  });

  test('normalizeAppSkin keeps follow/empty/null as follow and falls back unknown to native', () {
    expect(normalizeAppSkin(null), followSkin);
    expect(normalizeAppSkin(''), followSkin);
    expect(normalizeAppSkin('   '), followSkin);
    expect(normalizeAppSkin('follow'), followSkin);
    expect(normalizeAppSkin('  FOLLOW  '), followSkin);
    expect(normalizeAppSkin('  Synthwave '), 'synthwave');
    expect(normalizeAppSkin('ZEN'), 'zen');
    expect(normalizeAppSkin('neon'), 'native');
    expect(normalizeAppSkin('native'), 'native');
    for (final id in perAppSkins) {
      expect(normalizeAppSkin(id), id);
    }
  });

  test('skinLabel passes the English name through tr including follow', () {
    String tr(String s) => '<$s>';
    expect(
      perAppSkins.map((s) => skinLabel(s, tr)).toList(),
      ['<Follow Maprisma>', '<Native>', '<Synthwave>', '<Cozy>', '<Terminal>', '<Disco>', '<Zen>'],
    );
    expect(skinLabel(' FOLLOW ', tr), '<Follow Maprisma>');
    expect(skinLabel(null, tr), '<Native>');
    expect(skinLabel('Cozy ', tr), '<Cozy>');
  });

  group('windows.json global skin', () {
    late Directory tmp;
    late Map<String, String> env;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('core-skin-ids-');
      env = {'HOME': tmp.path, 'XDG_CONFIG_HOME': '${tmp.path}/config', 'XDG_STATE_HOME': '${tmp.path}/state'};
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('chosenGlobalSkin defaults to native and normalizes stored values', () async {
      expect(chosenGlobalSkin(env), 'native');

      await writeGlobalSkin('  Synthwave ', env);
      expect(chosenGlobalSkin(env), 'synthwave');

      await writeWindowsSetting(skinKey, 'follow', env);
      expect(chosenGlobalSkin(env), 'native');

      await writeWindowsSetting(skinKey, 'unknown-skin', env);
      expect(chosenGlobalSkin(env), 'native');

      await writeWindowsSetting(skinKey, 42, env);
      expect(chosenGlobalSkin(env), 'native');
    });

    test('writeGlobalSkin normalizes and preserves other windows.json keys', () async {
      await writeWindowsSetting('style', 'glassy', env);
      await writeGlobalSkin(' Disco ', env);

      final data = jsonDecode(File(windowsFilePath(env)).readAsStringSync()) as Map<String, dynamic>;
      expect(data['style'], 'glassy');
      expect(data[skinKey], 'disco');

      await writeGlobalSkin('follow', env);
      expect(readWindowsFile(env)[skinKey], 'native');
    });

    test('resolveAppSkin respects explicit app skin and falls back to globalSkin or env', () async {
      await writeGlobalSkin('terminal', env);

      expect(resolveAppSkin('zen', globalSkin: 'disco', env: env), 'zen');
      expect(resolveAppSkin('native', globalSkin: 'disco', env: env), 'native');
      expect(resolveAppSkin('neon', globalSkin: 'disco', env: env), 'native');

      expect(resolveAppSkin(null, globalSkin: ' Disco ', env: env), 'disco');
      expect(resolveAppSkin('', globalSkin: 'cozy', env: env), 'cozy');
      expect(resolveAppSkin('follow', globalSkin: 'follow', env: env), 'native');
      expect(resolveAppSkin('follow', env: env), 'terminal');
    });
  });
}
