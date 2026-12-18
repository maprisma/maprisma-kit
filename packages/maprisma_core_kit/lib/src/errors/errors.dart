/// Shared error types and user-facing error descriptions in the 8 Maprisma languages.
library;

import 'dart:async';
import 'dart:io';

import '../files/paths.dart' show userHome;

import '../net/http.dart' show FetchError;
import 'error_strings.dart';

/// Formats a message template containing `{0}`, `{1}`, ... placeholders (e.g. an app's `i18n.trf`).
typedef MessageFormatter = String Function(String template, List<Object?> values);

/// What [describeError] needs from an app's own error type: a stable [code] and, when there is
/// one, a text for people ([userMessage]). Existing error classes (e.g. a `ServiceError extends
/// StateError` with `code` + `reason`) can implement it without changing their type or fields.
abstract interface class MaprismaErrorLike {
  /// Stable, machine-readable reason (`not_found`, `request_too_large`, ...).
  String get code;

  /// A text for people, or `null` when there is only [code].
  String? get userMessage;
}

/// An error of new Maprisma code: a stable [code], a [message] for people, the [cause] (another
/// error, if any) and free-form [details] (never shown, for logs and tests).
class MaprismaError implements Exception, MaprismaErrorLike {
  const MaprismaError(this.code, this.message, {this.cause, this.details});

  @override
  final String code;
  final String message;
  final Object? cause;
  final Map<String, Object?>? details;

  @override
  String? get userMessage => message;

  @override
  String toString() => message.isEmpty ? 'MaprismaError($code)' : message;
}

const _eNoent = 2;
const _ePerm = 1;
const _eAcces = 13;
const _eExist = 17;
const _eNospc = 28;
const _eRofs = 30;
const _eDquot = 122;

/// One short, translated sentence for people about [error] (for a snack bar, a dialog or a
/// status line). Texts come from the kit's own catalog for [language] (`en`, `de`, `fr`, `es`,
/// `it`, `pt`, `nl`, `pl`; anything else is English). When [fmt] is given it formats the
/// English template instead (e.g. an app's own `i18n.trf`).
///
/// Understood: [FileSystemException] (not found, permission, disk full, read-only, exists),
/// [ProcessException] (program missing / could not start), [SocketException],
/// [HandshakeException], [HttpException], [OSError], [FetchError] (its message, already for
/// people), [TimeoutException], [FormatException], [MaprismaErrorLike] ([MaprismaError] and
/// apps' own error types). Anything else gives its `toString()` without a leading
/// `Exception: `.
String describeError(Object error, {String language = 'en', MessageFormatter? fmt}) {
  String say(String template, [List<Object?> values = const []]) =>
      fmt != null ? fmt(template, values) : errorText(language, template, values);

  switch (error) {
    case MaprismaErrorLike(:final userMessage?) when userMessage.trim().isNotEmpty:
      return userMessage;
    case MaprismaErrorLike(:final code):
      return say('Something went wrong ({0}).', [code]);
    case FetchError(:final message):
      return message;
    case FileSystemException(:final path, :final osError, :final message):
      final where = _shortPath(path);
      final code = osError?.errorCode;
      final detail = osError != null && osError.message.isNotEmpty ? osError.message : message;
      if (code == _eNoent) return say('Not found: {0}', [where ?? detail]);
      if (code == _eAcces || code == _ePerm) return say('Permission denied: {0}', [where ?? detail]);
      if (code == _eNospc || code == _eDquot) return say('The disk is full.');
      if (code == _eRofs) return say('The disk is read-only: {0}', [where ?? detail]);
      if (code == _eExist) return say('Already exists: {0}', [where ?? detail]);
      return where == null || detail.isEmpty
          ? say('File error: {0}', [detail.isEmpty ? (where ?? '') : detail])
          : say('File error: {0} ({1})', [detail, where]);
    case ProcessException(:final executable, :final errorCode, :final message):
      if (errorCode == _eNoent) return say('Program not found: {0}', [executable]);
      return say('Could not start {0}: {1}', [executable, message]);
    case SocketException(:final osError, :final message):
      return say('No connection: {0}', [osError?.message.isNotEmpty == true ? osError!.message : message]);
    case HandshakeException(:final message):
      return say('Secure connection failed: {0}', [message]);
    case HttpException(:final message):
      return say('Network error: {0}', [message]);
    case OSError(:final message, :final errorCode):
      return say('System error: {0}', [message.isEmpty ? '$errorCode' : message]);
    case TimeoutException():
      return say('This took too long and was stopped.');
    case FormatException(:final message):
      return say('Unreadable data: {0}', [message]);
  }
  final text = '$error';
  return text.startsWith('Exception: ') ? text.substring('Exception: '.length) : text;
}

/// [path] with `$HOME` / `%USERPROFILE%` shortened to `~` (null when empty).
String? _shortPath(String? path) {
  if (path == null || path.isEmpty) return null;
  final e = Platform.environment;
  final hasHome = (e['HOME'] ?? '').isNotEmpty ||
      (e['USERPROFILE'] ?? '').isNotEmpty ||
      (e['HOMEDRIVE'] ?? '').isNotEmpty ||
      (e['HOMEPATH'] ?? '').isNotEmpty;
  if (!hasHome) return path;
  final home = userHome(e);
  if (home.length > 1 && (path == home || path.startsWith('$home/') || path.startsWith('$home\\'))) {
    return '~${path.substring(home.length)}';
  }
  return path;
}
