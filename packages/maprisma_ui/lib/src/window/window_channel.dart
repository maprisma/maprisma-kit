import 'package:flutter/services.dart';

/// Formats [color] as `#rrggbb` (alpha dropped) for the Linux GTK runner's header bar.
String colorToHex(Color color) => '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';

/// Parameterized wrapper around a Maprisma Linux runner [MethodChannel]
/// (e.g. `WindowChannel('maprisma-my-apps/window')`).
///
/// All outgoing calls silently ignore [MissingPluginException] and [PlatformException]
/// so widget tests and non-runner environments stay clean.
final class WindowChannel {
  WindowChannel(String channelName) : channel = MethodChannel(channelName);

  final MethodChannel channel;

  /// Registers a handler for runner-to-Dart method calls (`open`, `shown`, `focus`, `blur`, `closing`, etc.).
  void setHandler(Future<dynamic> Function(MethodCall call)? handler) => channel.setMethodCallHandler(handler);

  /// Invokes [method] without expecting a return value.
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
  Future<T?> invoke<T>(String method, [Object? args]) async {
    try {
      return await channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<void> close() => call('close');
  Future<void> hide() => call('hide');
  Future<void> quit() => call('quit');
  Future<void> present() => call('present');
  Future<void> ready() => call('ready');
  Future<void> resize(int width, int height) => call('size', [width, height]);
  Future<void> maximize(bool on) => call('maximize', on);
  Future<void> title(String text) => call('title', text);
  Future<void> busy(bool value) => call('busy', value);
  Future<void> keep(bool value) => call('keep', value);
  Future<void> guard(bool value) => call('guard', value);

  /// Updates the native titlebar dark/light mode and optional GTK header bar colors (`#rrggbb`).
  ///
  /// When [background], [foreground], and [border] are all `null`, sends the boolean [dark]
  /// directly (matching runners that accept `titlebar(bool)`); when any color is supplied,
  /// sends a map `{'dark': dark, ...}`.
  Future<void> titlebar(bool dark, {String? background, String? foreground, String? border}) {
    if (background == null && foreground == null && border == null) {
      return call('titlebar', dark);
    }
    return setHeaderColors(dark: dark, background: background, foreground: foreground, border: border);
  }

  /// Sends `{dark, background?, foreground?, border?}` to the runner (defaults to `'titlebar'`,
  /// or `'setHeaderColors'` for runners using that method name).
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
  Future<Object?> geometry() => invoke<Object?>('geometry');

  /// Returns whether the native window is currently maximized.
  Future<bool> maximized() async => (await invoke<bool>('maximized')) ?? false;
}
