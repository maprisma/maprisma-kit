import 'dart:async';

import 'package:flutter/services.dart';

import 'window_channel.dart';

/// Something dropped onto the window (runner method `drop`, `{type, data}`): image bytes
/// (a picture from a browser) or a `text/uri-list` (files from the file manager, a link).
final class WindowDrop {
  const WindowDrop(this.type, this.data);
  final String type;
  final Uint8List data;
  bool get isUriList => type == 'text/uri-list';
}

/// The runner-to-Dart side of a Maprisma app's window channel, as one handler.
///
/// It owns the channel's single method-call handler ([WindowChannelApi.setHandler]); create
/// one per window channel and [dispose] it with the app.
///
/// Fire-and-forget calls from the runner become broadcast streams (delivered synchronously,
/// as the apps' old callbacks were): [open] (`open`, the second start's words), [shown],
/// [hidden], [focus], [blur] (also as [focusChanges]), [closing], [dragMotion] (`[x, y]`),
/// [dragLeave] and [drop] (`{type, data}`). Their answer to the runner is `null`.
///
/// Calls the runner answers or waits for are callbacks:
/// - `busy` → [onBusy] (`false` when unset: "nothing runs that --toggle would stop");
/// - `close-request` (the close button while the guard is on) → awaits [onCloseRequest];
///   unset: the window closes as without the guard ([WindowChannelApi.close]);
/// - `quit-request` → awaits [onQuitRequest] (if set), then ALWAYS sends `quit-now`, also
///   when it is unset or throws (the runner otherwise waits for its own grace time);
/// - any other method → [onOther] (its result is the answer); unset: [MissingPluginException],
///   which the runner sees as "not implemented". Unknown methods are never swallowed.
final class AppWindowEvents {
  AppWindowEvents(
    this.window, {
    this.onBusy,
    this.onCloseRequest,
    this.onQuitRequest,
    this.onOther,
  }) {
    _owner[window] = this;
    window.setHandler(handle);
  }

  /// Which events object set [window]'s handler last (a newer one replaces an older one, e.g.
  /// a widget test pumping a new app before the old state is disposed).
  static final _owner = Expando<AppWindowEvents>('AppWindowEvents');

  final WindowChannelApi window;

  /// The runner asks whether work runs (`busy`, e.g. `--toggle` on a shown window): `true`
  /// hides the window instead of closing it.
  FutureOr<bool> Function()? onBusy;

  /// The close button while the guard is on (`close-request`): save what waits, then close.
  Future<void> Function()? onCloseRequest;

  /// The app is about to end (`quit-request`): flush what waits; `quit-now` follows.
  FutureOr<void> Function()? onQuitRequest;

  /// App-specific runner methods (mail `check`, radio `control`, …).
  FutureOr<Object?> Function(MethodCall call)? onOther;

  final _open = StreamController<List<String>>.broadcast(sync: true);
  final _shown = StreamController<void>.broadcast(sync: true);
  final _hidden = StreamController<void>.broadcast(sync: true);
  final _focus = StreamController<void>.broadcast(sync: true);
  final _blur = StreamController<void>.broadcast(sync: true);
  final _focusChanges = StreamController<bool>.broadcast(sync: true);
  final _closing = StreamController<void>.broadcast(sync: true);
  final _dragMotion = StreamController<Offset>.broadcast(sync: true);
  final _dragLeave = StreamController<void>.broadcast(sync: true);
  final _drop = StreamController<WindowDrop>.broadcast(sync: true);
  bool _disposed = false;

  /// A second start's words (`open`, a list of strings).
  Stream<List<String>> get open => _open.stream;
  Stream<void> get shown => _shown.stream;
  Stream<void> get hidden => _hidden.stream;
  Stream<void> get focus => _focus.stream;
  Stream<void> get blur => _blur.stream;

  /// `true` on `focus`, `false` on `blur`.
  Stream<bool> get focusChanges => _focusChanges.stream;

  /// The app is about to quit (closed, Esc, `--toggle` while shown): stop what runs.
  Stream<void> get closing => _closing.stream;

  /// The pointer position while something is dragged over the window.
  Stream<Offset> get dragMotion => _dragMotion.stream;

  /// The drag left the window.
  Stream<void> get dragLeave => _dragLeave.stream;
  Stream<WindowDrop> get drop => _drop.stream;

  /// The channel handler (public for tests that call it directly).
  Future<Object?> handle(MethodCall call) async {
    if (_disposed) throw MissingPluginException('AppWindowEvents disposed');
    final args = call.arguments;
    switch (call.method) {
      case 'open':
        if (args is List) _open.add([for (final w in args) '$w']);
      case 'shown':
        _shown.add(null);
      case 'hidden':
        _hidden.add(null);
      case 'focus':
        _focus.add(null);
        // a sync listener may have disposed this meanwhile
        if (!_disposed) _focusChanges.add(true);
      case 'blur':
        _blur.add(null);
        if (!_disposed) _focusChanges.add(false);
      case 'closing':
        _closing.add(null);
      case 'dragMotion':
        if (args is List && args.length >= 2 && args[0] is num && args[1] is num) {
          _dragMotion.add(Offset((args[0] as num).toDouble(), (args[1] as num).toDouble()));
        }
      case 'dragLeave':
        _dragLeave.add(null);
      case 'drop':
        if (args is Map && args['type'] is String && args['data'] is Uint8List) {
          _drop.add(WindowDrop(args['type'] as String, args['data'] as Uint8List));
        }
      case 'busy':
        return await onBusy?.call() ?? false;
      case 'close-request':
        final handler = onCloseRequest;
        if (handler == null) {
          await window.close();
        } else {
          await handler();
        }
      case 'quit-request':
        try {
          await onQuitRequest?.call();
        } finally {
          await window.call('quit-now');
        }
      default:
        final other = onOther;
        if (other == null) throw MissingPluginException('No handler for ${call.method}');
        return await other(call);
    }
    return null;
  }

  /// Closes the streams (in a microtask) and removes the channel handler, unless a newer [AppWindowEvents]
  /// on the same [window] has replaced it meanwhile.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (identical(_owner[window], this)) {
      _owner[window] = null;
      window.setHandler(null);
    }
    // closed in a microtask: dispose() may run inside a listener of one of these (synchronous)
    // streams, and a broadcast controller cannot close while it fires
    scheduleMicrotask(() {
      for (final c in [_open, _shown, _hidden, _focus, _blur, _focusChanges, _closing, _dragMotion, _dragLeave, _drop]) {
        unawaited(c.close());
      }
    });
  }
}
