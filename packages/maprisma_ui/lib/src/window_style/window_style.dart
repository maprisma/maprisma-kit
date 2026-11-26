import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_core_kit/desktop.dart';

/// Watches `~/.config/maprisma/windows.json` (and Omarchy toggle files when set to `follow`)
/// and exposes the resolved window background alpha as a [ValueNotifier<double>].
class WindowStyleWatcher extends ValueNotifier<double> {
  WindowStyleWatcher({Duration every = const Duration(seconds: 3), this.env})
    : super(windowAlpha(resolvedWindowStyle(env))) {
    _timer = Timer.periodic(every, (_) => refresh());
    _all.add(this);
  }

  static final _all = <WindowStyleWatcher>{};

  /// Refreshes every live watcher immediately (call after changing `windows.json` in-app).
  static void refreshAll() {
    for (final w in List.of(_all)) {
      if (_all.contains(w)) w.refresh();
    }
  }

  final Map<String, String>? env;
  late final Timer _timer;

  void refresh() => value = windowAlpha(resolvedWindowStyle(env));

  @override
  void dispose() {
    _all.remove(this);
    _timer.cancel();
    super.dispose();
  }
}

/// Applies Maprisma's window alpha to [theme]:
/// - `scaffoldBackgroundColor` and `canvasColor` get [alpha];
/// - surface containers and cards get `(1 + alpha) / 2` (0.8 for Glassy, 0.95 for Transparent);
/// - dialogs, popup menus, menus, and dropdown menus stay solid for legibility.
ThemeData withWindowAlpha(ThemeData theme, double alpha) {
  if (alpha >= 1) return theme;
  final s = theme.colorScheme;
  final cardAlpha = (1 + alpha) / 2;
  Color see(Color c, double a) => c.withValues(alpha: c.a * a);
  final solidMenu = theme.menuTheme.style?.backgroundColor ?? WidgetStatePropertyAll(s.surfaceContainer);
  return theme.copyWith(
    scaffoldBackgroundColor: see(theme.scaffoldBackgroundColor, alpha),
    canvasColor: see(theme.canvasColor, alpha),
    colorScheme: s.copyWith(
      surfaceContainerLowest: see(s.surfaceContainerLowest, cardAlpha),
      surfaceContainerLow: see(s.surfaceContainerLow, cardAlpha),
      surfaceContainer: see(s.surfaceContainer, cardAlpha),
    ),
    cardTheme: theme.cardTheme.copyWith(color: see(theme.cardTheme.color ?? s.surfaceContainerLow, cardAlpha)),
    dialogTheme: theme.dialogTheme.copyWith(backgroundColor: theme.dialogTheme.backgroundColor ?? s.surfaceContainerHigh),
    popupMenuTheme: theme.popupMenuTheme.copyWith(color: theme.popupMenuTheme.color ?? s.surfaceContainer),
    menuTheme: MenuThemeData(style: (theme.menuTheme.style ?? const MenuStyle()).copyWith(backgroundColor: solidMenu)),
    dropdownMenuTheme: theme.dropdownMenuTheme.copyWith(
      menuStyle: (theme.dropdownMenuTheme.menuStyle ?? const MenuStyle()).copyWith(backgroundColor: solidMenu),
    ),
  );
}
