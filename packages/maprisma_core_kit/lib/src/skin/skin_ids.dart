/// App Skin ids shared by every Maprisma Flutter app (Settings › Skin).
///
/// Pure Dart: the colours and the `ThemeData` side live in
/// `package:maprisma_ui/skin.dart`.
library;

/// Settings key of the App Skin choice.
const String skinKey = 'skin';

/// The skin ids in menu order; `'native'` keeps the desktop's own look.
const List<String> appSkins = ['native', 'synthwave', 'cozy', 'terminal', 'disco', 'zen'];

/// A raw skin setting as a valid id: trimmed and lower-cased; missing or
/// unknown values become `'native'`.
String normalizeSkin(String? raw) {
  if (raw == null) return 'native';
  final normalized = raw.trim().toLowerCase();
  return appSkins.contains(normalized) ? normalized : 'native';
}

/// The skin's English name passed through the app's [tr] (the kit ships no
/// texts for skins: `Native`, `Synthwave`, `Cozy`, `Terminal`, `Disco`, `Zen`
/// are looked up in the app's own catalog).
String skinLabel(String? skin, String Function(String) tr) => tr(switch (normalizeSkin(skin)) {
  'synthwave' => 'Synthwave',
  'cozy' => 'Cozy',
  'terminal' => 'Terminal',
  'disco' => 'Disco',
  'zen' => 'Zen',
  _ => 'Native',
});
