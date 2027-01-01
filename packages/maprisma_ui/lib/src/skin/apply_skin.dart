import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:maprisma_core_kit/skin.dart';

import '../style/style_extension.dart';
import 'skin_style.dart';

/// Which of the apps' skin looks `applySkin` builds.
///
/// Until 0.7.0 every app had its own `skin.dart`; they share the colours but
/// lay them onto the theme in six different ways (surface steps, chips,
/// menus, snack bars, which sub-themes are touched at all). Each value is one
/// of those ways, taken over unchanged, so an app moves to the kit without a
/// visible change. Merging them is a design decision for later (each merge
/// changes how some apps look).
enum SkinRecipe {
  /// Mail and Price Watch (also Chords and My Apps with [SkinTweaks]):
  /// surfaces mixed with `Color.lerp`, text and icons in the skin's
  /// foreground, the app font on chips, snack bars and tooltips.
  classic,

  /// Settings (also Theme with [SkinTweaks]): surfaces blended with
  /// `Color.alphaBlend`, the base theme's error colour, chips with a
  /// selected colour, 1 px dividers.
  panel,

  /// Playground (also Launcher with [SkinTweaks]): stronger surface steps,
  /// no forced dark brightness (a light base gets a fresh Material 3 text
  /// theme), slider colours.
  compact,

  /// Narrator's settings window: changes only the colour scheme on top of the
  /// base scheme, cards, menus, chips (pill shaped) and the snack bar.
  narrator,

  /// Video Translator: like [narrator] with lerped surfaces, merged menu
  /// styles, no snack bar and no chip shape.
  videoTranslator,

  /// Maprisma (and agy): builds a fresh `ThemeData` with button, checkbox,
  /// progress and slider shapes from the corner sizes.
  rebuild,
}

/// What `applySkin` does with the text field theme.
enum SkinInputs {
  /// Fill colour (`surfaceContainer`) and an accent focus border.
  fillAndFocus,

  /// Only the accent focus border.
  focusOnly,

  /// Leaves the input decoration theme as it is.
  untouched,
}

/// The skin colours an app needs for its own palette extension (`Look`),
/// handed to [SkinTweaks.onLook].
@immutable
class LookColors {
  const LookColors({
    required this.background,
    required this.foreground,
    required this.accent,
    required this.muted,
    required this.dim,
    required this.selection,
    required this.selectionForeground,
    required this.error,
  });

  /// The skin's window background.
  final Color background;

  /// The skin's text colour.
  final Color foreground;

  /// The skin's accent.
  final Color accent;

  /// Hints: 55 % from [background] to [foreground].
  final Color muted;

  /// Dimmer labels: [foreground] with its HSV value divided by 1.45
  /// (`Qt.darker(fg, 1.45)`).
  final Color dim;

  /// Selected rows: accent blended over the background (24 %; 28 % in
  /// [SkinRecipe.panel]).
  final Color selection;

  /// Text on [selection]: the foreground ([SkinRecipe.panel]: white or the
  /// window background when the foreground lacks contrast on it).
  final Color selectionForeground;

  /// The skinned colour scheme's error colour.
  final Color error;
}

/// Per-app differences inside a [SkinRecipe]. All defaults reproduce the
/// recipe's reference app (Mail, Settings, Playground, Narrator, Video
/// Translator, Maprisma); "Honoured by" names the recipes that read a field,
/// the others ignore it.
@immutable
class SkinTweaks {
  const SkinTweaks({
    this.recipe = SkinRecipe.classic,
    this.inputs,
    this.readableAccent = false,
    this.snackBarFontSize,
    this.tooltipWait,
    this.hoverFocus = false,
    this.snackBarOnSelection = false,
    this.errorContrast = false,
    this.styleBorder = false,
    this.onLook,
    this.extraExtensions = const [],
    this.sliderThumbShape,
  });

  /// The look to build.
  final SkinRecipe recipe;

  /// Text fields; `null` takes the recipe's own choice ([SkinInputs.fillAndFocus]
  /// for classic and panel, [SkinInputs.focusOnly] for compact). Honoured by
  /// classic, panel, compact (compact fills only the text field theme, not the
  /// drop-down menu's).
  final SkinInputs? inputs;

  /// Chords: the primary colour is the accent moved toward the foreground
  /// until it has 3:1 contrast on the window background; `onPrimary`,
  /// `onSecondary`, `onTertiary` and `onError` are black or white by WCAG
  /// contrast. Honoured by classic.
  final bool readableAccent;

  /// My Apps (14): font size of snack bar text. Honoured by classic.
  final double? snackBarFontSize;

  /// My Apps (500 ms): tooltip wait. Honoured by classic.
  final Duration? tooltipWait;

  /// Theme: `hoverColor` (foreground at 6 %) and `focusColor` (selection at
  /// 50 %). Honoured by panel.
  final bool hoverFocus;

  /// Theme: snack bars on the selection colour with [LookColors.selectionForeground]
  /// text and action colour (keeping the base snack bar text style). Honoured
  /// by panel.
  final bool snackBarOnSelection;

  /// Settings: `onError` black or white for the base theme's error colour
  /// (luminance above 0.179). Honoured by panel.
  final bool errorContrast;

  /// Settings: puts a [MaprismaStyleExtension] with the skin's border colour
  /// and width (and the base extension's mono font) into the theme, so the
  /// kit's settings widgets draw skinned borders. Honoured by every recipe.
  final bool styleBorder;

  /// My Apps, Theme: builds the app's own palette extension from the skin
  /// colours; the result goes into the theme (replacing the base theme's
  /// extension of the same type). Honoured by every recipe.
  final ThemeExtension<dynamic> Function(LookColors colors)? onLook;

  /// Maprisma: more extensions for the skinned theme (its `Corners` for the
  /// radius in effect, its `AppFonts`), replacing base extensions of the same
  /// type. Honoured by every recipe.
  final Iterable<ThemeExtension<dynamic>> extraExtensions;

  /// Maprisma: the slider thumb (its `KnobShape`). Honoured by rebuild.
  final SliderComponentShape? sliderThumbShape;
}

/// Applies the App Skin [skin] to [base]; returns [base] unchanged for
/// `'native'` (or any id [normalizeSkin] turns into it).
///
/// [radius] is the corner radius in effect (default: the base theme's
/// [MaprismaStyleExtension] radius, else 12); [controlRadius] the radius of
/// buttons, fields, chips and tooltips (default `min(radius, 8)`). Window
/// colours stay opaque, so `withWindowAlpha(theme, alpha)` composes on top.
/// The result always carries an [AppSkin] extension.
ThemeData applySkin(
  ThemeData base,
  String? skin, {
  double? radius,
  double? controlRadius,
  SkinTweaks tweaks = const SkinTweaks(),
}) {
  final normalized = normalizeSkin(skin);
  final st = skinStyle(normalized);
  if (st == null) return base;
  final r = radius ?? base.extension<MaprismaStyleExtension>()?.radius ?? 12.0;
  final control = controlRadius ?? math.min(r, 8.0);
  final s = _Skin(base, normalized, st, r, control, tweaks);
  return switch (tweaks.recipe) {
    SkinRecipe.classic => s.classic(),
    SkinRecipe.panel => s.panel(),
    SkinRecipe.compact => s.compact(),
    SkinRecipe.narrator => s.narrator(),
    SkinRecipe.videoTranslator => s.videoTranslator(),
    SkinRecipe.rebuild => s.rebuild(),
  };
}

Color _blend(Color color, double alpha, Color over) => Color.alphaBlend(color.withValues(alpha: alpha), over);

Color _onLuminance(Color c) => c.computeLuminance() > 0.4 ? Colors.black : Colors.white;

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + .05) / (math.min(la, lb) + .05);
}

Color _onColor(Color bg) =>
    _contrastRatio(bg, Colors.black) >= _contrastRatio(bg, Colors.white) ? Colors.black : Colors.white;

Color _readableAccent(Color accent, List<Color> backgrounds, Color foreground, {double minimum = 4.5}) {
  bool ok(Color c) => backgrounds.every((b) => _contrastRatio(c, b) >= minimum);
  if (ok(accent)) return accent;
  for (var t = .05; t < 1; t += .05) {
    final c = Color.lerp(accent, foreground, t)!;
    if (ok(c)) return c;
  }
  return foreground;
}

double _lum(Color c) => .2126 * c.r + .7152 * c.g + .0722 * c.b;

Color _darker(Color c) {
  final hsv = HSVColor.fromColor(c);
  return hsv.withValue(hsv.value / 1.45).toColor();
}

class _Skin {
  _Skin(this.base, this.id, this.st, this.r, this.control, this.tweaks);

  final ThemeData base;
  final String id;
  final AppSkinStyle st;
  final double r;
  final double control;
  final SkinTweaks tweaks;

  /// Base extensions, then the look, the app's extras, the skin and the
  /// style border (a later extension of a type replaces an earlier one).
  List<ThemeExtension<dynamic>> extensions(LookColors look) => [
    ...base.extensions.values,
    if (tweaks.onLook case final onLook?) onLook(look),
    ...tweaks.extraExtensions,
    AppSkin(skin: id, style: st),
    if (tweaks.styleBorder)
      MaprismaStyleExtension(
        radius: r,
        borderColor: st.borderTint.withValues(alpha: 0.48),
        borderWidth: st.borderWidth,
        monoFontFamily: base.extension<MaprismaStyleExtension>()?.monoFontFamily,
      ),
  ];

  LookColors look(Color selection, Color selectionForeground, Color error) => LookColors(
    background: st.windowBg,
    foreground: st.foreground,
    accent: st.accent,
    muted: Color.lerp(st.windowBg, st.foreground, 0.55)!,
    dim: _darker(st.foreground),
    selection: selection,
    selectionForeground: selectionForeground,
    error: error,
  );

  /// Selection colour and its text in [SkinRecipe.classic], compact,
  /// narrator, video translator and rebuild.
  LookColors plainLook(Color error) => look(_blend(st.accent, 0.24, st.windowBg), st.foreground, error);

  ThemeData classic() {
    final readable = tweaks.readableAccent;
    final inputs = tweaks.inputs ?? SkinInputs.fillAndFocus;
    final seedScheme = ColorScheme.fromSeed(seedColor: st.accent, brightness: Brightness.dark);
    final primary = readable ? _readableAccent(st.accent, [st.windowBg], st.foreground, minimum: 3.0) : st.accent;
    final scheme = seedScheme.copyWith(
      primary: primary,
      onPrimary: readable ? _onColor(primary) : _onLuminance(st.accent),
      onSecondary: readable ? _onColor(seedScheme.secondary) : null,
      onTertiary: readable ? _onColor(seedScheme.tertiary) : null,
      onError: readable ? _onColor(seedScheme.error) : null,
      surface: st.windowBg,
      onSurface: st.foreground,
      onSurfaceVariant: Color.lerp(st.windowBg, st.foreground, 0.65)!,
      surfaceContainerLowest: Color.lerp(st.windowBg, st.bgTint, 0.14)!,
      surfaceContainerLow: Color.lerp(st.windowBg, st.bgTint, 0.28)!,
      surfaceContainer: Color.lerp(st.windowBg, st.bgTint, 0.40)!,
      surfaceContainerHigh: Color.lerp(Color.lerp(st.windowBg, st.bgTint, 0.50)!, st.foreground, 0.05)!,
      surfaceContainerHighest: Color.lerp(Color.lerp(st.windowBg, st.bgTint, 0.58)!, st.foreground, 0.09)!,
      outline: st.borderTint.withValues(alpha: 0.56),
      outlineVariant: st.borderTint.withValues(alpha: 0.42),
      secondaryContainer: _blend(st.accent, 0.24, st.windowBg),
      onSecondaryContainer: st.foreground,
    );

    final selection = _blend(st.accent, 0.24, st.windowBg);
    final border = st.borderTint.withValues(alpha: 0.48);
    final cardShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(r),
      side: BorderSide(color: border, width: st.borderWidth),
    );
    final popupShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(r), side: BorderSide(color: border));
    final chipShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(control),
      side: BorderSide(color: border),
    );
    final menuStyle = MenuStyle(
      backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
      shape: WidgetStatePropertyAll(popupShape),
    );
    final font = base.textTheme.bodyMedium?.fontFamily;
    final fill = inputs == SkinInputs.fillAndFocus;

    return base.copyWith(
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: st.windowBg,
      canvasColor: st.windowBg,
      textTheme: base.textTheme.apply(bodyColor: st.foreground, displayColor: st.foreground),
      primaryTextTheme: base.primaryTextTheme.apply(bodyColor: scheme.onPrimary, displayColor: scheme.onPrimary),
      iconTheme: base.iconTheme.copyWith(color: st.foreground),
      extensions: extensions(look(selection, st.foreground, scheme.error)),
      cardTheme: base.cardTheme.copyWith(
        color: _blend(st.bgTint, 0.28, st.windowBg),
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: cardShape,
      ),
      dividerTheme: base.dividerTheme.copyWith(color: st.borderTint.withValues(alpha: 0.28)),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: selection,
        side: BorderSide(color: border),
        shape: chipShape,
        labelStyle: TextStyle(color: st.foreground, fontFamily: font),
      ),
      dialogTheme: base.dialogTheme.copyWith(backgroundColor: scheme.surfaceContainerHigh, shape: popupShape),
      popupMenuTheme: base.popupMenuTheme.copyWith(color: scheme.surfaceContainerHigh, shape: popupShape),
      menuTheme: MenuThemeData(style: menuStyle),
      dropdownMenuTheme: base.dropdownMenuTheme.copyWith(
        menuStyle: menuStyle,
        inputDecorationTheme: fill
            ? base.dropdownMenuTheme.inputDecorationTheme?.copyWith(fillColor: scheme.surfaceContainer)
            : null,
      ),
      inputDecorationTheme: inputs == SkinInputs.untouched
          ? null
          : base.inputDecorationTheme.copyWith(
              fillColor: fill ? scheme.surfaceContainer : null,
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(control),
                borderSide: BorderSide(color: st.accent, width: 1.5),
              ),
            ),
      snackBarTheme: base.snackBarTheme.copyWith(
        backgroundColor: scheme.surfaceContainerHigh,
        contentTextStyle: TextStyle(color: st.foreground, fontSize: tweaks.snackBarFontSize, fontFamily: font),
        shape: popupShape,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(control),
          border: Border.all(color: border),
        ),
        textStyle: TextStyle(color: st.foreground, fontSize: 13, fontFamily: font),
        waitDuration: tweaks.tooltipWait,
      ),
    );
  }

  ThemeData panel() {
    final inputs = tweaks.inputs ?? SkinInputs.fillAndFocus;
    final surfaceHigh = _blend(st.bgTint, 0.36, st.windowBg);
    final outlineVariant = st.borderTint.withValues(alpha: 0.42);
    final selection = _blend(st.accent, 0.28, st.windowBg);
    final error = base.colorScheme.error;

    final scheme = ColorScheme.fromSeed(seedColor: st.accent, brightness: Brightness.dark).copyWith(
      primary: st.accent,
      onPrimary: _onLuminance(st.accent),
      surface: st.windowBg,
      onSurface: st.foreground,
      onSurfaceVariant: Color.lerp(st.windowBg, st.foreground, 0.65)!,
      surfaceContainerLowest: Color.lerp(st.windowBg, st.bgTint, 0.14)!,
      surfaceContainerLow: _blend(st.bgTint, 0.22, st.windowBg),
      surfaceContainer: _blend(st.bgTint, 0.28, st.windowBg),
      surfaceContainerHigh: surfaceHigh,
      surfaceContainerHighest: Color.lerp(surfaceHigh, st.foreground, 0.08)!,
      outline: st.borderTint.withValues(alpha: 0.56),
      outlineVariant: outlineVariant,
      secondaryContainer: selection,
      onSecondaryContainer: st.foreground,
      error: error,
      onError: tweaks.errorContrast ? (error.computeLuminance() > 0.179 ? Colors.black : Colors.white) : null,
    );
    final selectionFg = (_lum(selection) - _lum(st.foreground)).abs() < .25
        ? (_lum(selection) <= .45 ? Colors.white : st.windowBg)
        : st.foreground;

    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(r),
      side: BorderSide(color: st.borderTint.withValues(alpha: 0.48)),
    );
    final menuStyle = MenuStyle(
      backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
      shape: WidgetStatePropertyAll(shape),
    );
    final fill = inputs == SkinInputs.fillAndFocus;
    final snackOnSelection = tweaks.snackBarOnSelection;

    return base.copyWith(
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      canvasColor: scheme.surface,
      hoverColor: tweaks.hoverFocus ? st.foreground.withValues(alpha: 0.06) : null,
      focusColor: tweaks.hoverFocus ? selection.withValues(alpha: 0.5) : null,
      extensions: extensions(look(selection, selectionFg, scheme.error)),
      cardTheme: base.cardTheme.copyWith(
        color: _blend(st.bgTint, 0.28, st.windowBg),
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(r),
          side: BorderSide(color: st.borderTint.withValues(alpha: 0.48), width: st.borderWidth),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: _blend(st.accent, 0.18, st.windowBg),
        selectedColor: _blend(st.accent, 0.30, st.windowBg),
        side: BorderSide(color: st.borderTint.withValues(alpha: 0.48)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(control)),
        labelStyle: TextStyle(color: st.foreground),
      ),
      dividerTheme: base.dividerTheme.copyWith(color: outlineVariant, thickness: 1),
      dialogTheme: base.dialogTheme.copyWith(backgroundColor: scheme.surfaceContainerHigh, shape: shape),
      popupMenuTheme: base.popupMenuTheme.copyWith(color: scheme.surfaceContainerHigh, shape: shape),
      menuTheme: MenuThemeData(style: menuStyle),
      dropdownMenuTheme: base.dropdownMenuTheme.copyWith(
        menuStyle: menuStyle,
        inputDecorationTheme: fill
            ? base.dropdownMenuTheme.inputDecorationTheme?.copyWith(fillColor: scheme.surfaceContainer)
            : null,
      ),
      inputDecorationTheme: inputs == SkinInputs.untouched
          ? null
          : base.inputDecorationTheme.copyWith(
              fillColor: fill ? scheme.surfaceContainer : null,
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(control),
                borderSide: BorderSide(color: scheme.primary, width: 1.5),
              ),
            ),
      snackBarTheme: base.snackBarTheme.copyWith(
        backgroundColor: snackOnSelection ? selection : scheme.surfaceContainerHigh,
        contentTextStyle: snackOnSelection
            ? (base.snackBarTheme.contentTextStyle ?? const TextStyle()).copyWith(color: selectionFg)
            : TextStyle(color: scheme.onSurface),
        actionTextColor: snackOnSelection ? selectionFg : null,
        shape: shape,
      ),
      tooltipTheme: base.tooltipTheme.copyWith(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(control),
          border: Border.all(color: scheme.outlineVariant),
        ),
        textStyle: (base.tooltipTheme.textStyle ?? const TextStyle(fontSize: 13)).copyWith(color: scheme.onSurface),
      ),
    );
  }

  ThemeData compact() {
    final inputs = tweaks.inputs ?? SkinInputs.focusOnly;
    final controlBorder = BorderRadius.circular(control);
    final controlShape = RoundedRectangleBorder(borderRadius: controlBorder);
    final cardBg = _blend(st.bgTint, 0.28, st.windowBg);
    final borderColor = st.borderTint.withValues(alpha: 0.48);
    final outlineVariant = st.borderTint.withValues(alpha: 0.42);
    final scheme = ColorScheme.fromSeed(seedColor: st.accent, brightness: Brightness.dark).copyWith(
      primary: st.accent,
      onPrimary: _onLuminance(st.accent),
      surface: st.windowBg,
      onSurface: st.foreground,
      onSurfaceVariant: Color.lerp(st.windowBg, st.foreground, 0.62)!,
      surfaceContainerLowest: Color.lerp(st.windowBg, st.bgTint, 0.14)!,
      surfaceContainerLow: cardBg,
      surfaceContainer: _blend(st.bgTint, 0.36, st.windowBg),
      surfaceContainerHigh: _blend(st.bgTint, 0.46, st.windowBg),
      surfaceContainerHighest: _blend(st.bgTint, 0.56, st.windowBg),
      outlineVariant: outlineVariant,
      secondaryContainer: _blend(st.accent, 0.24, st.windowBg),
      onSecondaryContainer: st.foreground,
    );
    final text = base.brightness == Brightness.dark
        ? base.textTheme.apply(bodyColor: st.foreground, displayColor: st.foreground)
        : ThemeData(colorScheme: scheme, useMaterial3: true, fontFamily: base.textTheme.bodyMedium?.fontFamily).textTheme;

    return base.copyWith(
      colorScheme: scheme,
      textTheme: text,
      scaffoldBackgroundColor: st.windowBg,
      canvasColor: st.windowBg,
      extensions: extensions(plainLook(scheme.error)),
      cardTheme: base.cardTheme.copyWith(
        color: cardBg,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(r),
          side: BorderSide(color: borderColor, width: st.borderWidth),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: _blend(st.bgTint, 0.22, st.windowBg),
        selectedColor: _blend(st.accent, 0.24, st.windowBg),
        side: BorderSide(color: borderColor, width: 1.0),
        labelStyle: TextStyle(color: st.foreground),
        secondaryLabelStyle: TextStyle(color: st.foreground),
        shape: controlShape,
      ),
      dividerTheme: base.dividerTheme.copyWith(color: st.borderTint.withValues(alpha: 0.28)),
      popupMenuTheme: base.popupMenuTheme.copyWith(
        color: scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(r),
          side: BorderSide(color: borderColor, width: 1.0),
        ),
      ),
      dialogTheme: base.dialogTheme.copyWith(
        backgroundColor: scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(r),
          side: BorderSide(color: borderColor, width: st.borderWidth),
        ),
      ),
      inputDecorationTheme: inputs == SkinInputs.untouched
          ? null
          : base.inputDecorationTheme.copyWith(
              fillColor: inputs == SkinInputs.fillAndFocus ? scheme.surfaceContainer : null,
              focusedBorder: OutlineInputBorder(
                borderRadius: controlBorder,
                borderSide: BorderSide(color: st.accent, width: 1.5),
              ),
            ),
      tooltipTheme: base.tooltipTheme.copyWith(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: controlBorder,
          border: Border.all(color: outlineVariant),
        ),
        textStyle: (base.tooltipTheme.textStyle ?? const TextStyle(fontSize: 13)).copyWith(color: st.foreground),
      ),
      snackBarTheme: base.snackBarTheme.copyWith(
        backgroundColor: scheme.surfaceContainerHigh,
        contentTextStyle: TextStyle(color: st.foreground),
      ),
      sliderTheme: base.sliderTheme.copyWith(
        activeTrackColor: st.accent,
        inactiveTrackColor: st.foreground.withValues(alpha: 0.15),
        thumbColor: st.accent,
      ),
    );
  }

  ThemeData narrator() {
    Color blend(Color color, double alpha) => _blend(color, alpha, st.windowBg);
    final scheme = base.colorScheme.copyWith(
      brightness: Brightness.dark,
      primary: st.accent,
      onPrimary: _onLuminance(st.accent),
      secondary: st.accent,
      surface: st.windowBg,
      onSurface: st.foreground,
      onSurfaceVariant: Color.lerp(st.windowBg, st.foreground, .65),
      surfaceContainerLowest: blend(st.bgTint, .12),
      surfaceContainerLow: blend(st.bgTint, .20),
      surfaceContainer: blend(st.bgTint, .28),
      surfaceContainerHigh: blend(st.bgTint, .38),
      surfaceContainerHighest: blend(st.bgTint, .48),
      outlineVariant: st.borderTint.withValues(alpha: .42),
      secondaryContainer: blend(st.accent, .22),
    );
    final menu = MenuStyle(
      backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(r))),
    );
    return base.copyWith(
      colorScheme: scheme,
      scaffoldBackgroundColor: st.windowBg,
      canvasColor: st.windowBg,
      extensions: extensions(plainLook(scheme.error)),
      cardTheme: base.cardTheme.copyWith(
        color: blend(st.bgTint, .28),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(r),
          side: BorderSide(color: st.borderTint.withValues(alpha: .48), width: st.borderWidth),
        ),
      ),
      dialogTheme: base.dialogTheme.copyWith(backgroundColor: scheme.surfaceContainerHigh),
      popupMenuTheme: base.popupMenuTheme.copyWith(color: scheme.surfaceContainerHigh),
      menuTheme: MenuThemeData(style: menu),
      dropdownMenuTheme: DropdownMenuThemeData(menuStyle: menu),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: blend(st.accent, .24),
        side: BorderSide(color: st.borderTint.withValues(alpha: .48)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(r > 0 ? 999 : 0)),
      ),
      dividerTheme: base.dividerTheme.copyWith(color: scheme.outlineVariant),
      snackBarTheme: base.snackBarTheme.copyWith(
        backgroundColor: scheme.surfaceContainerHighest,
        contentTextStyle: TextStyle(color: st.foreground),
        actionTextColor: st.accent,
      ),
    );
  }

  ThemeData videoTranslator() {
    final scheme = base.colorScheme.copyWith(
      brightness: Brightness.dark,
      primary: st.accent,
      onPrimary: _onLuminance(st.accent),
      surface: st.windowBg,
      onSurface: st.foreground,
      onSurfaceVariant: Color.lerp(st.windowBg, st.foreground, .7),
      surfaceContainerLowest: Color.lerp(st.windowBg, st.bgTint, .14),
      surfaceContainerLow: Color.lerp(st.windowBg, st.bgTint, .28)!,
      surfaceContainer: Color.lerp(st.windowBg, st.bgTint, .45)!,
      surfaceContainerHigh: Color.lerp(st.windowBg, st.bgTint, .65)!,
      surfaceContainerHighest: Color.lerp(st.windowBg, st.foreground, .16),
      outlineVariant: st.borderTint.withValues(alpha: .42),
      secondaryContainer: Color.lerp(st.windowBg, st.accent, .22),
    );
    final side = BorderSide(color: st.borderTint.withValues(alpha: .48), width: st.borderWidth);
    final menu = MenuStyle(backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh));
    return base.copyWith(
      colorScheme: scheme,
      scaffoldBackgroundColor: st.windowBg,
      canvasColor: st.windowBg,
      extensions: extensions(plainLook(scheme.error)),
      cardTheme: base.cardTheme.copyWith(
        color: _blend(st.bgTint, .28, st.windowBg),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(r), side: side),
      ),
      dialogTheme: base.dialogTheme.copyWith(backgroundColor: scheme.surfaceContainerHigh),
      popupMenuTheme: base.popupMenuTheme.copyWith(color: scheme.surfaceContainerHigh),
      menuTheme: MenuThemeData(style: (base.menuTheme.style ?? const MenuStyle()).merge(menu)),
      dropdownMenuTheme: DropdownMenuThemeData(
        menuStyle: (base.dropdownMenuTheme.menuStyle ?? const MenuStyle()).merge(menu),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: scheme.surfaceContainer,
        side: side.copyWith(width: 1),
        labelStyle: TextStyle(color: st.foreground),
      ),
      dividerTheme: base.dividerTheme.copyWith(color: scheme.outlineVariant),
    );
  }

  ThemeData rebuild() {
    final small = BorderRadius.circular(math.min(r, 4.0));
    final controlBorder = BorderRadius.circular(control);
    final controlShape = RoundedRectangleBorder(borderRadius: controlBorder);
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(r));
    final uiFont = base.textTheme.bodyMedium?.fontFamily;
    final cardFill = _blend(st.bgTint, 0.28, st.windowBg);
    final borderColor = st.borderTint.withValues(alpha: 0.48);

    final colors = ColorScheme.fromSeed(seedColor: st.accent, brightness: Brightness.dark).copyWith(
      primary: st.accent,
      onPrimary: _onLuminance(st.accent),
      secondary: st.borderTint,
      onSecondary: _onLuminance(st.borderTint),
      surface: st.windowBg,
      onSurface: st.foreground,
      onSurfaceVariant: Color.lerp(st.foreground, st.windowBg, 0.28)!,
      surfaceContainerLowest: Color.lerp(st.windowBg, st.bgTint, 0.16)!,
      surfaceContainerLow: cardFill,
      surfaceContainer: _blend(st.bgTint, 0.42, st.windowBg),
      surfaceContainerHigh: _blend(st.bgTint, 0.56, st.windowBg),
      surfaceContainerHighest: Color.lerp(_blend(st.bgTint, 0.62, st.windowBg), st.foreground, 0.08)!,
      outline: st.borderTint.withValues(alpha: 0.62),
      outlineVariant: st.borderTint.withValues(alpha: 0.42),
    );
    final menuStyle = MenuStyle(
      backgroundColor: WidgetStatePropertyAll(colors.surfaceContainer),
      shape: WidgetStatePropertyAll(shape),
    );

    return ThemeData(
      colorScheme: colors,
      useMaterial3: true,
      fontFamily: uiFont,
      scaffoldBackgroundColor: st.windowBg,
      canvasColor: st.windowBg,
      extensions: extensions(plainLook(colors.error)),
      cardTheme: CardThemeData(
        color: cardFill,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(r),
          side: BorderSide(color: borderColor, width: st.borderWidth),
        ),
      ),
      dividerTheme: DividerThemeData(color: st.borderTint.withValues(alpha: 0.36)),
      dialogTheme: DialogThemeData(backgroundColor: colors.surfaceContainerHigh, shape: shape),
      popupMenuTheme: PopupMenuThemeData(color: colors.surfaceContainer, shape: shape),
      menuTheme: MenuThemeData(style: menuStyle),
      dropdownMenuTheme: DropdownMenuThemeData(
        menuStyle: menuStyle,
        inputDecorationTheme: InputDecorationTheme(border: OutlineInputBorder(borderRadius: controlBorder)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(r))),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: colors.surfaceContainerHigh,
        contentTextStyle: TextStyle(color: colors.onSurface, fontFamily: uiFont),
        actionTextColor: colors.primary,
        closeIconColor: colors.onSurfaceVariant,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: controlBorder,
          border: Border.all(color: colors.outlineVariant),
        ),
        textStyle: TextStyle(color: colors.onSurface, fontSize: 13, fontFamily: uiFont),
      ),
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(shape: controlShape)),
      outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(shape: controlShape)),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(shape: controlShape)),
      elevatedButtonTheme: ElevatedButtonThemeData(style: ElevatedButton.styleFrom(shape: controlShape)),
      iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(shape: controlShape)),
      segmentedButtonTheme: SegmentedButtonThemeData(style: SegmentedButton.styleFrom(shape: controlShape)),
      chipTheme: ChipThemeData(
        backgroundColor: _blend(st.bgTint, 0.32, st.windowBg),
        selectedColor: _blend(st.accent, 0.24, st.windowBg),
        side: BorderSide(color: borderColor, width: 1.0),
        shape: controlShape,
        labelStyle: TextStyle(color: st.foreground, fontFamily: uiFont),
      ),
      checkboxTheme: CheckboxThemeData(shape: RoundedRectangleBorder(borderRadius: small)),
      progressIndicatorTheme: ProgressIndicatorThemeData(borderRadius: small),
      sliderTheme: SliderThemeData(
        trackShape: r <= 0 ? const RectangularSliderTrackShape() : const RoundedRectSliderTrackShape(),
        thumbShape: tweaks.sliderThumbShape,
      ),
    );
  }
}
