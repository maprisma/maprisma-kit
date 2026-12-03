import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../files/paths.dart';
import '../files/private_files.dart' show readRegularBytes;
import '../process/bounded.dart';
import 'desktop_look.dart' show kdeIniValue;

/// Rule 5a: a main window opens at the size the user last gave it. The runner reports the
/// window's size (`geometry`: width, height, free = shown and neither maximized, fullscreen nor
/// tiled) and takes a saved one (`size`, clamped to the screen there); this side parses, clamps
/// to a sane minimum and saves half a second after the last resize.
const minWindowWidth = 420;
const minWindowHeight = 320;

/// A saved size (`[width, height]`), clamped to at least the minimum; `null` when missing or invalid.
(int, int)? parseWindowSize(Object? value) {
  if (value is! List || value.length != 2) return null;
  final w = value[0], h = value[1];
  if (w is! num || h is! num || !w.isFinite || !h.isFinite) return null;
  if (w <= 0 || h <= 0 || w > 20000 || h > 20000) return null;
  return (max(w.round(), minWindowWidth), max(h.round(), minWindowHeight));
}

/// The size to save from the runner's `geometry` answer, or `null` when not shown, maximized,
/// fullscreen, tiled, invalid, or equal to [saved].
(int, int)? sizeToSave(Object? geometry, (int, int)? saved) {
  if (geometry is! Map || geometry['free'] != true) return null;
  final size = parseWindowSize([geometry['width'], geometry['height']]);
  if (size == null || size == saved) return null;
  return size;
}

/// Maprisma Tiling (the KWin script) sizes the windows it tiles itself without reporting tiled
/// state to GTK. On KDE Plasma with the script active, only apps listed in `floatingClasses`
/// (by default `com.maprisma.Launcher`) keep a saved window size.
bool tiledByMaprismaTiling(String appId, {Map<String, String>? environment, String systemData = '/usr/share'}) {
  final env = environment ?? Platform.environment;
  final names = (env['XDG_CURRENT_DESKTOP'] ?? '').toUpperCase().split(':');
  if (!names.contains('KDE')) return false;

  String text;
  try {
    // one descriptor, non-blocking (a FIFO or device there never blocks or floods), at most 1 MiB
    final bytes = readRegularBytes('${xdgConfigHome(env)}/kwinrc', maxBytes: 1024 * 1024, follow: true);
    text = bytes == null ? '' : utf8.decode(bytes, allowMalformed: true);
  } on Object {
    text = '';
  }

  final enabled = kdeIniValue(text, 'Plugins', 'maprisma-tilingEnabled');
  if (enabled == 'false') return false;
  if (enabled != 'true' &&
      !Directory('${xdgDataHome(env)}/kwin/scripts/maprisma-tiling').existsSync() &&
      !Directory('$systemData/kwin/scripts/maprisma-tiling').existsSync()) {
    return false;
  }
  final floating = (kdeIniValue(text, 'Script-maprisma-tiling', 'floatingClasses') ?? 'com.maprisma.Launcher')
      .split(',')
      .map((c) => c.trim().toLowerCase());
  return !floating.contains(appId.toLowerCase());
}

/// Saves the window's size [delay] after the last resize ([resized], from `didChangeMetrics`).
/// Each resize also samples the size immediately while the window is shown so closing/hiding
/// within [delay] still keeps it ([flush] saves immediately on close).
final class WindowSizeKeeper {
  WindowSizeKeeper({
    required this.geometry,
    required this.save,
    this.saved,
    this.delay = const Duration(milliseconds: 500),
    this.tiled,
    this.notUsers = hyprlandSizeNotUsers,
  });

  /// The runner's `geometry` answer.
  final Future<Object?> Function() geometry;
  final Future<void> Function(int width, int height) save;
  final Duration delay;

  /// Whether the compositor sizes the window itself where the runner cannot tell.
  final bool Function()? tiled;

  /// Whether the current size belongs to the compositor (Hyprland: tiled or fullscreen).
  final Future<bool> Function() notUsers;

  /// The size last saved (or restored).
  (int, int)? saved;
  Timer? _timer;
  (int, int)? _latest;
  Future<void> _sampling = Future.value();

  void resized() {
    _timer?.cancel();
    _sampling = _sample();
    _timer = Timer(delay, () => unawaited(_check()));
  }

  Future<void> _sample() async {
    try {
      _latest = _free(await geometry());
    } on Object {
      // the next resize asks again
    }
  }

  static (int, int)? _free(Object? geo) =>
      geo is Map && geo['free'] == true ? parseWindowSize([geo['width'], geo['height']]) : null;

  Future<void> _check() async {
    await _sampling;
    Object? geo;
    try {
      geo = await geometry();
    } on Object {
      geo = null;
    }
    await _save(_free(geo) ?? _latest);
  }

  /// Flushes any pending resize immediately (when the window is closing).
  Future<void> flush() async {
    if (_timer?.isActive != true) return;
    _timer!.cancel();
    await _sampling;
    await _save(_latest);
  }

  Future<void> _save((int, int)? size) async {
    if (size == null || size == saved) return;
    try {
      if (tiled?.call() ?? false) return;
    } on Object {
      // cannot tell: save
    }
    if (await notUsers()) return;
    saved = size;
    try {
      await save(size.$1, size.$2);
    } on Object {
      saved = null; // the next resize tries again
    }
  }

  void dispose() => _timer?.cancel();
}

/// A saved window position (`[x, y]`, Hyprland layout pixels); `null` when missing or invalid.
(int, int)? parseWindowPosition(Object? value) {
  if (value is! List || value.length != 2) return null;
  final x = value[0], y = value[1];
  if (x is! int || y is! int || x.abs() > 100000 || y.abs() > 100000) return null;
  return (x, y);
}

/// From `hyprctl -j clients`: where [processId]'s window is when floating and not fullscreen; `null` otherwise.
(int, int)? hyprPosition(String clientsJson, int processId) {
  if (hyprNotUsers(clientsJson, processId) != false) return null;
  for (final client in jsonDecode(clientsJson) as List) {
    if (client is Map && client['pid'] == processId) {
      final at = client['at'];
      if (at is List && at.length == 2 && at[0] is int && at[1] is int) {
        return (at[0] as int, at[1] as int);
      }
    }
  }
  return null;
}

/// From `hyprctl -j monitors`: whether a window at [position] with [size] keeps at least
/// 48 logical pixels on an active monitor.
bool onAMonitor(String monitorsJson, (int, int) position, (int, int) size) {
  Object? list;
  try {
    list = jsonDecode(monitorsJson);
  } on FormatException {
    return false;
  }
  if (list is! List) return false;
  final (x, y) = position;
  for (final m in list) {
    if (m is! Map) continue;
    final scale = (m['scale'] is num && (m['scale'] as num) > 0) ? (m['scale'] as num).toDouble() : 1.0;
    final mx = m['x'], my = m['y'], mw = m['width'], mh = m['height'];
    if (mx is! num || my is! num || mw is! num || mh is! num) continue;
    final w = mw / scale, h = mh / scale;
    if (x + size.$1 - 48 >= mx && x + 48 <= mx + w && y >= my && y + 48 <= my + h) return true;
  }
  return false;
}

/// App lifecycle states [WindowPlaceKeeper.lifecycle] needs without importing Flutter:
/// `AppLifecycleStateName.values.byName(state.name)`.
enum AppLifecycleStateName { detached, resumed, inactive, hidden, paused }

/// Hyprland: remembers and restores a floating window's position via `hyprctl`.
/// Inactive on non-Hyprland desktops, under `FLUTTER_TEST=true`, or during off-screen
/// screenshot runs (`MAPRISMA_OFFSHOT`).
final class WindowPlaceKeeper {
  WindowPlaceKeeper({
    required (int, int)? saved,
    required this.save,
    this.every = const Duration(seconds: 2),
    Map<String, String>? environment,
    Future<ProcessResult> Function(List<String> args)? run,
    int? processId,
  }) : _saved = saved,
       _env = environment ?? Platform.environment,
       _run = run ?? _hyprctl,
       _pid = processId ?? pid;

  final Future<void> Function(int x, int y) save;
  final Duration every;
  final Map<String, String> _env;
  final Future<ProcessResult> Function(List<String> args) _run;
  final int _pid;
  (int, int)? _saved;
  Timer? _timer;
  bool _shown = true;
  bool _sampling = false; // one sample at a time (a slow hyprctl or save never overlaps the next)
  bool _disposed = false; // nothing is saved or moved after dispose

  bool get active =>
      _env['FLUTTER_TEST'] != 'true' && (_env['MAPRISMA_OFFSHOT'] ?? '').isEmpty && _hyprlandDesktop(_env);

  Future<String?> _ask(List<String> args) async {
    try {
      final r = await _run(args).timeout(const Duration(seconds: 2));
      return r.exitCode == 0 ? r.stdout.toString() : null;
    } on Object {
      return null;
    }
  }

  /// Restores the saved position at startup and begins periodic sampling while shown.
  void start() {
    if (!active) return;
    unawaited(restore());
    _timer = Timer.periodic(every, (_) {
      if (_shown) unawaited(sample());
    });
  }

  /// Stops sampling while hidden and restores position when shown again.
  void lifecycle(AppLifecycleStateName state) {
    if (!active) return;
    final shown = state != AppLifecycleStateName.hidden && state != AppLifecycleStateName.paused;
    if (shown && !_shown) unawaited(restore());
    _shown = shown;
  }

  /// Samples the current floating position and saves it when changed.
  Future<void> sample() async {
    if (_sampling || _disposed) return;
    _sampling = true;
    try {
      final clients = await _ask(['-j', 'clients']);
      if (clients == null || _disposed) return;
      final at = hyprPosition(clients, _pid);
      if (at == null || at == _saved) return;
      final before = _saved;
      _saved = at;
      try {
        await save(at.$1, at.$2);
      } on Object {
        _saved = before; // not saved: the next sample tries again (never an unhandled error)
      }
    } finally {
      _sampling = false;
    }
  }

  /// Polls `hyprctl -j clients` until mapped (up to 3 s) and moves the window back to its saved position.
  Future<void> restore() async {
    final place = _saved;
    if (place == null) return;
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (_disposed) return;
      final clients = await _ask(['-j', 'clients']);
      if (clients == null || _disposed) return;
      if (hyprNotUsers(clients, _pid) == null) continue;
      if (hyprNotUsers(clients, _pid) == true) return;
      final size = _sizeOf(clients);
      if (hyprPosition(clients, _pid) == place || size == null) return;
      final monitors = await _ask(['-j', 'monitors']);
      if (_disposed) return;
      if (monitors != null && onAMonitor(monitors, place, size)) {
        await _ask([
          'eval',
          "hl.dispatch(hl.dsp.window.move({ x = ${place.$1}, y = ${place.$2}, window = 'pid:$_pid' }))",
        ]);
      }
      return;
    }
  }

  (int, int)? _sizeOf(String clientsJson) {
    final Object? list;
    try {
      list = jsonDecode(clientsJson);
    } on FormatException {
      return null;
    }
    if (list is! List) return null;
    for (final client in list) {
      if (client is Map && client['pid'] == _pid && client['size'] is List) {
        final s = client['size'] as List;
        if (s.length == 2 && s[0] is int && s[1] is int) return (s[0] as int, s[1] as int);
      }
    }
    return null;
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}

/// Largest `hyprctl` answer read (`-j clients` lists every window with its title).
const _maxHyprctlBytes = 4 * 1024 * 1024;

/// `hyprctl [args]` bounded in bytes and time ([readBoundedText]: killed when a bound is hit, so
/// a stalled `hyprctl` never piles up behind the 2-second sampling), as a [ProcessResult].
Future<ProcessResult> _hyprctl(List<String> args) async {
  final out = await readBoundedText(
    ['hyprctl', ...args],
    maxBytes: _maxHyprctlBytes,
    timeout: const Duration(seconds: 2),
  );
  return ProcessResult(0, out == null ? 1 : 0, out ?? '', '');
}

/// On Hyprland, returns `true` when this process's window is tiled or fullscreen (not a user-chosen size).
Future<bool> hyprlandSizeNotUsers({
  Map<String, String>? environment,
  int? processId,
  Future<ProcessResult> Function()? clients,
}) async {
  final env = environment ?? Platform.environment;
  if (!_hyprlandDesktop(env)) return false;
  try {
    final result = await (clients ?? () => _hyprctl(['-j', 'clients']))().timeout(const Duration(seconds: 2));
    if (result.exitCode != 0) return false;
    return hyprNotUsers(result.stdout.toString(), processId ?? pid) ?? false;
  } on Object {
    return false;
  }
}

/// From `hyprctl -j clients`: whether [processId]'s window is tiled or fullscreen; `null` if unlisted.
bool? hyprNotUsers(String clientsJson, int processId) {
  Object? list;
  try {
    list = jsonDecode(clientsJson);
  } on FormatException {
    return null;
  }
  if (list is! List) return null;
  for (final client in list) {
    if (client is Map && client['pid'] == processId) {
      final fullscreen = client['fullscreen'];
      return client['floating'] != true || (fullscreen is num && fullscreen != 0) || fullscreen == true;
    }
  }
  return null;
}

bool _hyprlandDesktop(Map<String, String> env) {
  final forced = (env['MAPRISMA_DESKTOP'] ?? '').trim().toLowerCase();
  if (forced.isNotEmpty) return forced == 'hyprland';
  final names = (env['XDG_CURRENT_DESKTOP'] ?? '')
      .toLowerCase()
      .split(':')
      .map((n) => n.trim())
      .where((n) => n.isNotEmpty)
      .toList();
  if (names.isNotEmpty) return names.contains('hyprland');
  return (env['HYPRLAND_INSTANCE_SIGNATURE'] ?? '').isNotEmpty;
}
