/// Generalized F12 screenshot + optional `.txt` note saver for Maprisma apps.
///
/// Saves PNGs as `<filePrefix>-<YYYYMMDD-HHMMSS>.png` (never overwriting an older file)
/// inside `$XDG_PICTURES_DIR/<appName>` (or `~/Pictures/<appName>`) using [PrivateFolder]
/// (`0700` directory, `0600` files, `O_NOFOLLOW`, `O_EXCL`).
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../files/paths.dart';
import '../files/private_files.dart';

/// Maximum characters stored in a screenshot's companion `.txt` note.
const screenshotNoteLimit = 4000;

void _validatePlainToken(String value, String paramName) {
  if (value.isEmpty || value == '.' || value == '..' || value.contains('/') || value.contains('\x00')) {
    throw ArgumentError.value(value, paramName, 'must be a plain path segment');
  }
}

/// Resolves `$XDG_PICTURES_DIR/<appName>` from `$XDG_CONFIG_HOME/user-dirs.dirs`
/// (read with `O_NOFOLLOW`), falling back to `~/Pictures/<appName>`.
String screenshotFolder({required String appName, Map<String, String>? environment}) {
  _validatePlainToken(appName, 'appName');
  final env = environment ?? Platform.environment;
  final home = userHome(env);
  final config = xdgConfigHome(env);
  var pictures = p.join(home, 'Pictures');
  try {
    final text = readRegularNoFollow(p.join(config, 'user-dirs.dirs'), maxBytes: 64 * 1024);
    for (final line in const LineSplitter().convert(text)) {
      final match = RegExp(r'^\s*XDG_PICTURES_DIR\s*=\s*"(.*)"\s*$').firstMatch(line);
      if (match == null) continue;
      final value = match[1]!.replaceFirst(RegExp(r'^\$HOME(?=/|$)'), home);
      if (p.isAbsolute(value) && p.normalize(value) != p.normalize(home)) {
        pictures = p.normalize(value);
      }
    }
  } on Object {
    // no user-dirs.dirs: fall back to ~/Pictures
  }
  return p.join(pictures, appName);
}

/// Formats [at] as `YYYYMMDD-HHMMSS` (local time).
String screenshotStamp(DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${at.year.toString().padLeft(4, '0')}${two(at.month)}${two(at.day)}-'
      '${two(at.hour)}${two(at.minute)}${two(at.second)}';
}

/// Picks an unused `<filePrefix>-<stamp>.png` (or `-2`, `-3`, ...) in [folder],
/// checking both `.png` and companion `.txt` (including dangling symlinks).
String freeScreenshotName(PrivateFolder folder, String stamp, {required String filePrefix}) {
  _validatePlainToken(filePrefix, 'filePrefix');
  var name = '$filePrefix-$stamp.png';
  var n = 2;
  while (folder.taken(name) || folder.taken(p.setExtension(name, '.txt'))) {
    name = '$filePrefix-$stamp-$n.png';
    n++;
  }
  return name;
}

/// Writes [png] into a new private `0600` file inside [folder] (`0700` if created),
/// refusing symlinks and group/world-writable directories. Returns the saved file path.
String saveScreenshot(String folder, List<int> png, {required String filePrefix, DateTime? at}) {
  _validatePlainToken(filePrefix, 'filePrefix');
  final where = PrivateFolder.open(folder);
  try {
    final name = freeScreenshotName(where, screenshotStamp(at ?? DateTime.now()), filePrefix: filePrefix);
    where.writeNew(name, png);
    return p.join(folder, name);
  } finally {
    where.close();
  }
}

/// Writes a companion `.txt` note beside [picture]; returns `null` when [text] is blank.
/// Re-verifies [picture]'s parent folder as a [PrivateFolder] before writing.
String? saveScreenshotNote(String picture, String text) {
  var note = text.trim();
  if (note.isEmpty) return null;
  if (note.length > screenshotNoteLimit) note = note.substring(0, screenshotNoteLimit);
  final where = PrivateFolder.open(p.dirname(picture));
  try {
    final name = p.setExtension(p.basename(picture), '.txt');
    where.writeNew(name, utf8.encode('$note\n'));
    return p.join(where.path, name);
  } finally {
    where.close();
  }
}

/// Shortens [path] by replacing the user's `$HOME` prefix with `~`.
String homeShort(String path, [Map<String, String>? environment]) {
  final home = (environment ?? Platform.environment)['HOME'];
  if (home == null || home.isEmpty || home == '/') return path;
  return path == home || path.startsWith('$home/') ? '~${path.substring(home.length)}' : path;
}
