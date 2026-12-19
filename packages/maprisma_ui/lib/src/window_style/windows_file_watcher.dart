import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:maprisma_core_kit/files.dart' show FileStatStamp, fileStatStamp;

typedef WindowsSettingsReader = Map<String, dynamic> Function(Map<String, String>? env);
typedef WindowsFileStatter = FileStatStamp? Function(String path);

FileStatStamp? defaultWindowsFileStat(String path) => fileStatStamp(path, noFollow: true);

bool _isHiddenLifecycle(AppLifecycleState state) =>
    state == AppLifecycleState.hidden ||
    state == AppLifecycleState.paused ||
    state == AppLifecycleState.detached;

class _WatcherLifecycleObserver with WidgetsBindingObserver {
  _WatcherLifecycleObserver(this._onState);

  final void Function(AppLifecycleState state) _onState;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _onState(state);
}

/// Shared base for [ValueNotifier]s that watch `$XDG_CONFIG_HOME/maprisma/windows.json`
/// using a cheap `stat` check (`mtime` + `size` + `inode`), parent-directory events,
/// a periodic fallback timer, and app-lifecycle pause/resume.
abstract class WindowsFileWatcher<T> extends ValueNotifier<T> {
  WindowsFileWatcher(
    super.initialValue, {
    required Duration every,
    required this.env,
    required String filePath,
    required bool watchDirectory,
    required WindowsSettingsReader readSettings,
    required WindowsFileStatter statFile,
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
    _lifecycleObserver = _WatcherLifecycleObserver(_onLifecycle);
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

  static final _all = <WindowsFileWatcher<dynamic>>{};

  /// Refreshes every active (non-paused) watcher of type [W] immediately.
  static void refreshAllOf<W extends WindowsFileWatcher<dynamic>>() {
    for (final w in List.of(_all)) {
      if (w is W && _all.contains(w) && !w.paused) w.refresh();
    }
  }

  final Map<String, String>? env;
  final Duration _every;
  final String _filePath;
  final String _parentDir;
  final String _fileName;
  final bool _watchDirectory;
  final WindowsSettingsReader _readSettings;
  final WindowsFileStatter _stat;

  late final _WatcherLifecycleObserver _lifecycleObserver;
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

  /// Whether [resolveValue] should still run when `windows.json`'s stat stamp is unchanged.
  bool shouldRecomputeWhenUnchanged(Map<String, dynamic> cachedSettings) => false;

  /// Computes the watched value from the parsed `windows.json` [settings].
  T resolveValue(Map<String, dynamic> settings, Map<String, String>? env);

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

  /// Checks whether `windows.json` changed via stat and updates [value] only when the resolved value changed.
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
    if (!changed && !shouldRecomputeWhenUnchanged(_cachedSettings)) return;
    final next = resolveValue(_cachedSettings, env);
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
