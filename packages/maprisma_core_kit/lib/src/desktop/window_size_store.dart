import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../files/paths.dart';
import '../files/private_files.dart' show readRegularBytes;
import '../process/bounded.dart';
import '../process/runner.dart';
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

typedef _HyprClientInfo = ({bool notUsers, (int, int)? at, (int, int)? size});

_HyprClientInfo? _parseHyprClient(
  String clientsJson,
  int processId, [
  Object? Function(String) decode = jsonDecode,
]) {
  final Object? list;
  try {
    list = decode(clientsJson);
  } on FormatException {
    return null;
  }
  if (list is! List) return null;
  for (final client in list) {
    if (client is Map && client['pid'] == processId) {
      final fullscreen = client['fullscreen'];
      final notUsers =
          client['floating'] != true || (fullscreen is num && fullscreen != 0) || fullscreen == true;
      (int, int)? at;
      final rawAt = client['at'];
      if (rawAt is List && rawAt.length == 2 && rawAt[0] is int && rawAt[1] is int) {
        at = (rawAt[0] as int, rawAt[1] as int);
      }
      (int, int)? size;
      final rawSize = client['size'];
      if (rawSize is List && rawSize.length == 2 && rawSize[0] is int && rawSize[1] is int) {
        size = (rawSize[0] as int, rawSize[1] as int);
      }
      return (notUsers: notUsers, at: at, size: size);
    }
  }
  return null;
}

/// From `hyprctl -j clients`: where [processId]'s window is when floating and not fullscreen; `null` otherwise.
(int, int)? hyprPosition(String clientsJson, int processId) {
  final info = _parseHyprClient(clientsJson, processId);
  if (info == null || info.notUsers) return null;
  return info.at;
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

/// Hyprland: remembers and restores a floating window's position via Hyprland's IPC request
/// socket (falling back to `hyprctl`).
/// Inactive on non-Hyprland desktops, under `FLUTTER_TEST=true`, or during off-screen
/// screenshot runs (`MAPRISMA_OFFSHOT`).
final class WindowPlaceKeeper {
  WindowPlaceKeeper({
    required (int, int)? saved,
    required this.save,
    this.every = const Duration(seconds: 2),
    Map<String, String>? environment,
    @Deprecated('Pass processRunner (a ProcessRunner) instead.') Future<ProcessResult> Function(List<String> args)? run,
    ProcessRunner? processRunner,
    int? processId,
    Object? Function(String)? decodeJson,
    Duration restoreDelay = const Duration(milliseconds: 50),
    bool? useSocket,
  }) : _saved = saved,
       _env = environment ?? Platform.environment,
       _run = run ?? (processRunner == null ? _hyprctl : _hyprctlVia(processRunner)),
       _pid = processId ?? pid,
       _decode = decodeJson ?? jsonDecode,
       _restoreDelay = restoreDelay,
       // an injected runner (old or new) means a test: never the live Hyprland socket
       _useSocket = useSocket ?? (run == null && processRunner == null);

  final Future<void> Function(int x, int y) save;
  final Duration every;
  final Map<String, String> _env;
  final Future<ProcessResult> Function(List<String> args) _run;
  final int _pid;
  final Object? Function(String) _decode;
  final Duration _restoreDelay;
  final bool _useSocket;
  (int, int)? _saved;
  Timer? _timer;
  bool _started = false;
  bool _shown = true;
  bool _sampling = false; // one sample at a time (a slow query or save never overlaps the next)
  Future<void>? _inFlightSample;
  bool _disposed = false; // nothing is saved or moved after dispose

  bool get active =>
      _env['FLUTTER_TEST'] != 'true' && (_env['MAPRISMA_OFFSHOT'] ?? '').isEmpty && _hyprlandDesktop(_env);

  Future<String?> _ask(List<String> args) async {
    if (_useSocket) {
      final command = _hyprSocketCommand(args);
      final socketPath = command == null ? null : _hyprSocketPath(_env);
      if (command != null && socketPath != null) {
        final out = await _queryHyprSocket(socketPath, command);
        if (out != null) return out;
      }
    }
    try {
      final r = await _run(args).timeout(const Duration(seconds: 2));
      return r.exitCode == 0 ? r.stdout.toString() : null;
    } on Object {
      return null;
    }
  }

  void _startTimer() {
    if (_disposed || _timer != null) return;
    _timer = Timer.periodic(every, (_) {
      if (_shown) unawaited(sample());
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  /// Restores the saved position at startup and begins periodic sampling while shown.
  /// Idempotent: subsequent calls after the first do not create additional timers.
  void start() {
    if (!active || _disposed || _started) return;
    _started = true;
    unawaited(restore());
    if (_shown) _startTimer();
  }

  /// Cancels periodic sampling while hidden/paused/detached (doing a best-effort sample on the
  /// transition, which keeps the last sampled place when Hyprland has already unmapped the window),
  /// samples on inactive focus transitions while still mapped, and restarts sampling + restores
  /// when shown again.
  void lifecycle(AppLifecycleStateName state) {
    if (!active || _disposed) return;
    final shown =
        state != AppLifecycleStateName.hidden &&
        state != AppLifecycleStateName.paused &&
        state != AppLifecycleStateName.detached;
    if (!shown) {
      _stopTimer();
      if (_shown) unawaited(sample());
      _shown = false;
    } else if (!_shown) {
      _shown = true;
      unawaited(restore());
      if (_started) _startTimer();
    } else if (state == AppLifecycleStateName.inactive) {
      unawaited(sample());
    }
  }

  /// Samples the current floating position immediately while the window is still mapped
  /// (e.g. before hiding or closing); keeps the last sampled place if already unmapped.
  Future<void> flush() async {
    if (!active || _disposed) return;
    await (_inFlightSample ?? sample());
  }

  /// Samples the current floating position and saves it when changed.
  /// If the window is unlisted (unmapped), tiled, or fullscreen, keeps the last saved place.
  Future<void> sample() async {
    if (_sampling || _disposed) return;
    _sampling = true;
    final run = () async {
      try {
        final clients = await _ask(['-j', 'clients']);
        if (clients == null || _disposed) return;
        final info = _parseHyprClient(clients, _pid, _decode);
        final at = (info == null || info.notUsers) ? null : info.at;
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
        _inFlightSample = null;
      }
    }();
    _inFlightSample = run;
    await run;
  }

  /// Polls Hyprland's clients list until mapped (up to 3 s) and moves the window back to its saved position.
  Future<void> restore() async {
    final place = _saved;
    if (place == null) return;
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(_restoreDelay);
      if (_disposed) return;
      final clients = await _ask(['-j', 'clients']);
      if (clients == null || _disposed) return;
      final info = _parseHyprClient(clients, _pid, _decode);
      if (info == null) continue;
      if (info.notUsers) return;
      final size = info.size;
      if (info.at == place || size == null) return;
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

  void dispose() {
    _disposed = true;
    _stopTimer();
  }
}

/// Largest `hyprctl` / IPC socket answer read (`-j clients` lists every window with its title).
const _maxHyprctlBytes = 4 * 1024 * 1024;

final _safeHyprSig = RegExp(r'^[A-Za-z0-9._-]+$');
final _trailingSlashes = RegExp(r'/+$');

String? _hyprSocketCommand(List<String> args) {
  if (args.length == 2 && args[0] == '-j') {
    final cmd = args[1];
    if (cmd == 'clients' || cmd == 'monitors') return 'j/$cmd';
  }
  return null;
}

String? _hyprSocketPath(Map<String, String> env) {
  final runtimeDir = env['XDG_RUNTIME_DIR'] ?? '';
  final sig = env['HYPRLAND_INSTANCE_SIGNATURE'] ?? '';
  if (runtimeDir.isEmpty || !runtimeDir.startsWith('/') || runtimeDir.contains('\x00')) return null;
  if (sig.isEmpty || sig == '.' || sig == '..' || !_safeHyprSig.hasMatch(sig)) return null;
  final base = runtimeDir.replaceFirst(_trailingSlashes, '');
  if (base.isEmpty) return null;
  final path = '$base/hypr/$sig/.socket.sock';
  // Linux sockaddr_un.sun_path holds at most 108 bytes including the trailing NUL.
  if (utf8.encode(path).length >= 108) return null;
  return path;
}

/// Queries Hyprland's IPC request socket directly (bounded in bytes and time), returning `null` on
/// any error so callers fall back to `hyprctl`.
Future<String?> _queryHyprSocket(
  String socketPath,
  String command, {
  Duration timeout = const Duration(seconds: 2),
  int maxBytes = _maxHyprctlBytes,
}) async {
  Socket? socket;
  final deadline = Stopwatch()..start();
  Duration remaining() {
    final left = timeout - deadline.elapsed;
    return left.isNegative ? Duration.zero : left;
  }

  try {
    if (FileSystemEntity.typeSync(socketPath, followLinks: false) != FileSystemEntityType.unixDomainSock) {
      return null;
    }
    socket = await Socket.connect(
      InternetAddress(socketPath, type: InternetAddressType.unix),
      0,
      timeout: remaining(),
    );
    unawaited(socket.done.catchError((_) {}));
    socket.add(utf8.encode(command));
    await socket.flush().timeout(remaining());

    final bytes = BytesBuilder(copy: false);
    final done = Completer<bool>();
    late final StreamSubscription<List<int>> sub;
    sub = socket.listen(
      (chunk) {
        if (bytes.length + chunk.length > maxBytes) {
          unawaited(sub.cancel());
          if (!done.isCompleted) done.complete(false);
          return;
        }
        bytes.add(chunk);
      },
      onDone: () {
        if (!done.isCompleted) done.complete(true);
      },
      onError: (_) {
        if (!done.isCompleted) done.complete(false);
      },
      cancelOnError: true,
    );

    final ok = await done.future.timeout(
      remaining(),
      onTimeout: () {
        unawaited(sub.cancel());
        return false;
      },
    );
    if (!ok || bytes.isEmpty) return null;
    final text = utf8.decode(bytes.takeBytes(), allowMalformed: true);
    if (command.startsWith('j/')) {
      final trimmed = text.trimLeft();
      if (!trimmed.startsWith('[') && !trimmed.startsWith('{')) return null;
    }
    return text;
  } on Object {
    return null;
  } finally {
    socket?.destroy();
  }
}

/// `hyprctl [args]` bounded in bytes and time ([readBoundedText]: killed when a bound is hit, so
/// a stalled `hyprctl` never piles up behind periodic sampling), as a [ProcessResult].
/// `hyprctl [args]` through [runner] (same bounds as [_hyprctl]), as a [ProcessResult].
Future<ProcessResult> Function(List<String> args) _hyprctlVia(ProcessRunner runner) => (args) async {
  final out = await runner.run(['hyprctl', ...args], maxBytes: _maxHyprctlBytes, timeout: const Duration(seconds: 2));
  // not ok (not started, timed out, cut off or a failing code) is never exit code 0
  final code = out.ok ? 0 : (out.exitCode == null || out.exitCode == 0 ? 1 : out.exitCode!);
  return ProcessResult(0, code, out.ok ? out.stdout : '', out.stderr);
};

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
  @Deprecated('Pass processRunner (a ProcessRunner) instead.') Future<ProcessResult> Function()? clients,
  ProcessRunner? processRunner,
}) async {
  final env = environment ?? Platform.environment;
  if (!_hyprlandDesktop(env)) return false;
  final ask = clients ?? () => (processRunner == null ? _hyprctl : _hyprctlVia(processRunner))(['-j', 'clients']);
  try {
    final result = await ask().timeout(const Duration(seconds: 2));
    if (result.exitCode != 0) return false;
    return hyprNotUsers(result.stdout.toString(), processId ?? pid) ?? false;
  } on Object {
    return false;
  }
}

/// From `hyprctl -j clients`: whether [processId]'s window is tiled or fullscreen; `null` if unlisted.
bool? hyprNotUsers(String clientsJson, int processId) => _parseHyprClient(clientsJson, processId)?.notUsers;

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
