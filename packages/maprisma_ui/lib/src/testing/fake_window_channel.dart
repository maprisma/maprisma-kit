import 'package:flutter/services.dart';

import '../window/window_channel.dart';

/// An in-memory [WindowChannelApi] for tests: records every outgoing call in [calls],
/// answers `geometry` with [geometryAnswer] and `maximized` with [maximizedAnswer] (other
/// [invoke]s from [answers]), and pushes runner-to-Dart methods with [send].
final class FakeWindowChannel implements WindowChannelApi {
  FakeWindowChannel({this.geometryAnswer, this.maximizedAnswer = false, Map<String, Object?>? answers})
    : answers = answers ?? {};

  /// Every outgoing call, in order (`MethodCall(method, arguments)`).
  final List<MethodCall> calls = [];

  /// The answer to `geometry` (e.g. `{'width': 900, 'height': 700, 'free': true}`).
  Object? geometryAnswer;
  bool maximizedAnswer;

  /// Answers to other [invoke] calls by method name (missing: `null`).
  final Map<String, Object?> answers;

  Future<dynamic> Function(MethodCall call)? _handler;

  /// Whether a handler is registered.
  bool get hasHandler => _handler != null;

  /// The recorded method names.
  List<String> get methods => [for (final c in calls) c.method];

  /// The arguments of the recorded calls of [method].
  List<Object?> argumentsOf(String method) => [
    for (final c in calls)
      if (c.method == method) c.arguments,
  ];

  /// Forgets the recorded calls.
  void clear() => calls.clear();

  /// Sends [method] from "the runner" to the registered handler and returns its answer.
  /// Without a handler it throws [MissingPluginException], as the engine reports it.
  Future<Object?> send(String method, [Object? arguments]) async {
    final handler = _handler;
    if (handler == null) throw MissingPluginException('No handler for $method');
    return await handler(MethodCall(method, arguments));
  }

  @override
  void setHandler(Future<dynamic> Function(MethodCall call)? handler) => _handler = handler;

  @override
  Future<void> call(String method, [Object? args]) async => calls.add(MethodCall(method, args));

  @override
  Future<T?> invoke<T>(String method, [Object? args]) async {
    calls.add(MethodCall(method, args));
    final answer = switch (method) {
      'geometry' => geometryAnswer,
      'maximized' => maximizedAnswer,
      _ => answers[method],
    };
    return answer is T ? answer : null;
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

  @override
  Future<void> titlebar(bool dark, {String? background, String? foreground, String? border}) {
    if (background == null && foreground == null && border == null) return call('titlebar', dark);
    return setHeaderColors(dark: dark, background: background, foreground: foreground, border: border);
  }

  @override
  Future<void> setHeaderColors({
    required bool dark,
    String? background,
    String? foreground,
    String? border,
    String method = 'titlebar',
  }) => call(method, {'dark': dark, 'background': ?background, 'foreground': ?foreground, 'border': ?border});

  @override
  Future<Object?> geometry() => invoke<Object?>('geometry');

  @override
  Future<bool> maximized() async => (await invoke<bool>('maximized')) ?? false;
}
