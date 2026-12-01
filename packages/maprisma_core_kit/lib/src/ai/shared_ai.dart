/// Shared AI helper selection across all Maprisma apps (`Maprisma Settings -> AI`):
/// `${XDG_CONFIG_HOME:-$HOME/.config}/maprisma-ai/settings.json`.
///
/// Missing or unreadable files fall back to `"auto"`; a file not owned by this account, with
/// more than one hard link, over 64 KiB or nested deeper than 64 levels counts as unreadable.
/// Writes go through the pinned folder (`PrivateFolder`: a real directory of this account, not
/// writable by group or others, then `fchmod` `0700`), preserve unknown keys, write file mode
/// `0600`, lock on `settings.lock`, refuse to overwrite an existing unreadable file or to write
/// one over 64 KiB, and replace atomically via `O_EXCL` + `renameat`.
library;

import 'dart:convert';
import 'dart:io';

import '../files/private_files.dart';

const sharedHelperAuto = 'auto';

/// Longest helper id: `pi:` + a 128-character provider + `/` + a 128-character model (the
/// longest id a Maprisma app's helper list offers, e.g. Chords' `ai_helper`).
const maxSharedHelperIdLength = 260;
final _helperId = RegExp('^[A-Za-z0-9][A-Za-z0-9._:/@+-]{0,${maxSharedHelperIdLength - 1}}\$');

/// Largest `settings.json` read or written.
const _maxSettingsBytes = 65536;

/// Deepest nesting of JSON arrays and objects accepted in `settings.json`.
const _maxSettingsDepth = 64;

/// Whether [v] is a valid non-`"auto"` helper id for `maprisma-ai/settings.json`.
///
/// Only the first character is restricted (no leading `-`, `.`, `/`, …); `-`, `..`, `:` and `/`
/// may follow. An id is a name to look up, never a command, argument or path: callers match it
/// against the helpers they found ([resolveSharedHelper]) before they use it.
bool validSharedHelperId(Object? v) => v is String && v != sharedHelperAuto && _helperId.hasMatch(v);

/// Path to `maprisma-ai/settings.json` below [configHome].
String sharedAiSettingsFile(String configHome) => '$configHome/maprisma-ai/settings.json';

/// Reads `settings.json` without following symlinks (`O_NOFOLLOW`, bounded to 64 KiB):
/// returns `{}` when the file does not exist, or `null` when it exists but cannot be
/// read or is not a JSON object.
Map<String, dynamic>? readSharedObject(String path) {
  if (path.isEmpty || path.contains('\x00')) return null;
  final FileSystemEntityType type;
  try {
    type = FileSystemEntity.typeSync(path, followLinks: false);
  } on Object {
    return null;
  }
  if (type == FileSystemEntityType.notFound) {
    // notFound also stands for an unsearchable folder: the file is missing only when its
    // folder can be listed or is missing itself
    try {
      File(path).parent.listSync(followLinks: false);
    } on FileSystemException catch (e) {
      if (e.osError?.errorCode != 2) return null; // ENOENT: no folder, no file
    } on Object {
      return null;
    }
    return {};
  }
  final bytes = readRegularBytes(path, maxBytes: _maxSettingsBytes, follow: false, requireOwner: true);
  if (bytes == null) return null;
  try {
    final value = jsonDecode(utf8.decode(bytes));
    return value is Map<String, dynamic> && !_tooDeep(value, 1) ? value : null;
  } on FormatException {
    return null;
  }
}

bool _tooDeep(Object? v, int depth) {
  if (v is! Map && v is! List) return false;
  if (depth > _maxSettingsDepth) return true;
  final children = v is Map ? v.values : v as List;
  for (final c in children) {
    if (_tooDeep(c, depth + 1)) return true;
  }
  return false;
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
  final file = File(path);
  final name = file.uri.pathSegments.last;
  // a real folder of this account, not writable by group or others, pinned by its descriptor
  final folder = PrivateFolder.open(file.parent.path);
  try {
    folder.restrictToOwner();
    withFileLock('${folder.path}/settings.lock', () {
      final data = readSharedObject(path);
      if (data == null) throw FileSystemException('Shared AI settings cannot be read', path);
      final bytes = utf8.encode('${jsonEncode({...data, 'helper': helper})}\n');
      // never write a file the next read would refuse (the old one stays as it is)
      if (bytes.length > _maxSettingsBytes) throw FileSystemException('Shared AI settings would be too large', path);
      folder.replace(name, bytes);
    });
  } finally {
    folder.close();
  }
}

/// Resolves [choice] against the list of [ready] helper ids in preference order,
/// falling back to the first ready helper (`null` if none are ready).
String? resolveSharedHelper(String choice, List<String> ready) =>
    choice != sharedHelperAuto && ready.contains(choice) ? choice : ready.firstOrNull;
