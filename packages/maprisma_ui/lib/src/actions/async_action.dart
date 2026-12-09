import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:maprisma_core_kit/errors.dart';

/// Called with the error and its one-sentence text ([describeError] in the action's language).
typedef ActionErrorHandler = void Function(Object error, String message);

/// A button's async work, guarded against double clicks: while one [run] is busy, further
/// [run]s are ignored; [busy] is reset in `finally` (also after an error). After [dispose]
/// nothing is notified and [onError] is not called (the page may be gone).
///
/// Errors go to [onError] with [describeError]'s text in [language] (or [fmt]'s); without an
/// [onError] they are rethrown from [run] (so they reach the app's error handlers).
class AsyncAction {
  AsyncAction({this.onError, String Function()? language, this.fmt}) : _language = language;

  ActionErrorHandler? onError;
  final String Function()? _language;
  final MessageFormatter? fmt;
  final ValueNotifier<bool> _busy = ValueNotifier(false);
  bool _disposed = false;

  /// Whether a [run] is in progress (for a spinner or a disabled button).
  ValueListenable<bool> get busy => _busy;

  /// Shorthand for `busy.value`.
  bool get running => _busy.value;

  /// `false` after [dispose]: a caller checks it after an `await` like a State's `mounted`.
  bool get mounted => !_disposed;

  /// Runs [work] unless a run is already busy or the action is disposed. Returns `true` when
  /// [work] ran and completed, `false` when it was ignored or failed (failure → [onError]).
  Future<bool> run(FutureOr<void> Function() work) async {
    if (_disposed || _busy.value) return false;
    _busy.value = true;
    try {
      await work();
      return true;
    } on Object catch (error) {
      final report = onError;
      if (report == null) rethrow;
      if (!_disposed) {
        report(error, describeError(error, language: _language?.call() ?? 'en', fmt: fmt));
      }
      return false;
    } finally {
      if (!_disposed) _busy.value = false;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _busy.dispose();
  }
}

/// Builds a control from an [AsyncAction]'s state: [builder] gets `busy` and `run`, so every
/// call site keeps its own button (FilledButton, tonal, TextButton, TextButton.icon …):
///
/// ```dart
/// AsyncActionBuilder(
///   action: _start,
///   builder: (context, busy, run) => FilledButton(
///     onPressed: busy ? null : () => run(_startSession),
///     child: Text(tr('Start')),
///   ),
/// )
/// ```
class AsyncActionBuilder extends StatelessWidget {
  const AsyncActionBuilder({super.key, required this.action, required this.builder});

  final AsyncAction action;
  final Widget Function(BuildContext context, bool busy, void Function(FutureOr<void> Function() work) run) builder;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: action.busy,
    builder: (context, busy, _) => builder(context, busy, (work) => unawaited(action.run(work))),
  );
}

/// A plain callback for [work] that ignores calls while the previous one is still running and
/// reports errors to [onError] ([describeError] text in [language]); without [onError] errors
/// go on to the zone (the app's error handlers). For menu items, shortcuts and other places
/// without a busy look.
VoidCallback guarded(
  FutureOr<void> Function() work, {
  ActionErrorHandler? onError,
  String Function()? language,
  MessageFormatter? fmt,
}) {
  var running = false;
  return () {
    if (running) return;
    running = true;
    Future<void> go() async {
      try {
        await work();
      } on Object catch (error) {
        if (onError == null) rethrow;
        onError(error, describeError(error, language: language?.call() ?? 'en', fmt: fmt));
      } finally {
        running = false;
      }
    }

    unawaited(go());
  };
}
