import 'package:material_ui/material_ui.dart';
import 'package:maprisma_core_kit/skin.dart';

/// Colours of a non-native App Skin (ported from maprisma-hue-lights v0.5.0).
@immutable
class AppSkinStyle {
  const AppSkinStyle({
    required this.accent,
    required this.borderTint,
    required this.bgTint,
    required this.windowBg,
    required this.foreground,
    required this.borderWidth,
  });

  final Color accent;
  final Color borderTint;
  final Color bgTint;
  final Color windowBg;
  final Color foreground;
  final double borderWidth;

  /// The skin as desktop-look colours (`#rrggbb`), laid over or in place of
  /// the desktop's own colours by the app's theme code.
  ///
  /// [extended] (default) gives the five keys `accent`, `background`,
  /// `foreground`, `muted` and `selection` that Mail, Price Watch, Chords,
  /// My Apps, Settings and Theme merge over the desktop colours; `false` gives
  /// only the first three, as Playground and Launcher (which replace the
  /// desktop colours with them), Narrator, Video Translator and Maprisma use.
  /// [selectionMix] is how much accent goes into `selection` over the window
  /// background (0.24; Settings and Theme use 0.28).
  Map<String, String> desktopColors({bool extended = true, double selectionMix = 0.24}) => {
    'accent': _hex(accent),
    'background': _hex(windowBg),
    'foreground': _hex(foreground),
    if (extended) ...{
      'muted': _hex(Color.lerp(windowBg, foreground, 0.55)!),
      'selection': _hex(Color.lerp(windowBg, accent, selectionMix)!),
    },
  };

  @override
  bool operator ==(Object other) =>
      other is AppSkinStyle &&
      other.accent == accent &&
      other.borderTint == borderTint &&
      other.bgTint == bgTint &&
      other.windowBg == windowBg &&
      other.foreground == foreground &&
      other.borderWidth == borderWidth;

  @override
  int get hashCode => Object.hash(accent, borderTint, bgTint, windowBg, foreground, borderWidth);
}

String _hex(Color c) => '#${(c.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';

const Map<String, AppSkinStyle> _skinStyles = {
  'synthwave': AppSkinStyle(
    accent: Color(0xffff2e93),
    borderTint: Color(0xff00e5ff),
    bgTint: Color(0xff3a1259),
    windowBg: Color(0xff130924),
    foreground: Color(0xfff4eaff),
    borderWidth: 1.5,
  ),
  'cozy': AppSkinStyle(
    accent: Color(0xfff09a36),
    borderTint: Color(0xffe0822a),
    bgTint: Color(0xff593012),
    windowBg: Color(0xff21150e),
    foreground: Color(0xfff5e8d6),
    borderWidth: 1.25,
  ),
  'terminal': AppSkinStyle(
    accent: Color(0xff2ce868),
    borderTint: Color(0xff22c55e),
    bgTint: Color(0xff0d381a),
    windowBg: Color(0xff09130b),
    foreground: Color(0xffd2fce0),
    borderWidth: 1.25,
  ),
  'disco': AppSkinStyle(
    accent: Color(0xffd946ef),
    borderTint: Color(0xfffacc15),
    bgTint: Color(0xff4c1666),
    windowBg: Color(0xff1c0c2b),
    foreground: Color(0xfff8ecff),
    borderWidth: 1.5,
  ),
  'zen': AppSkinStyle(
    accent: Color(0xff52b798),
    borderTint: Color(0xff64c2a4),
    bgTint: Color(0xff1e3832),
    windowBg: Color(0xff141d1c),
    foreground: Color(0xffe2f0ec),
    borderWidth: 1.0,
  ),
};

/// Colours of a non-native skin; `null` for `'native'` (and anything
/// [normalizeSkin] turns into it) so the desktop theme stays untouched.
AppSkinStyle? skinStyle(String? skin) => _skinStyles[normalizeSkin(skin)];

/// The active skin, attached to [ThemeData.extensions] by `applySkin`.
///
/// Read it with [AppSkin.of] or [activeSkinStyle]. The old app names
/// [AppSkinData], [AppSkinTheme] and [AppSkinExtension] are aliases, so
/// `Theme.of(context).extension<AppSkinData>()` keeps working.
@immutable
class AppSkin extends ThemeExtension<AppSkin> {
  const AppSkin({required this.skin, this.style});

  /// The normalized skin id.
  final String skin;

  /// Its colours (`null` only for `'native'`, which `applySkin` never attaches).
  final AppSkinStyle? style;

  /// The active skin of [context]'s theme, or `null` when none is applied.
  static AppSkin? of(BuildContext context) => Theme.of(context).extension<AppSkin>();

  @override
  AppSkin copyWith({String? skin, AppSkinStyle? style}) => AppSkin(skin: skin ?? this.skin, style: style ?? this.style);

  @override
  AppSkin lerp(AppSkin? other, double t) => other ?? this;

  @override
  bool operator ==(Object other) => other is AppSkin && other.skin == skin && other.style == style;

  @override
  int get hashCode => Object.hash(skin, style);
}

/// Mail, Price Watch, Chords and My Apps called the skin extension this.
@Deprecated('Use AppSkin (maprisma_ui 0.7.0)')
typedef AppSkinData = AppSkin;

/// Playground and Launcher called the skin extension this.
@Deprecated('Use AppSkin (maprisma_ui 0.7.0)')
typedef AppSkinTheme = AppSkin;

/// Settings and Theme called the skin extension this.
@Deprecated('Use AppSkin (maprisma_ui 0.7.0)')
typedef AppSkinExtension = AppSkin;

/// Colours of the skin applied to [context]'s theme, or `null` (native).
AppSkinStyle? activeSkinStyle(BuildContext context) => AppSkin.of(context)?.style;

/// 10 px colour dot for a skin menu entry; `null` for `'native'`.
Widget? skinSwatchDot(String skin) {
  final style = skinStyle(skin);
  if (style == null) return null;
  return Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(
      color: style.accent,
      shape: BoxShape.circle,
      border: Border.all(color: style.borderTint.withValues(alpha: 0.7), width: 1),
    ),
  );
}
