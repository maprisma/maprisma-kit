import 'dart:convert';
import 'dart:io';

/// The 8 standard Maprisma desktop interface languages.
const maprismaLanguages = <(String, String)>[
  ('en', 'English'),
  ('de', 'Deutsch'),
  ('fr', 'Français'),
  ('es', 'Español'),
  ('it', 'Italiano'),
  ('pt', 'Português'),
  ('nl', 'Nederlands'),
  ('pl', 'Polski'),
];

/// Map form of [maprismaLanguages] (`code -> native name`).
final maprismaLanguageNames = Map<String, String>.unmodifiable({
  for (final (code, name) in maprismaLanguages) code: name,
});

/// Normalizes a locale string (e.g. `de_DE.UTF-8`, `pt-BR`, `C`, `POSIX`) to a
/// language code from [supported], falling back to `'en'`.
String normalizeLanguageCode(String raw, {Set<String>? supported}) {
  final allowed = supported ?? maprismaLanguageNames.keys.toSet();
  final lower = raw.trim().toLowerCase();
  if (lower.isEmpty) return 'en';
  final code = lower.replaceAll('-', '_').split('_').first.split('.').first.split('@').first;
  if (code.isEmpty || code == 'c' || code == 'posix') return 'en';
  return allowed.contains(code) ? code : 'en';
}

/// Detects the system language from `LC_ALL`, `LC_MESSAGES`, and `LANG` in [environment],
/// returning `'en'` when none matches [supported].
String systemLanguage({Map<String, String>? environment, Set<String>? supported}) {
  final env = environment ?? Platform.environment;
  final allowed = supported ?? maprismaLanguageNames.keys.toSet();
  for (final name in const ['LC_ALL', 'LC_MESSAGES', 'LANG']) {
    final value = (env[name] ?? '').trim().toLowerCase();
    final code = value.replaceAll('-', '_').split('_').first.split('.').first.split('@').first;
    if (code.isEmpty || code == 'c' || code == 'posix') continue;
    return allowed.contains(code) ? code : 'en';
  }
  return 'en';
}

/// Substitutes `{0}`, `{1}`, ... and fixed-precision `{0:.2f}` placeholders in [template].
String formatTemplate(String template, List<Object?> values) =>
    template.replaceAllMapped(RegExp(r'\{(\d+)(?::\.(\d+)f)?\}'), (match) {
      final index = int.parse(match[1]!);
      if (index >= values.length) return match[0]!;
      final value = values[index];
      if (value is num && match[2] != null) return value.toStringAsFixed(int.parse(match[2]!));
      return '$value';
    });

/// Lightweight gettext-style i18n helper (English string as key) for Maprisma apps.
///
/// Accepts either pre-parsed translation maps ([MaprismaI18n]) or lazily-decoded
/// JSON catalog strings ([MaprismaI18n.fromJsonCatalogs]).
final class MaprismaI18n {
  MaprismaI18n({
    required Map<String, Map<String, String>> catalogs,
    List<(String, String)> languages = maprismaLanguages,
  }) : languages = List.unmodifiable(languages),
       languageCodes = Set.unmodifiable({for (final (code, _) in languages) code}),
       _catalogs = {for (final e in catalogs.entries) e.key: Map.unmodifiable(e.value)},
       _jsonCatalogs = null;

  MaprismaI18n.fromJsonCatalogs({
    required Map<String, String> jsonCatalogs,
    List<(String, String)> languages = maprismaLanguages,
  }) : languages = List.unmodifiable(languages),
       languageCodes = Set.unmodifiable({for (final (code, _) in languages) code}),
       _catalogs = <String, Map<String, String>>{},
       _jsonCatalogs = Map.unmodifiable(jsonCatalogs);

  final List<(String, String)> languages;
  final Set<String> languageCodes;
  final Map<String, Map<String, String>> _catalogs;
  final Map<String, String>? _jsonCatalogs;

  String _code = 'en';
  Map<String, String> _active = const {};

  /// Currently selected language code.
  String get currentLanguage => _code;

  /// Native display name of [code] (defaults to the first entry in [languages]).
  String languageName(String code) =>
      languages.firstWhere((l) => l.$1 == code, orElse: () => languages.first).$2;

  /// Resolves a user setting (`'auto'`, `null`, or a language code) against [environment].
  String resolveLanguage(String? setting, [Map<String, String>? environment]) {
    if (setting != null && setting != 'auto') {
      final normalized = setting.trim().toLowerCase();
      if (languageCodes.contains(normalized)) return normalized;
    }
    return systemLanguage(environment: environment, supported: languageCodes);
  }

  /// Switches the active language (`'auto'` / `null` resolves from [environment]; unknown codes become `'en'`).
  void setLanguage(String? code, [Map<String, String>? environment]) {
    final next = (code == null || code == 'auto')
        ? resolveLanguage(code, environment)
        : (languageCodes.contains(code.trim().toLowerCase()) ? code.trim().toLowerCase() : 'en');
    _code = next;
    _active = next == 'en' ? const {} : catalogFor(next);
  }

  /// Translates [english] in the active language (falling back to [english]).
  String tr(String english) => _active[english] ?? english;

  /// Translates [english] and substitutes `{0}`, `{1}`, `{0:.2f}` placeholders with [values].
  String trf(String english, List<Object?> values) => formatTemplate(tr(english), values);

  /// Returns the translation map for [code] (empty map if unavailable).
  Map<String, String> catalogFor(String code) {
    final existing = _catalogs[code];
    if (existing != null) return existing;
    final raw = _jsonCatalogs?[code];
    if (raw == null) return const {};
    final decoded = (jsonDecode(raw) as Map).cast<String, String>();
    return _catalogs[code] = Map.unmodifiable(decoded);
  }

  /// Whether [english] has an explicit translation in [code].
  bool hasTranslation(String code, String english) => catalogFor(code).containsKey(english);
}
