import 'package:maprisma_core_kit/desktop.dart' show readWindowsFile, windowsFilePath;
import 'package:maprisma_core_kit/files.dart' show FileStatStamp;
import 'package:maprisma_core_kit/skin.dart';

import '../window_style/windows_file_watcher.dart';

String _skinFromSettings(Map<String, dynamic> settings) {
  final raw = settings[skinKey];
  return normalizeSkin(raw is String ? raw : null);
}

/// Watches `$XDG_CONFIG_HOME/maprisma/windows.json` and exposes Maprisma's
/// global App Skin (`chosenGlobalSkin`) as a [ValueNotifier<String>].
///
/// Uses a cheap `stat` check (`mtime` + `size` + `inode`) and only re-reads and
/// parses `windows.json` when its metadata actually changed. Watches the parent
/// directory for immediate atomic-rename notifications with a periodic fallback
/// timer, and pauses automatically while the app is hidden (or via [pause]/[resume]).
class GlobalSkinWatcher extends WindowsFileWatcher<String> {
  factory GlobalSkinWatcher({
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
    final initial = _skinFromSettings(settings);
    return GlobalSkinWatcher._(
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

  GlobalSkinWatcher._(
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
  static void refreshAll() => WindowsFileWatcher.refreshAllOf<GlobalSkinWatcher>();

  @override
  String resolveValue(Map<String, dynamic> settings, Map<String, String>? env) => _skinFromSettings(settings);
}
