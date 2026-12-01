/// Shared AI helper selection across all Maprisma apps (`Maprisma Settings -> AI`):
/// `${XDG_CONFIG_HOME:-$HOME/.config}/maprisma-ai/settings.json`.
///
/// Missing or unreadable files fall back to `"auto"`. Writes preserve unknown keys,
/// enforce folder mode `0700` and file mode `0600`, lock on `settings.lock`, refuse
/// to overwrite an existing unreadable file, and replace atomically via `O_EXCL` + rename.
library;

import 'dart:convert';
import 'dart:io';

import '../files/private_files.dart';

const sharedHelperAuto = 'auto';

/// Longest helper id: `pi:` + a 128-character provider + `/` + a 128-character model (the
/// longest id a Maprisma app's helper list offers, e.g. Chords' `ai_helper`).
const maxSharedHelperIdLength = 260;
final _helperId = RegExp('^[A-Za-z0-9][A-Za-z0-9._:/@+-]{0,${maxSharedHelperIdLength - 1}}\$');

/// Whether [v] is a valid non-`"auto"` helper id for `maprisma-ai/settings.json`.
bool validSharedHelperId(Object? v) => v is String && v != sharedHelperAuto && _helperId.hasMatch(v);

/// Path to `maprisma-ai/settings.json` below [configHome].
String sharedAiSettingsFile(String configHome) => '$configHome/maprisma-ai/settings.json';

/// Reads `settings.json` without following symlinks (`O_NOFOLLOW`, bounded to 64 KiB):
/// returns `{}` when the file does not exist, or `null` when it exists but cannot be
/// read or is not a JSON object.
Map<String, dynamic>? readSharedObject(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) return {};
  final bytes = readRegularBytes(path, maxBytes: 65536, follow: false);
  if (bytes == null) return null;
  try {
    final value = jsonDecode(utf8.decode(bytes));
    return value is Map<String, dynamic> ? value : null;
  } on FormatException {
    return null;
  }
}

/// Returns the shared helper choice (`"auto"` or a valid helper id).
String readSharedHelper(String path) {
  final v = readSharedObject(path)?['helper'];
  return validSharedHelperId(v) ? v as String : sharedHelperAuto;
}

/// Atomically writes [helper] (`"auto"` or a valid id; throws [ArgumentError] otherwise)
/// while preserving all other keys in [path].
void writeSharedHelper(String path, String helper) {
  if (helper != sharedHelperAuto && !validSharedHelperId(helper)) {
    throw ArgumentError.value(helper, 'helper');
  }
  final dir = File(path).parent;
  makePrivateFolder(dir.path);
  chmodPath(dir.path, 0x1c0);
  withFileLock('${dir.path}/settings.lock', () {
    final data = readSharedObject(path);
    if (data == null) throw FileSystemException('Shared AI settings cannot be read', path);
    final tmp = '${dir.path}/.settings.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp';
    writeNewPrivate(tmp, utf8.encode('${jsonEncode({...data, 'helper': helper})}\n'));
    try {
      File(tmp).renameSync(path);
    } catch (_) {
      try {
        File(tmp).deleteSync();
      } on FileSystemException {
        // ignore
      }
      rethrow;
    }
  });
}

/// Resolves [choice] against the list of [ready] helper ids in preference order,
/// falling back to the first ready helper (`null` if none are ready).
String? resolveSharedHelper(String choice, List<String> ready) =>
    choice != sharedHelperAuto && ready.contains(choice) ? choice : ready.firstOrNull;
