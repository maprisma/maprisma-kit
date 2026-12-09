import 'package:maprisma_core_kit/skin.dart';
import 'package:test/test.dart';

void main() {
  test('ids and key', () {
    expect(skinKey, 'skin');
    expect(appSkins, ['native', 'synthwave', 'cozy', 'terminal', 'disco', 'zen']);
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

  test('skinLabel passes the English name through tr', () {
    String tr(String s) => '<$s>';
    expect(appSkins.map((s) => skinLabel(s, tr)).toList(),
        ['<Native>', '<Synthwave>', '<Cozy>', '<Terminal>', '<Disco>', '<Zen>']);
    expect(skinLabel(null, tr), '<Native>');
    expect(skinLabel('Cozy ', tr), '<Cozy>');
  });
}
