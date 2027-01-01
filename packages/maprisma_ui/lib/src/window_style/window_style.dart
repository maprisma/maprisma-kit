import 'package:material_ui/material_ui.dart';
import 'package:maprisma_core_kit/desktop.dart';
import 'package:maprisma_core_kit/files.dart' show FileStatStamp;

import 'windows_file_watcher.dart';

/// Watches `~/.config/maprisma/windows.json` (and Omarchy toggle files when set to `follow`)
/// and exposes the resolved window background alpha as a [ValueNotifier<double>].
///
/// Uses a cheap `stat` check (`mtime` + `size` + `inode`) and only re-reads and parses
/// `windows.json` when its metadata actually changed. Watches the parent directory for
/// immediate atomic-rename notifications with a periodic fallback timer, and pauses
/// automatically while the app is hidden (or via [pause]/[resume]).
class WindowStyleWatcher extends WindowsFileWatcher<double> {
  factory WindowStyleWatcher({
    Duration every = const Duration(seconds: 3),
    Map<String, String>? env,
    bool watchDirectory = true,
    Map<String, dynamic> Function(Map<String, String>? env)? readSettings,
    FileStatStamp? Function(String path)? statFile,
  }) {
    final path = windowsFilePath(env);
    final WindowsSettingsReader reader = readSettings ?? readWindowsFile;
    final statter = statFile ?? defaultWindowsFileStat;
    final stamp = statter(path);
    final settings = stamp != null ? reader(env) : const <String, dynamic>{};
    final initial = windowAlpha(resolveWindowStyleFromSettings(settings, env));
    return WindowStyleWatcher._(
      initial,
      every: every,
      env: env,
      filePath: path,
      watchDirectory: watchDirectory,
      readSettings: reader,
      statFile: statter,
      initialStamp: stamp,
      initialSettings: settings,
    );
  }

  WindowStyleWatcher._(
    super.initialValue, {
    required super.every,
    required super.env,
    required super.filePath,
    required super.watchDirectory,
    required super.readSettings,
    required super.statFile,
    required super.initialStamp,
    required super.initialSettings,
  });

  /// Refreshes every active (non-paused) watcher immediately (call after changing `windows.json` in-app).
  static void refreshAll() => WindowsFileWatcher.refreshAllOf<WindowStyleWatcher>();

  @override
  bool shouldRecomputeWhenUnchanged(Map<String, dynamic> cachedSettings) => cachedSettings['style'] == 'follow';

  @override
  double resolveValue(Map<String, dynamic> settings, Map<String, String>? env) =>
      windowAlpha(resolveWindowStyleFromSettings(settings, env));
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
