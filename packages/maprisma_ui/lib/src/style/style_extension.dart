import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

/// Lightweight [ThemeExtension] allowing each Maprisma app to pass its active
/// corner radius, optional skin border, and monospace font family into
/// `maprisma_ui` widgets (`SettingsSection`, `SettingsChoice`, `FoldCard`, etc.)
/// without coupling `maprisma_ui` to app-specific `Look`/`Skin` classes.
///
/// When not registered in `ThemeData.extensions`, widgets fall back to sensible
/// Material defaults (`radius: 12.0`, `controlRadius: 8.0`, no forced border).
@immutable
class MaprismaStyleExtension extends ThemeExtension<MaprismaStyleExtension> {
  const MaprismaStyleExtension({
    this.radius = 12.0,
    this.borderColor,
    this.borderWidth = 1.0,
    this.monoFontFamily,
  });

  /// Primary corner radius (cards, dialogs, popups, menus).
  final double radius;

  /// Optional card/section border tint (e.g. from an active app skin).
  final Color? borderColor;

  /// Border width when [borderColor] is set.
  final double borderWidth;

  /// Optional monospace font family from `desktopLook()['fonts']['mono']`.
  final String? monoFontFamily;

  /// Radius for controls, section cards, buttons, fields, and dropdowns (at most 8).
  double get controlRadius => math.min(radius, 8.0);

  /// Radius for small controls such as checkboxes and progress bars (at most 4).
  double get smallRadius => math.min(radius, 4.0);

  /// Radius for framed board areas inside a page (at most 12).
  double get boardRadius => math.min(radius, 12.0);

  /// Reads the active [MaprismaStyleExtension] from [context], or returns defaults.
  static MaprismaStyleExtension of(BuildContext context) =>
      Theme.of(context).extension<MaprismaStyleExtension>() ?? const MaprismaStyleExtension();

  @override
  MaprismaStyleExtension copyWith({
    double? radius,
    Color? borderColor,
    double? borderWidth,
    String? monoFontFamily,
  }) => MaprismaStyleExtension(
    radius: radius ?? this.radius,
    borderColor: borderColor ?? this.borderColor,
    borderWidth: borderWidth ?? this.borderWidth,
    monoFontFamily: monoFontFamily ?? this.monoFontFamily,
  );

  @override
  MaprismaStyleExtension lerp(MaprismaStyleExtension? other, double t) {
    if (other == null) return this;
    return MaprismaStyleExtension(
      radius: lerpDouble(radius, other.radius, t) ?? radius,
      borderColor: Color.lerp(borderColor, other.borderColor, t),
      borderWidth: lerpDouble(borderWidth, other.borderWidth, t) ?? borderWidth,
      monoFontFamily: t < 0.5 ? monoFontFamily : other.monoFontFamily,
    );
  }
}
