// Stand-ins for the app classes the copied skin.dart files import. Copied
// from the apps' theme.dart / app_theme.dart, plus value equality so the
// tests can compare theme extensions the kit's callbacks build with the ones
// the copies build.
import 'dart:math';

import 'package:material_ui/material_ui.dart';

class Corners extends ThemeExtension<Corners> {
  const Corners(this.radius);
  final double radius;
  double get control => min(radius, 8);
  double get small => min(radius, 4);
  double get pill => radius > 0 ? 999 : 0;
  @override
  Corners copyWith({double? radius}) => Corners(radius ?? this.radius);
  @override
  Corners lerp(Corners? other, double t) => other ?? this;
  @override
  bool operator ==(Object other) => other is Corners && other.radius == radius;
  @override
  int get hashCode => radius.hashCode;
}

class AppFonts extends ThemeExtension<AppFonts> {
  const AppFonts({this.mono});
  final String? mono;
  @override
  AppFonts copyWith({String? mono}) => AppFonts(mono: mono ?? this.mono);
  @override
  AppFonts lerp(AppFonts? other, double t) => other ?? this;
  @override
  bool operator ==(Object other) => other is AppFonts && other.mono == mono;
  @override
  int get hashCode => mono.hashCode;
}

class KnobShape extends SliderComponentShape {
  const KnobShape({this.square = false});
  final bool square;
  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => const Size.square(14);
  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {}
  @override
  bool operator ==(Object other) => other is KnobShape && other.square == square;
  @override
  int get hashCode => square.hashCode;
}

String colorHex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

/// WCAG contrast ratio of two opaque colours (1 … 21). (maprisma-chords)
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (max(la, lb) + .05) / (min(la, lb) + .05);
}

/// (maprisma-chords)
Color onColor(Color bg) =>
    contrastRatio(bg, Colors.black) >= contrastRatio(bg, Colors.white) ? Colors.black : Colors.white;

/// (maprisma-chords)
Color readableAccent(Color accent, List<Color> backgrounds, Color foreground, {double minimum = 4.5}) {
  bool ok(Color c) => backgrounds.every((b) => contrastRatio(c, b) >= minimum);
  if (ok(accent)) return accent;
  for (var t = .05; t < 1; t += .05) {
    final c = Color.lerp(accent, foreground, t)!;
    if (ok(c)) return c;
  }
  return foreground;
}

/// maprisma-my-apps / maprisma-playground `Look`.
class LookWithMarks extends ThemeExtension<LookWithMarks> {
  const LookWithMarks({
    required this.bg,
    required this.fg,
    required this.accent,
    required this.muted,
    required this.dim,
    required this.selection,
    required this.selectionFg,
    required this.red,
    required this.green,
    required this.yellow,
  });
  final Color bg, fg, accent, muted, dim, selection, selectionFg, red, green, yellow;
  @override
  LookWithMarks copyWith() => this;
  @override
  LookWithMarks lerp(LookWithMarks? other, double t) => other ?? this;
  List<Object> get _props => [bg, fg, accent, muted, dim, selection, selectionFg, red, green, yellow];
  @override
  bool operator ==(Object other) => other is LookWithMarks && _listEq(other._props, _props);
  @override
  int get hashCode => Object.hashAll(_props);
}

/// maprisma-theme `Look`.
class ThemeLook extends ThemeExtension<ThemeLook> {
  const ThemeLook({
    required this.bg,
    required this.fg,
    required this.accent,
    required this.muted,
    required this.dim,
    required this.selection,
    required this.selectionFg,
    required this.red,
  });
  final Color bg, fg, accent, muted, dim, selection, selectionFg, red;
  @override
  ThemeLook copyWith() => this;
  @override
  ThemeLook lerp(ThemeLook? other, double t) => other ?? this;
  List<Object> get _props => [bg, fg, accent, muted, dim, selection, selectionFg, red];
  @override
  bool operator ==(Object other) => other is ThemeLook && _listEq(other._props, _props);
  @override
  int get hashCode => Object.hashAll(_props);
}

bool _listEq(List<Object> a, List<Object> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
