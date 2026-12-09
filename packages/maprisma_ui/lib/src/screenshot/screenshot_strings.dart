import 'package:flutter/widgets.dart';
import 'package:maprisma_core_kit/i18n.dart' show formatTemplate;

/// Built-in 8-language texts of [F12Screenshots] and [ScreenshotNoteDialog] (English as key;
/// the wording Maprisma Chords and Price Watch show).
final class ScreenshotStrings {
  const ScreenshotStrings(this.language);

  final String language;

  /// [language] when given, else the [BuildContext]'s locale, else English.
  factory ScreenshotStrings.of(BuildContext context, {String? language}) =>
      ScreenshotStrings(_normalize(language ?? Localizations.maybeLocaleOf(context)?.languageCode));

  static String _normalize(String? raw) {
    if (raw == null || raw.isEmpty) return 'en';
    final base = raw.split(RegExp(r'[-_.@]')).first.toLowerCase();
    return screenshotCatalog.containsKey(base) ? base : 'en';
  }

  String tr(String key) => screenshotCatalog[_normalize(language)]?[key] ?? key;

  String trf(String key, List<Object?> args) => formatTemplate(tr(key), args);
}

/// Every English text the screenshot UI shows.
const screenshotTemplates = <String>[
  'Screenshot saved',
  'Saved as {0}',
  'What is wrong? (optional)',
  'Done',
  'The window drew nothing.',
  'The screenshot could not be saved: {0}',
  'The note could not be saved: {0}',
];

/// Translations of [screenshotTemplates] (English is the key itself).
const screenshotCatalog = <String, Map<String, String>>{
  'en': {},
  'de': {
    'Screenshot saved': 'Bildschirmfoto gespeichert',
    'Saved as {0}': 'Gespeichert als {0}',
    'What is wrong? (optional)': 'Was stimmt nicht? (optional)',
    'Done': 'Fertig',
    'The window drew nothing.': 'Das Fenster hat nichts gezeichnet.',
    'The screenshot could not be saved: {0}': 'Das Bildschirmfoto konnte nicht gespeichert werden: {0}',
    'The note could not be saved: {0}': 'Die Notiz konnte nicht gespeichert werden: {0}',
  },
  'fr': {
    'Screenshot saved': 'Capture d’écran enregistrée',
    'Saved as {0}': 'Enregistré sous {0}',
    'What is wrong? (optional)': 'Qu’est-ce qui ne va pas ? (facultatif)',
    'Done': 'Terminé',
    'The window drew nothing.': 'La fenêtre n’a rien dessiné.',
    'The screenshot could not be saved: {0}': 'Impossible d’enregistrer la capture d’écran : {0}',
    'The note could not be saved: {0}': 'Impossible d’enregistrer la note : {0}',
  },
  'es': {
    'Screenshot saved': 'Captura de pantalla guardada',
    'Saved as {0}': 'Guardado como {0}',
    'What is wrong? (optional)': '¿Qué falla? (opcional)',
    'Done': 'Listo',
    'The window drew nothing.': 'La ventana no dibujó nada.',
    'The screenshot could not be saved: {0}': 'No se pudo guardar la captura de pantalla: {0}',
    'The note could not be saved: {0}': 'No se pudo guardar la nota: {0}',
  },
  'it': {
    'Screenshot saved': 'Screenshot salvato',
    'Saved as {0}': 'Salvato come {0}',
    'What is wrong? (optional)': 'Cosa non va? (facoltativo)',
    'Done': 'Fatto',
    'The window drew nothing.': 'La finestra non ha disegnato nulla.',
    'The screenshot could not be saved: {0}': 'Impossibile salvare lo screenshot: {0}',
    'The note could not be saved: {0}': 'Impossibile salvare la nota: {0}',
  },
  'pt': {
    'Screenshot saved': 'Captura de ecrã guardada',
    'Saved as {0}': 'Guardado como {0}',
    'What is wrong? (optional)': 'O que está mal? (opcional)',
    'Done': 'Concluído',
    'The window drew nothing.': 'A janela não desenhou nada.',
    'The screenshot could not be saved: {0}': 'Não foi possível guardar a captura de ecrã: {0}',
    'The note could not be saved: {0}': 'Não foi possível guardar a nota: {0}',
  },
  'nl': {
    'Screenshot saved': 'Schermafbeelding opgeslagen',
    'Saved as {0}': 'Opgeslagen als {0}',
    'What is wrong? (optional)': 'Wat is er mis? (optioneel)',
    'Done': 'Klaar',
    'The window drew nothing.': 'Het venster heeft niets getekend.',
    'The screenshot could not be saved: {0}': 'De schermafbeelding kon niet worden opgeslagen: {0}',
    'The note could not be saved: {0}': 'De notitie kon niet worden opgeslagen: {0}',
  },
  'pl': {
    'Screenshot saved': 'Zrzut ekranu zapisany',
    'Saved as {0}': 'Zapisano jako {0}',
    'What is wrong? (optional)': 'Co jest nie tak? (opcjonalnie)',
    'Done': 'Gotowe',
    'The window drew nothing.': 'Okno niczego nie narysowało.',
    'The screenshot could not be saved: {0}': 'Nie udało się zapisać zrzutu ekranu: {0}',
    'The note could not be saved: {0}': 'Nie udało się zapisać notatki: {0}',
  },
};
