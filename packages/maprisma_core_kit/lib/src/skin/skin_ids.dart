/// App Skin ids shared by every Maprisma Flutter app (Settings › Skin).
///
/// Pure Dart: the colours and the `ThemeData` side live in
/// `package:maprisma_ui/skin.dart`.
library;

import '../desktop/window_style_data.dart';

/// Settings key of the App Skin choice.
const String skinKey = 'skin';

/// Per-app skin value meaning "follow Maprisma's global skin".
const String followSkin = 'follow';

/// The skin ids in menu order; `'native'` keeps the desktop's own look.
const List<String> appSkins = ['native', 'synthwave', 'cozy', 'terminal', 'disco', 'zen'];

/// Per-app skin ids in menu order, starting with [followSkin].
const List<String> perAppSkins = [followSkin, ...appSkins];

/// A raw skin setting as a valid id: trimmed and lower-cased; missing or
/// unknown values become `'native'`.
String normalizeSkin(String? raw) {
  if (raw == null) return 'native';
  final normalized = raw.trim().toLowerCase();
  return appSkins.contains(normalized) ? normalized : 'native';
}

/// A raw per-app skin setting: `null`, empty, or `'follow'` become `'follow'`;
/// known [appSkins] stay as-is; anything else becomes `'native'`.
String normalizeAppSkin(String? raw) {
  if (raw == null) return followSkin;
  final normalized = raw.trim().toLowerCase();
  if (normalized.isEmpty || normalized == followSkin) return followSkin;
  return appSkins.contains(normalized) ? normalized : 'native';
}

/// Maprisma's global skin from `windows.json` (`'native'` when unset, `'follow'`,
/// or unknown).
String chosenGlobalSkin([Map<String, String>? env]) {
  final raw = readWindowsFile(env)[skinKey];
  return normalizeSkin(raw is String ? raw : null);
}

/// Resolves a per-app skin setting against Maprisma's global skin.
String resolveAppSkin(String? appSkinSetting, {String? globalSkin, Map<String, String>? env}) {
  final app = normalizeAppSkin(appSkinSetting);
  if (app != followSkin) return app;
  return globalSkin != null ? normalizeSkin(globalSkin) : chosenGlobalSkin(env);
}

/// Persists Maprisma's global skin in `windows.json`.
Future<void> writeGlobalSkin(String skin, [Map<String, String>? env]) =>
    writeWindowsSetting(skinKey, normalizeSkin(skin), env);

/// The skin's English name passed through the app's [tr] (the kit ships no
/// texts for skins: `Follow Maprisma`, `Native`, `Synthwave`, `Cozy`,
/// `Terminal`, `Disco`, `Zen` are looked up in the app's own catalog).
String skinLabel(String? skin, String Function(String) tr) {
  if (skin != null && skin.trim().toLowerCase() == followSkin) {
    return tr('Follow Maprisma');
  }
  return tr(switch (normalizeSkin(skin)) {
    'synthwave' => 'Synthwave',
    'cozy' => 'Cozy',
    'terminal' => 'Terminal',
    'disco' => 'Disco',
    'zen' => 'Zen',
    _ => 'Native',
  });
}
