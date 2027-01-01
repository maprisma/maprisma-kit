import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:maprisma_core_kit/process.dart' show ProcessRunner;

import '../window_style/window_style.dart';
import 'window_channel.dart';
import 'window_size.dart';

/// Reads one setting (the app's settings store, a cached map, …).
typedef WindowSettingRead = Object? Function(String key);

/// Writes one setting; may be synchronous or asynchronous. A throw means "not saved".
typedef WindowSettingWrite = FutureOr<void> Function(String key, Object? value);

class _Observer with WidgetsBindingObserver {
  _Observer({this.metrics, this.brightness, this.lifecycle});
  final VoidCallback? metrics;
  final VoidCallback? brightness;
  final void Function(AppLifecycleState state)? lifecycle;

  @override
  void didChangeMetrics() => metrics?.call();

  @override
  void didChangePlatformBrightness() => brightness?.call();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => lifecycle?.call(state);
}

/// The window opens at the size the user left it, and each user resize is saved (rule 5a):
/// a [WindowSizeKeeper] over [window]'s `geometry`, fed by `didChangeMetrics` once [start]ed,
/// saving `[width, height]` under [key] through [write].
///
/// Call [restore] before `runApp` (the runner keeps the size within the screen) and [flush]
/// when the window closes (a resize right before closing is saved first).
///
/// [environment] (default: the process's) decides the desktop for the default checks: Maprisma
/// Tiling on KDE ([tilingAppId], its `kwinrc` under the environment's `XDG_CONFIG_HOME`) and
/// Hyprland's tiled/fullscreen windows (`hyprctl -j clients` through [processRunner], for this
/// [processId]). [tiled] and [notUsers] replace those checks.
final class WindowSizeController {
  WindowSizeController({
    required this.window,
    required WindowSettingRead read,
    required WindowSettingWrite write,
    this.key = 'window_size',
    String? tilingAppId,
    bool Function()? tiled,
    Future<bool> Function()? notUsers,
    Map<String, String>? environment,
    ProcessRunner? processRunner,
    int? processId,
    Duration delay = const Duration(milliseconds: 500),
  }) : keeper = WindowSizeKeeper(
         saved: parseWindowSize(read(key)),
         geometry: window.geometry,
         save: (w, h) async => write(key, [w, h]),
         // Maprisma Tiling on KDE sizes the window without GTK knowing
         tiled: tiled ?? (tilingAppId == null ? null : () => tiledByMaprismaTiling(tilingAppId, environment: environment)),
         notUsers:
             notUsers ??
             (environment == null && processRunner == null && processId == null
                 ? hyprlandSizeNotUsers
                 : () => hyprlandSizeNotUsers(environment: environment, processRunner: processRunner, processId: processId)),
         delay: delay,
       );

  final WindowChannelApi window;

  /// The settings key (`window_size`; Maprisma Theme uses `size`).
  final String key;
  final WindowSizeKeeper keeper;
  _Observer? _observer;
  bool _disposed = false;

  /// Resizes [window] to the saved [value] (`[w, h]`) if it is a usable size.
  static Future<void> restore(WindowChannelApi window, Object? value) async {
    final size = parseWindowSize(value);
    if (size != null) await window.resize(size.$1, size.$2);
  }

  /// Whether it follows `didChangeMetrics` (between [start] and [dispose]).
  @visibleForTesting
  bool get isObserving => _observer != null;

  /// Follows `didChangeMetrics` (idempotent; nothing after [dispose]).
  void start() {
    if (_disposed || _observer != null) return;
    WidgetsBinding.instance.addObserver(_observer = _Observer(metrics: resized));
  }

  /// A resize happened (called by the observer; public for apps that forward metrics themselves).
  void resized() {
    if (!_disposed) keeper.resized();
  }

  /// Saves a pending resize now.
  Future<void> flush() => keeper.flush();

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final o = _observer;
    _observer = null;
    if (o != null) WidgetsBinding.instance.removeObserver(o);
    keeper.dispose();
  }
}

/// Builds the [WindowPlaceKeeper] of a [WindowPlaceController] (tests inject an environment
/// and a process runner).
typedef WindowPlaceKeeperFactory =
    WindowPlaceKeeper Function({required (int, int)? saved, required Future<void> Function(int x, int y) save});

/// Hyprland: the window's place, kept under [key] (`[x, y]`) and put back each time it shows
/// (a [WindowPlaceKeeper] fed by the app lifecycle once [start]ed). Inactive elsewhere and
/// under `FLUTTER_TEST`. [environment], [processRunner] and [processId] go to the default
/// keeper (a [processRunner] also means `hyprctl` instead of Hyprland's socket); [keeper]
/// replaces it.
final class WindowPlaceController {
  WindowPlaceController({
    required WindowSettingRead read,
    required WindowSettingWrite write,
    this.key = 'window_position',
    Map<String, String>? environment,
    ProcessRunner? processRunner,
    int? processId,
    WindowPlaceKeeperFactory? keeper,
  }) : keeper =
           (keeper ??
           ({required (int, int)? saved, required Future<void> Function(int x, int y) save}) => WindowPlaceKeeper(
             saved: saved,
             save: save,
             environment: environment,
             processRunner: processRunner,
             processId: processId,
           ))(
             saved: parseWindowPosition(read(key)),
             save: (x, y) async => write(key, [x, y]),
           );

  final String key;
  final WindowPlaceKeeper keeper;
  _Observer? _observer;
  bool _disposed = false;

  /// Whether it follows the app lifecycle (between [start] and [dispose]).
  @visibleForTesting
  bool get isObserving => _observer != null;

  /// Restores the saved place and starts sampling; follows the app lifecycle (idempotent;
  /// nothing after [dispose]).
  void start() {
    if (_disposed) return;
    keeper.start();
    if (_observer != null) return;
    WidgetsBinding.instance.addObserver(_observer = _Observer(lifecycle: lifecycle));
  }

  /// A lifecycle change (called by the observer).
  void lifecycle(AppLifecycleState state) {
    if (!_disposed) keeper.lifecycle(state.toLifecycleStateName());
  }

  /// Samples the place now (before hiding or closing).
  Future<void> flush() => keeper.flush();

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final o = _observer;
    _observer = null;
    if (o != null) WidgetsBinding.instance.removeObserver(o);
    keeper.dispose();
  }
}

/// The desktop's look (colours, fonts, corners) read again while the app runs: every [every]
/// (null: only on a light/dark change and when the window is resumed), on a platform
/// brightness change, and on `resumed` unless a read started less than [cooling] ago.
/// [onChanged] gets a look that differs (as JSON) from the current one; a failed read keeps
/// the old look. With [every] set it also owns a [WindowStyleWatcher] ([windowStyle],
/// Maprisma Settings › App windows), unless [watchWindowStyle] is false.
final class LookRefresher {
  LookRefresher({
    required this.read,
    required Map<String, dynamic> initial,
    required this.onChanged,
    this.every,
    this.cooling = const Duration(seconds: 2),
    this.watchWindowStyle = true,
    WindowStyleWatcher Function()? createWindowStyle,
  }) : _look = initial,
       _createWindowStyle = createWindowStyle ?? WindowStyleWatcher.new;

  final Future<Map<String, dynamic>> Function() read;
  final void Function(Map<String, dynamic> look) onChanged;
  final Duration? every;
  final Duration cooling;
  final bool watchWindowStyle;
  final WindowStyleWatcher Function() _createWindowStyle;

  Map<String, dynamic> _look;
  Timer? _timer, _cooling;
  WindowStyleWatcher? _windowStyle;
  _Observer? _observer;
  bool _disposed = false;

  /// The current look.
  Map<String, dynamic> get look => _look;

  /// The App windows alpha (null without [every] or with [watchWindowStyle] false).
  WindowStyleWatcher? get windowStyle => _windowStyle;

  /// Whether a read started less than [cooling] ago.
  bool get isCooling => _cooling?.isActive == true;

  /// Starts the timer, the window style watcher and the observer (idempotent).
  void start() {
    if (_disposed || _observer != null) return;
    WidgetsBinding.instance.addObserver(_observer = _Observer(brightness: _brightness, lifecycle: lifecycle));
    if (every case final e?) {
      _timer = Timer.periodic(e, (_) => unawaited(reload()));
      if (watchWindowStyle) _windowStyle = _createWindowStyle();
    }
  }

  void _brightness() => unawaited(reload());

  /// A lifecycle change: `resumed` reads the look again unless it was just read.
  void lifecycle(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _cooling?.isActive != true) unawaited(reload());
  }

  /// Reads the look now.
  Future<void> reload() async {
    if (_disposed) return;
    _cooling?.cancel();
    _cooling = Timer(cooling, () {});
    try {
      final fresh = await read();
      if (_disposed || jsonEncode(fresh) == jsonEncode(_look)) return;
      _look = fresh;
      onChanged(fresh);
    } on Object {
      // the old look stays
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final o = _observer;
    _observer = null;
    if (o != null) WidgetsBinding.instance.removeObserver(o);
    _timer?.cancel();
    _windowStyle?.dispose();
    _cooling?.cancel();
  }
}

/// The runner's title bar follows the app's theme: `titlebar(dark)` or, with [colors], the
/// GTK header bar in the theme's `surface` / `onSurface` / `outlineVariant` (`#rrggbb`).
final class TitlebarSync {
  TitlebarSync({
    required this.window,
    required this.theme,
    this.colors = false,
    Brightness Function()? platformBrightness,
  }) : _platform = platformBrightness ?? (() => WidgetsBinding.instance.platformDispatcher.platformBrightness);

  final WindowChannelApi window;

  /// The app's theme for the platform brightness.
  final ThemeData Function(Brightness platform) theme;
  final bool colors;
  final Brightness Function() _platform;

  /// Sends the current theme's title bar to the runner.
  Future<void> sync() {
    final t = theme(_platform());
    final dark = t.brightness == Brightness.dark;
    if (!colors) return window.titlebar(dark);
    final s = t.colorScheme;
    return window.titlebar(
      dark,
      background: colorToHex(s.surface),
      foreground: colorToHex(s.onSurface),
      border: colorToHex(s.outlineVariant),
    );
  }
}
