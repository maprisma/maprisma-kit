import 'package:material_ui/material_ui.dart';

import '../style/style_extension.dart';

/// COSMIC Settings page metrics (`settings::section`, `settings::item`, `list_column`):
/// a page title, sections with a heading over a rounded card whose rows are separated by
/// thin dividers, and rows with title (+ dimmer description) on the left and control on the right.
abstract final class SettingsMetrics {
  /// Maximum width of the centred content column.
  static const maxWidth = 800.0;

  /// Horizontal page padding: 32 px on regular windows, 16 px below 648 px.
  static double sidePadding(BuildContext context) => MediaQuery.sizeOf(context).width < 648 ? 16 : 32;

  static const sectionGap = 24.0;
  static const headingGap = 8.0;
  static const rowPadding = EdgeInsets.symmetric(horizontal: 24, vertical: 8);
  static const rowMinHeight = 48.0;
  static const rowSpacing = 12.0;
}

/// COSMIC `title3`: 24 px bold on-surface page title style.
TextStyle pageTitleStyle(BuildContext context) => Theme.of(context).textTheme.headlineSmall!.copyWith(
  height: 1.5,
  fontWeight: FontWeight.w700,
  color: Theme.of(context).colorScheme.onSurface,
);

/// Page title shown above the sections in a [SettingsPage].
class SettingsTitle extends StatelessWidget {
  const SettingsTitle(this.text, {super.key, this.trailing = const []});

  final String text;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Row(
      children: [
        Expanded(
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: pageTitleStyle(context)),
        ),
        ...trailing,
      ],
    ),
  );
}

/// Scrolling COSMIC-style settings page: title and sections in a centred column
/// constrained to [SettingsMetrics.maxWidth].
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.title, required this.children, this.actions = const []});

  final String title;
  final List<Widget> actions;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ListView(
    // The page is one tall child, so ListView's IndexedSemantics wrapper (index 0) would form a
    // semantics node that is no boundary. With Flutter 3.47 that made the semantics pass crash
    // (null geometry in _updateSemanticsNodeGeometry) when the theme cross-faded while a dropdown
    // route closed and a button sat beyond viewport + cacheExtent.
    addSemanticIndexes: false,
    padding: EdgeInsets.fromLTRB(SettingsMetrics.sidePadding(context), 16, SettingsMetrics.sidePadding(context), 24),
    children: [
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: SettingsMetrics.maxWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (title.isNotEmpty || actions.isNotEmpty) SettingsTitle(title, trailing: actions),
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const SizedBox(height: SettingsMetrics.sectionGap),
                children[i],
              ],
            ],
          ),
        ),
      ),
    ],
  );
}

/// Optional heading over a rounded card of rows separated by thin dividers, plus an optional [note] below.
class SettingsSection extends StatelessWidget {
  const SettingsSection({super.key, this.title, this.note, required this.children});

  final String? title;

  /// Optional helper line below the card (e.g. where a setting is stored).
  final String? note;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = MaprismaStyleExtension.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null)
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: SettingsMetrics.headingGap),
            child: Text(title!, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          ),
        Container(
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.circular(style.controlRadius),
            border: style.borderColor == null
                ? null
                : Border.all(color: style.borderColor!, width: style.borderWidth),
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0) Divider(height: 1, thickness: 1, color: scheme.outlineVariant.withValues(alpha: .6)),
                  children[i],
                ],
              ],
            ),
          ),
        ),
        if (note != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 6, 2, 0),
            child: Text(note!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          ),
      ],
    );
  }
}

/// One settings row: optional [leading], [title] + dimmer [description] on the left,
/// [trailing] control on the right; [onTap] makes the entire row interactive.
class SettingsItem extends StatelessWidget {
  const SettingsItem({super.key, required this.title, this.description, this.trailing, this.onTap, this.leading});

  final String title;
  final String? description;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: SettingsMetrics.rowMinHeight),
      child: Padding(
        padding: SettingsMetrics.rowPadding,
        child: Row(
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: SettingsMetrics.rowSpacing)],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title),
                  if (description != null && description!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        description!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: SettingsMetrics.rowSpacing), trailing!],
          ],
        ),
      ),
    );
    return onTap == null ? row : InkWell(onTap: onTap, child: row);
  }
}

/// Alias for [SettingsItem].
typedef SettingsRow = SettingsItem;

/// A toggle-switch row; tapping anywhere on the row toggles the value.
class SettingsToggle extends StatelessWidget {
  const SettingsToggle({super.key, required this.title, this.description, required this.value, required this.onChanged});

  final String title;
  final String? description;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => SettingsItem(
    title: title,
    description: description,
    onTap: onChanged == null ? null : () => onChanged!(!value),
    trailing: Switch(value: value, onChanged: onChanged),
  );
}

/// A dropdown choice row (`(value, label)` pairs), with optional [swatch] color dot or custom [leading] widget.
class SettingsChoice<T> extends StatelessWidget {
  const SettingsChoice({
    super.key,
    required this.title,
    this.description,
    required this.value,
    required this.choices,
    required this.onChanged,
    this.disabled = const {},
    this.swatch,
    this.leading,
  });

  final String title;
  final String? description;
  final T value;
  final List<(T, String)> choices;

  /// Choices rendered disabled (visible but not selectable).
  final Set<T> disabled;
  final ValueChanged<T>? onChanged;

  /// Optional color swatch circle rendered before each choice label.
  final Color? Function(T value)? swatch;

  /// Optional arbitrary leading widget rendered before each choice label (takes precedence over [swatch]).
  final Widget? Function(T value)? leading;

  @override
  Widget build(BuildContext context) {
    final style = MaprismaStyleExtension.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final innerWidth = constraints.maxWidth.isFinite
            ? (constraints.maxWidth - SettingsMetrics.rowPadding.horizontal).clamp(0.0, double.infinity)
            : SettingsMetrics.maxWidth - SettingsMetrics.rowPadding.horizontal;
        // Cap the dropdown width so long choice labels (e.g. HDMI/DP audio sinks) ellipsize
        // instead of squeezing the title column on the left into a narrow vertical strip.
        final maxControlWidth = (innerWidth * 0.6).clamp(0.0, 440.0);
        // Leave room for the dropdown's trailing arrow icon (24 px) inside maxControlWidth.
        final maxLabelWidth = (maxControlWidth - 28.0).clamp(0.0, 412.0);
        return SettingsItem(
          title: title,
          description: description,
          trailing: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxControlWidth),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<T>(
                value: choices.any((c) => c.$1 == value) ? value : null,
                isDense: true,
                alignment: AlignmentDirectional.centerEnd,
                borderRadius: BorderRadius.circular(style.radius),
                dropdownColor: Theme.of(context).colorScheme.surfaceContainerHigh,
                selectedItemBuilder: (context) => [
                  for (final (v, label) in choices)
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxLabelWidth),
                      child: _choiceChild(context, v, label, ellipsize: true),
                    ),
                ],
                items: [
                  for (final (v, label) in choices)
                    DropdownMenuItem<T>(
                      value: v,
                      enabled: !disabled.contains(v),
                      child: _choiceChild(context, v, label),
                    ),
                ],
                onChanged: onChanged == null ? null : (v) => v == null ? null : onChanged!(v),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _choiceChild(BuildContext context, T v, String label, {bool ellipsize = false}) {
    final textStyle = disabled.contains(v) ? TextStyle(color: Theme.of(context).disabledColor) : null;
    final text = Text(
      label,
      style: textStyle,
      maxLines: ellipsize ? 1 : null,
      overflow: ellipsize ? TextOverflow.ellipsis : null,
      softWrap: !ellipsize,
    );
    final prefix = leading?.call(v) ??
        switch (swatch?.call(v)) {
          final color? => Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          null => null,
        };
    if (prefix == null) return text;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        prefix,
        const SizedBox(width: 8),
        if (ellipsize) Flexible(child: text) else text,
      ],
    );
  }
}

/// A slider row with the formatted value label at the right; [onChangeEnd] commits the change.
class SettingsSlider extends StatefulWidget {
  const SettingsSlider({
    super.key,
    required this.title,
    this.description,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    required this.label,
    required this.onChangeEnd,
    this.leading,
  });

  final String title;
  final String? description;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String Function(double value) label;
  final ValueChanged<double>? onChangeEnd;

  /// Optional leading button left of the slider (e.g. mute toggle).
  final Widget? leading;

  @override
  State<SettingsSlider> createState() => _SettingsSliderState();
}

class _SettingsSliderState extends State<SettingsSlider> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final v = (_dragging ?? widget.value).clamp(widget.min, widget.max);
    return SettingsItem(
      title: widget.title,
      description: widget.description,
      trailing: SizedBox(
        width: 280,
        child: Row(
          children: [
            ?widget.leading,
            Expanded(
              child: Slider(
                value: v,
                min: widget.min,
                max: widget.max,
                divisions: widget.divisions,
                onChanged: widget.onChangeEnd == null ? null : (x) => setState(() => _dragging = x),
                onChangeEnd: widget.onChangeEnd == null
                    ? null
                    : (x) {
                        widget.onChangeEnd!(x);
                        setState(() => _dragging = null);
                      },
              ),
            ),
            SizedBox(width: 64, child: Text(widget.label(v), textAlign: TextAlign.end, maxLines: 1, softWrap: false)),
          ],
        ),
      ),
    );
  }
}
