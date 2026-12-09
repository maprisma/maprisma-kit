import 'dart:convert';

import '../clock/clock.dart';
import '../files/paths.dart' show xdgStateHome;
import '../files/private_files.dart' show PrivateFolder, fileOwnerUid;

/// An app's private error log: `$XDG_STATE_HOME/<appId>/errors.log` (folder `0700`, file `0600`,
/// written through [PrivateFolder]: never through a symlink, only a file of this account).
///
/// Each entry is the time (UTC), the error's type, its text and the stack. Error texts can hold
/// paths, URLs or account names, so the file stays private: nothing uploads or shows it.
/// When the next entry would take the file over [maxBytes] it becomes `errors.log.1` (an older
/// `.1` is replaced). An error while writing is dropped, and so is an entry that arrives while
/// another one is being written (an error inside the logger cannot loop).
final class ErrorLog {
  ErrorLog(this.folder, {this.maxBytes = defaultMaxBytes, Clock? clock}) : _clock = clock ?? systemClock;

  /// The log of [appId] under `$XDG_STATE_HOME` (from [environment], else the process's).
  factory ErrorLog.forApp(String appId, {Map<String, String>? environment, int maxBytes = defaultMaxBytes, Clock? clock}) {
    if (appId.isEmpty || appId == '.' || appId == '..' || appId.contains('/') || appId.contains('\x00')) {
      throw ArgumentError.value(appId, 'appId', 'not a plain folder name');
    }
    return ErrorLog('${xdgStateHome(environment)}/$appId', maxBytes: maxBytes, clock: clock);
  }

  /// Rotation size: 256 KB.
  static const defaultMaxBytes = 256 * 1024;

  /// Longest single entry; a longer one is cut (keeps one runaway message from filling the log).
  static const maxEntryBytes = 32 * 1024;

  static const fileName = 'errors.log';
  static const oldFileName = 'errors.log.1';

  final String folder;
  final int maxBytes;
  final Clock _clock;
  bool _writing = false;

  /// Whether an entry is being written right now (a nested [write] is dropped).
  bool get writing => _writing;

  /// Adds one entry for [error] (and [stack], and an optional [context] line such as Flutter's
  /// "while building X"). Returns whether it was written.
  bool write(Object error, StackTrace? stack, {String? context}) {
    if (_writing) return false;
    _writing = true;
    PrivateFolder? dir;
    try {
      final entry = utf8.encode(_entry(error, stack, context));
      final bytes = entry.length <= maxEntryBytes ? entry : _cut(entry);
      dir = PrivateFolder.open(folder);
      dir.restrictToOwner();
      final existing = dir.identity(fileName);
      if (existing != null) {
        // only an own regular file with one link is ever rotated or written (never a symlink,
        // a hard link to something else, a directory or someone else's file)
        if (existing.mode & 0xf000 != 0x8000 || existing.uid != fileOwnerUid || existing.links != 1) return false;
        // a loose mode is tightened first, so errors.log.1 is 0600 too
        if (existing.mode & 0x3f != 0) dir.append(fileName, const []);
        if (existing.size > 0 && existing.size + bytes.length > maxBytes) dir.rename(fileName, oldFileName);
      }
      dir.append(fileName, bytes);
      return true;
    } on Object {
      return false;
    } finally {
      dir?.close();
      _writing = false;
    }
  }

  String _entry(Object error, StackTrace? stack, String? context) {
    final out = StringBuffer()
      ..write(_clock().toUtc().toIso8601String())
      ..write(' ')
      ..write(error.runtimeType)
      ..write(': ');
    String text;
    try {
      text = '$error';
    } on Object {
      text = '(toString failed)';
    }
    out.writeln(text.replaceAll('\n', '\n  '));
    if (context != null && context.isNotEmpty) out.writeln('  context: ${context.replaceAll('\n', ' ')}');
    final trace = stack?.toString().trimRight() ?? '';
    if (trace.isNotEmpty) {
      for (final line in trace.split('\n')) {
        out.writeln('  $line');
      }
    }
    out.writeln();
    return out.toString();
  }

  static List<int> _cut(List<int> entry) {
    final head = utf8.decode(entry.sublist(0, maxEntryBytes - 16), allowMalformed: true);
    return utf8.encode('$head\n  [cut]\n\n');
  }
}
