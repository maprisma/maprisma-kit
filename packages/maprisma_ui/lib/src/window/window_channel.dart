import 'package:flutter/services.dart';

/// Formats [color] as `#rrggbb` (alpha dropped) for the Linux GTK runner's header bar.
String colorToHex(Color color) => '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';

/// What a Maprisma app needs of its Linux runner's window channel: implemented by
/// [WindowChannel] (the real `MethodChannel`) and by `FakeWindowChannel`
/// (`package:maprisma_ui/testing.dart`, in memory for tests). [AppWindowEvents] and the
/// window controllers (`WindowSizeController`, `TitlebarSync`, …) take this interface.
///
/// Outgoing calls never throw for a missing runner ([call] returns, [invoke] returns `null`).
abstract interface class WindowChannelApi {
  /// Registers the one handler for runner-to-Dart method calls (`null` removes it).
  void setHandler(Future<dynamic> Function(MethodCall call)? handler);

  /// Invokes [method] without expecting a return value.
  Future<void> call(String method, [Object? args]);

  /// Invokes [method] and returns its typed result, or `null` when unavailable.
  Future<T?> invoke<T>(String method, [Object? args]);

  Future<void> close();
  Future<void> hide();
  Future<void> quit();
  Future<void> present();
  Future<void> ready();
  Future<void> resize(int width, int height);
  Future<void> maximize(bool on);
  Future<void> title(String text);
  Future<void> busy(bool value);
  Future<void> keep(bool value);
  Future<void> guard(bool value);

  /// `titlebar(bool)` without colours, `titlebar({dark, background?, foreground?, border?})` with any.
  Future<void> titlebar(bool dark, {String? background, String? foreground, String? border});

  /// Sends `{dark, background?, foreground?, border?}` with [method] (default `'titlebar'`).
  Future<void> setHeaderColors({
    required bool dark,
    String? background,
    String? foreground,
    String? border,
    String method = 'titlebar',
  });

  /// `{width, height, free}` from the runner, or `null` without one.
  Future<Object?> geometry();

  /// Whether the native window is maximized (`false` without a runner).
  Future<bool> maximized();
}

/// Parameterized wrapper around a Maprisma Linux runner [MethodChannel]
/// (e.g. `WindowChannel('maprisma-my-apps/window')`).
///
/// All outgoing calls silently ignore [MissingPluginException] and [PlatformException]
/// so widget tests and non-runner environments stay clean.
final class WindowChannel implements WindowChannelApi {
  WindowChannel(String channelName) : channel = MethodChannel(channelName);

  final MethodChannel channel;

  /// Registers a handler for runner-to-Dart method calls (`open`, `shown`, `focus`, `blur`, `closing`, etc.).
  @override
  void setHandler(Future<dynamic> Function(MethodCall call)? handler) => channel.setMethodCallHandler(handler);

  /// Invokes [method] without expecting a return value.
  @override
  Future<void> call(String method, [Object? args]) async {
    try {
      await channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // headless / widget tests
    } on PlatformException {
      // ignore
    }
  }

  /// Invokes [method] and returns its typed result, or `null` when unavailable.
  @override
  Future<T?> invoke<T>(String method, [Object? args]) async {
    try {
      return await channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> close() => call('close');
  @override
  Future<void> hide() => call('hide');
  @override
  Future<void> quit() => call('quit');
  @override
  Future<void> present() => call('present');
  @override
  Future<void> ready() => call('ready');
  @override
  Future<void> resize(int width, int height) => call('size', [width, height]);
  @override
  Future<void> maximize(bool on) => call('maximize', on);
  @override
  Future<void> title(String text) => call('title', text);
  @override
  Future<void> busy(bool value) => call('busy', value);
  @override
  Future<void> keep(bool value) => call('keep', value);
  @override
  Future<void> guard(bool value) => call('guard', value);

  /// Updates the native titlebar dark/light mode and optional GTK header bar colors (`#rrggbb`).
  ///
  /// When [background], [foreground], and [border] are all `null`, sends the boolean [dark]
  /// directly (matching runners that accept `titlebar(bool)`); when any color is supplied,
  /// sends a map `{'dark': dark, ...}`.
  @override
  Future<void> titlebar(bool dark, {String? background, String? foreground, String? border}) {
    if (background == null && foreground == null && border == null) {
      return call('titlebar', dark);
    }
    return setHeaderColors(dark: dark, background: background, foreground: foreground, border: border);
  }

  /// Sends `{dark, background?, foreground?, border?}` to the runner (defaults to `'titlebar'`,
  /// or `'setHeaderColors'` for runners using that method name).
  @override
  Future<void> setHeaderColors({
    required bool dark,
    String? background,
    String? foreground,
    String? border,
    String method = 'titlebar',
  }) => call(method, {
    'dark': dark,
    'background': ?background,
    'foreground': ?foreground,
    'border': ?border,
  });

  /// Returns `{width, height, free}` from the GTK runner, or `null` in tests.
  @override
  Future<Object?> geometry() => invoke<Object?>('geometry');

  /// Returns whether the native window is currently maximized.
  @override
  Future<bool> maximized() async => (await invoke<bool>('maximized')) ?? false;
}
