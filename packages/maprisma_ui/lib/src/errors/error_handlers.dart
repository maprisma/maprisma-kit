import 'dart:ui' show ErrorCallback, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:maprisma_core_kit/errors.dart';

/// What [installMaprismaErrorHandlers] set up; [uninstall] puts the previous handlers back.
final class MaprismaErrorHandlers {
  MaprismaErrorHandlers._(this.log, this._previousFlutter, this._previousPlatform);

  /// Where errors are written (`$XDG_STATE_HOME/<appId>/errors.log`).
  final ErrorLog log;
  final FlutterExceptionHandler? _previousFlutter;
  final ErrorCallback? _previousPlatform;
  bool _installed = true;

  static MaprismaErrorHandlers? _current;

  /// The handlers installed last (null when none or uninstalled).
  static MaprismaErrorHandlers? get current => _current;

  /// Restores the handlers that were there before (only while these are still the current ones).
  void uninstall() {
    if (!_installed) return;
    _installed = false;
    FlutterError.onError = _previousFlutter;
    PlatformDispatcher.instance.onError = _previousPlatform;
    if (identical(_current, this)) _current = null;
  }
}

/// Catches what would otherwise only reach the terminal, and keeps it in the app's private
/// error log ([ErrorLog], `$XDG_STATE_HOME/<appId>/errors.log`, 0600, rotated at 256 KB):
///
/// - `FlutterError.onError` (build/layout/paint/gesture errors): logged, then handed to the
///   handler that was there before (Flutter's default presents it: the full report in debug,
///   one line in release), so nothing changes on screen or in the terminal;
/// - `PlatformDispatcher.instance.onError` (uncaught async errors): logged, in debug mode also
///   printed with its stack (`debugPrint`), then the previous handler (if any) runs; returns
///   `true` (handled), so the app keeps running.
///
/// No `runZonedGuarded` (it would put `runApp` in another zone than the binding). Call it right
/// after `WidgetsFlutterBinding.ensureInitialized()`. Calling it again replaces the earlier
/// installation. [log] replaces the default log (tests).
MaprismaErrorHandlers installMaprismaErrorHandlers({
  required String appId,
  ErrorLog? log,
  Map<String, String>? environment,
}) {
  MaprismaErrorHandlers._current?.uninstall();
  final errors = log ?? ErrorLog.forApp(appId, environment: environment);
  final previousFlutter = FlutterError.onError;
  final previousPlatform = PlatformDispatcher.instance.onError;
  FlutterError.onError = (details) {
    errors.write(details.exception, details.stack, context: _context(details));
    (previousFlutter ?? FlutterError.presentError)(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    errors.write(error, stack);
    if (kDebugMode) {
      debugPrint('Uncaught error: $error');
      debugPrint('$stack');
    }
    previousPlatform?.call(error, stack);
    return true;
  };
  return MaprismaErrorHandlers._current = MaprismaErrorHandlers._(errors, previousFlutter, previousPlatform);
}

String? _context(FlutterErrorDetails details) {
  try {
    final context = details.context?.toString();
    final library = details.library;
    if (context == null || context.isEmpty) return library;
    return library == null ? context : '$library: $context';
  } on Object {
    return null;
  }
}
