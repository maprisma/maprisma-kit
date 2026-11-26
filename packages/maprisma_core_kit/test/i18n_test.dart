import 'dart:convert';

import 'package:maprisma_core_kit/i18n.dart';
import 'package:test/test.dart';

void main() {
  test('language normalization and systemLanguage detection', () {
    expect(maprismaLanguages, hasLength(8));
    expect(normalizeLanguageCode('de_DE.UTF-8'), 'de');
    expect(normalizeLanguageCode('pt-BR'), 'pt');
    expect(normalizeLanguageCode('C.UTF-8'), 'en');
    expect(normalizeLanguageCode('POSIX'), 'en');
    expect(normalizeLanguageCode('sv_SE'), 'en');

    expect(systemLanguage(environment: {'LC_ALL': 'fr_FR.UTF-8', 'LANG': 'de_DE.UTF-8'}), 'fr');
    expect(systemLanguage(environment: {'LC_ALL': 'C', 'LANG': 'nl_NL.UTF-8'}), 'nl');
    expect(systemLanguage(environment: {}), 'en');
  });

  test('MaprismaI18n translates, formats {0} and {0:.2f}, and supports JSON catalogs', () {
    final i18n = MaprismaI18n.fromJsonCatalogs(
      jsonCatalogs: {
        'de': jsonEncode({'Ask': 'Fragen', 'Opens {0} in {1:.1f}s': 'Öffnet {0} in {1:.1f}s'}),
      },
    );

    expect(i18n.currentLanguage, 'en');
    expect(i18n.tr('Ask'), 'Ask');
    expect(i18n.languageName('de'), 'Deutsch');
    expect(i18n.hasTranslation('de', 'Ask'), isTrue);
    expect(i18n.hasTranslation('de', 'Unknown'), isFalse);

    i18n.setLanguage('auto', {'LANG': 'de_DE.UTF-8'});
    expect(i18n.currentLanguage, 'de');
    expect(i18n.tr('Ask'), 'Fragen');
    expect(i18n.tr('Missing'), 'Missing');
    expect(i18n.trf('Opens {0} in {1:.1f}s', ['Mail', 1.25]), 'Öffnet Mail in 1.3s');
    expect(formatTemplate('Keep {2}', ['only0']), 'Keep {2}');
  });
}
