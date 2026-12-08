import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_core_kit/desktop.dart';
import 'package:maprisma_core_kit/files.dart' show FileStatStamp, fileStatStamp;

FileStatStamp? _defaultStat(String path) => fileStatStamp(path, noFollow: true);

bool _isHiddenLifecycle(AppLifecycleState state) =>
    state == AppLifecycleState.hidden ||
    state == AppLifecycleState.paused ||
    state == AppLifecycleState.detached;

class _WindowStyleLifecycleObserver with WidgetsBindingObserver {
  _WindowStyleLifecycleObserver(this._onState);

  final void Function(AppLifecycleState state) _onState;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _onState(state);
}

/// Watches `~/.config/maprisma/windows.json` (and Omarchy toggle files when set to `follow`)
/// and exposes the resolved window background alpha as a [ValueNotifier<double>].
///
/// Uses a cheap `stat` check (`mtime` + `size` + `inode`) and only re-reads and parses
/// `windows.json` when its metadata actually changed. Watches the parent directory for
/// immediate atomic-rename notifications with a periodic fallback timer, and pauses
/// automatically while the app is hidden (or via [pause]/[resume]).
class WindowStyleWatcher extends ValueNotifier<double> {
  factory WindowStyleWatcher({
    Duration every = const Duration(seconds: 3),
    Map<String, String>? env,
    bool watchDirectory = true,
    Map<String, dynamic> Function(Map<String, String>? env)? readSettings,
    FileStatStamp? Function(String path)? statFile,
  }) {
    final path = windowsFilePath(env);
    final Map<String, dynamic> Function(Map<String, String>? env) reader = readSettings ?? readWindowsFile;
    final statter = statFile ?? _defaultStat;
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
    required Duration every,
    required this.env,
    required String filePath,
    required bool watchDirectory,
    required Map<String, dynamic> Function(Map<String, String>? env) readSettings,
    required FileStatStamp? Function(String path) statFile,
    required FileStatStamp? initialStamp,
    required Map<String, dynamic> initialSettings,
  }) : _every = every,
       _filePath = filePath,
       _parentDir = File(filePath).parent.path,
       _fileName = File(filePath).uri.pathSegments.last,
       _watchDirectory = watchDirectory,
       _readSettings = readSettings,
       _stat = statFile,
       _lastStamp = initialStamp,
       _cachedSettings = initialSettings {
    _lifecycleObserver = _WindowStyleLifecycleObserver(_onLifecycle);
    try {
      final binding = WidgetsBinding.instance;
      binding.addObserver(_lifecycleObserver);
      _observingLifecycle = true;
      final state = binding.lifecycleState;
      if (state != null) _lifecyclePaused = _isHiddenLifecycle(state);
    } on Object {
      // Plain unit tests without an initialized WidgetsBinding still work via pause()/resume().
    }
    _all.add(this);
    if (!paused) _startWatching();
  }

  static final _all = <WindowStyleWatcher>{};

  /// Refreshes every active (non-paused) watcher immediately (call after changing `windows.json` in-app).
  static void refreshAll() {
    for (final w in List.of(_all)) {
      if (_all.contains(w) && !w.paused) w.refresh();
    }
  }

  final Map<String, String>? env;
  final Duration _every;
  final String _filePath;
  final String _parentDir;
  final String _fileName;
  final bool _watchDirectory;
  final Map<String, dynamic> Function(Map<String, String>? env) _readSettings;
  final FileStatStamp? Function(String path) _stat;

  late final _WindowStyleLifecycleObserver _lifecycleObserver;
  bool _observingLifecycle = false;
  FileStatStamp? _lastStamp;
  Map<String, dynamic> _cachedSettings;
  Timer? _timer;
  StreamSubscription<FileSystemEvent>? _dirSub;
  bool _manuallyPaused = false;
  bool _lifecyclePaused = false;
  bool _disposed = false;

  /// Whether polling and directory watching are currently paused (manually or while app is hidden).
  bool get paused => _manuallyPaused || _lifecyclePaused;

  /// Pauses directory watching and periodic checks until [resume] is called.
  void pause() {
    if (_disposed || _manuallyPaused) return;
    _manuallyPaused = true;
    _stopWatching();
  }

  /// Resumes watching and refreshes immediately if the app is not lifecycle-hidden.
  void resume() {
    if (_disposed || !_manuallyPaused) return;
    _manuallyPaused = false;
    if (!paused) {
      refresh();
      _startWatching();
    }
  }

  void _onLifecycle(AppLifecycleState state) {
    if (_disposed) return;
    final hidden = _isHiddenLifecycle(state);
    if (hidden == _lifecyclePaused) return;
    final wasPaused = paused;
    _lifecyclePaused = hidden;
    if (paused && !wasPaused) {
      _stopWatching();
    } else if (!paused && wasPaused) {
      refresh();
      _startWatching();
    }
  }

  void _startWatching() {
    if (_disposed || paused) return;
    if (_watchDirectory && _dirSub == null) _tryAttachDirWatch();
    _timer ??= Timer.periodic(_every, (_) => _onTick());
  }

  void _stopWatching() {
    _timer?.cancel();
    _timer = null;
    _stopDirWatch();
  }

  void _stopDirWatch() {
    final sub = _dirSub;
    _dirSub = null;
    if (sub != null) unawaited(sub.cancel());
  }

  void _tryAttachDirWatch() {
    if (_disposed || paused || _dirSub != null) return;
    final dir = Directory(_parentDir);
    if (!dir.existsSync()) return;
    try {
      _dirSub = dir.watch(recursive: false).listen(
        (event) {
          if (_disposed || paused) return;
          if (_isTargetEvent(event)) refresh();
        },
        onError: (_) => _stopDirWatch(),
        onDone: () => _dirSub = null,
      );
    } on Object {
      // Directory unavailable or inotify watch limit reached: timer fallback stays active.
    }
  }

  bool _isTargetEvent(FileSystemEvent event) {
    if (_hasTargetBasename(event.path)) return true;
    if (event is FileSystemMoveEvent && _hasTargetBasename(event.destination)) return true;
    return false;
  }

  bool _hasTargetBasename(String? candidate) {
    if (candidate == null || candidate.isEmpty) return false;
    final idx = candidate.lastIndexOf(Platform.pathSeparator);
    final name = idx >= 0 ? candidate.substring(idx + 1) : candidate;
    return name == _fileName;
  }

  void _onTick() {
    if (_disposed || paused) return;
    if (_watchDirectory && _dirSub == null) _tryAttachDirWatch();
    refresh();
  }

  /// Checks whether `windows.json` changed via stat and updates [value] only when the resolved alpha changed.
  ///
  /// Pass [force] = `true` to bypass the stat check and re-read unconditionally.
  void refresh({bool force = false}) {
    if (_disposed) return;
    final stamp = _stat(_filePath);
    final changed = force || stamp != _lastStamp;
    if (changed) {
      _lastStamp = stamp;
      _cachedSettings = stamp != null ? _readSettings(env) : const <String, dynamic>{};
    }
    if (!changed && _cachedSettings['style'] != 'follow') return;
    final next = windowAlpha(resolveWindowStyleFromSettings(_cachedSettings, env));
    if (next != value) value = next;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _all.remove(this);
    _stopWatching();
    if (_observingLifecycle) {
      _observingLifecycle = false;
      try {
        WidgetsBinding.instance.removeObserver(_lifecycleObserver);
      } on Object {
        // binding already torn down
      }
    }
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
