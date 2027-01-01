import 'package:material_ui/material_ui.dart';

import '../style/style_extension.dart';

/// Standard vertical spacing between page blocks in Maprisma apps.
const double maprismaGap = 12.0;

/// 11 px bold uppercase section heading (Maprisma layout rule).
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w700,
      letterSpacing: 1,
      color: color ?? Theme.of(context).colorScheme.onSurface,
    ),
  );
}

/// Muted or error helper caption (`bodySmall`).
class Hint extends StatelessWidget {
  const Hint(this.text, {super.key, this.error = false});

  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: error ? scheme.error : scheme.onSurfaceVariant,
        fontWeight: error ? FontWeight.w700 : FontWeight.w400,
        height: 1.35,
      ),
    );
  }
}

/// Uppercase tab title immediately followed by a short [Hint] description.
class TabIntro extends StatelessWidget {
  const TabIntro(this.title, this.text, {super.key});

  final String title;
  final String text;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SectionTitle(title),
      const SizedBox(height: 4),
      Hint(text),
    ],
  );
}

/// Collapsible card with a clickable header, optional [icon], collapsed [summary],
/// optional trailing [action], and animated reveal.
///
/// Controlled externally when [open] is non-null; self-managed starting from
/// [initiallyOpen] otherwise.
class FoldCard extends StatefulWidget {
  const FoldCard({
    super.key,
    required this.title,
    required this.child,
    this.icon,
    this.summary = '',
    this.action,
    this.initiallyOpen = false,
    this.open,
    this.onToggle,
  });

  final String title;
  final String summary;
  final IconData? icon;
  final Widget child;
  final Widget? action;
  final bool initiallyOpen;

  /// External open state (pair with [onToggle]).
  final bool? open;
  final ValueChanged<bool>? onToggle;

  @override
  State<FoldCard> createState() => _FoldCardState();
}

class _FoldCardState extends State<FoldCard> {
  late bool _open = widget.initiallyOpen;
  bool get _isOpen => widget.open ?? _open;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = MaprismaStyleExtension.of(context);
    final isOpen = _isOpen;

    return Container(
      decoration: BoxDecoration(
        color: style.borderColor != null
            ? (theme.cardTheme.color ?? scheme.onSurface.withValues(alpha: .03))
            : scheme.onSurface.withValues(alpha: .03),
        border: Border.all(
          color: style.borderColor ?? scheme.onSurface.withValues(alpha: .10),
          width: style.borderWidth,
        ),
        borderRadius: BorderRadius.circular(style.radius),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                final next = !isOpen;
                if (widget.open == null) setState(() => _open = next);
                widget.onToggle?.call(next);
              },
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 34),
                child: Row(
                  children: [
                    Icon(isOpen ? Icons.expand_more : Icons.chevron_right, size: 18, color: scheme.onSurface),
                    const SizedBox(width: 8),
                    if (widget.icon != null) ...[
                      Icon(widget.icon, size: 18, color: scheme.onSurface),
                      const SizedBox(width: 8),
                    ],
                    SectionTitle(widget.title),
                    const SizedBox(width: 8),
                    Expanded(
                      child: isOpen || widget.summary.isEmpty
                          ? const SizedBox()
                          : Text(
                              widget.summary,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                    ),
                    ?widget.action,
                  ],
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment.topCenter,
            child: isOpen
                ? Padding(
                    padding: const EdgeInsets.only(top: maprismaGap, bottom: 8),
                    child: widget.child,
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}
