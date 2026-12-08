/// Pure-Dart reader, resolver, and writer for Maprisma's shared window style setting.
///
/// One file for all Maprisma apps: `$XDG_CONFIG_HOME/maprisma/windows.json`
/// `{"style": "solid" | "transparent" | "glassy" | "follow", "theme_blur": true | false}`
///
/// Follow the desktop:
/// - On Omarchy (`$XDG_STATE_HOME/omarchy` exists): reads Omarchy's toggle files
///   (`window-opaque.lua` -> solid, `window-glassy.lua` -> glassy, else transparent).
/// - Elsewhere: glassy while `theme_blur` is true, else solid.
library;

import 'dart:convert';
import 'dart:io';

import '../files/paths.dart';
import '../files/private_files.dart';

const windowStyles = ['solid', 'transparent', 'glassy', 'follow'];
const glassyAlpha = 0.6;
const transparentAlpha = 0.9;
const _maxBytes = 4096;

/// Path to `$XDG_CONFIG_HOME/maprisma/windows.json`.
String windowsFilePath([Map<String, String>? env]) => '${xdgConfigHome(env)}/maprisma/windows.json';

/// Reads `windows.json`: regular file only (never follows symlinks), at most 4 KiB,
/// lenient JSON; returns `{}` on anything else. On Linux only a file of this account with one
/// hard link, not writable by group or others, counts ([readOwnFile]).
Map<String, dynamic> readWindowsFile([Map<String, String>? env]) {
  final path = windowsFilePath(env);
  try {
    if (Platform.isLinux) return _decodeWindows(readOwnFile(path, maxBytes: _maxBytes).bytes);
    if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) return {};
    final file = File(path).openSync();
    try {
      final bytes = file.readSync(_maxBytes + 1);
      if (bytes.length > _maxBytes) return {};
      final value = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      return value is Map<String, dynamic> ? value : {};
    } finally {
      file.closeSync();
    }
  } on Object {
    return {};
  }
}

Map<String, dynamic> _decodeWindows(List<int>? bytes) {
  if (bytes == null || bytes.isEmpty) return {};
  try {
    final value = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    return value is Map<String, dynamic> && _writable(value, 1) ? value : {};
  } on FormatException {
    return {};
  }
}

/// Values `jsonEncode` can write back: finite numbers, at most 16 levels deep.
bool _writable(Object? v, int depth) {
  if (v is double) return v.isFinite;
  if (v is! Map && v is! List) return true;
  if (depth > 16) return false;
  return (v is Map ? v.values : v as List).every((c) => _writable(c, depth + 1));
}

/// The chosen style (`'solid'` when unset or unknown).
String chosenWindowStyle([Map<String, String>? env]) {
  final style = readWindowsFile(env)['style'];
  return windowStyles.contains(style) ? style as String : 'solid';
}

/// Resolves `'solid'`, `'transparent'`, or `'glassy'` from already-parsed [settings],
/// avoiding a file read and JSON decode when `windows.json` has not changed.
String resolveWindowStyleFromSettings(Map<String, dynamic> settings, [Map<String, String>? env]) {
  env ??= Platform.environment;
  final style = windowStyles.contains(settings['style']) ? settings['style'] as String : 'solid';
  if (style != 'follow') return style;
  final omarchy = '${xdgStateHome(env)}/omarchy';
  if (FileSystemEntity.typeSync(omarchy) == FileSystemEntityType.directory) {
    final toggles = '$omarchy/toggles/hypr';
    if (FileSystemEntity.typeSync('$toggles/window-opaque.lua') != FileSystemEntityType.notFound) return 'solid';
    if (FileSystemEntity.typeSync('$toggles/window-glassy.lua') != FileSystemEntityType.notFound) return 'glassy';
    return 'transparent';
  }
  return settings['theme_blur'] == true ? 'glassy' : 'solid';
}

/// `'solid'`, `'transparent'`, or `'glassy'` (with `'follow'` resolved).
String resolvedWindowStyle([Map<String, String>? env]) =>
    resolveWindowStyleFromSettings(readWindowsFile(env), env);

/// Maps a resolved style name (`'solid'`, `'transparent'`, `'glassy'`) to its background alpha.
double windowAlpha(String resolved) => switch (resolved) {
  'glassy' => glassyAlpha,
  'transparent' => transparentAlpha,
  _ => 1.0,
};

/// Writes one key to `windows.json`, preserving all other keys.
///
/// On Linux, everything goes through the pinned folder ([PrivateFolder]: a real directory of
/// this account, not writable by group or others, then `0700`): the `flock` on `windows.lock`,
/// the read ([readOwnFile] rules) and the atomic `0600` replace of `windows.json`
/// (`O_EXCL` + `fsync` + `renameat`) all use its descriptor. Throws a [FileSystemException]
/// when the folder is refused.
Future<void> writeWindowsSetting(String key, Object value, [Map<String, String>? env]) async {
  final path = windowsFilePath(env);
  final dir = Directory(File(path).parent.path);
  if (Platform.isLinux) {
    final folder = PrivateFolder.open(dir.path);
    try {
      folder.restrictToOwner();
      folder.withLock('windows.lock', () {
        final settings = _decodeWindows(folder.readOwn('windows.json', maxBytes: _maxBytes).bytes)..[key] = value;
        final bytes = utf8.encode('${const JsonEncoder.withIndent('  ').convert(settings)}\n');
        // never write a file the next read would refuse
        if (bytes.length > _maxBytes) throw FileSystemException('windows.json would be too large', path);
        folder.replace('windows.json', bytes);
      });
    } finally {
      folder.close();
    }
    return;
  }
  await dir.create(recursive: true);
  final settings = readWindowsFile(env)..[key] = value;
  final tmp = File('$path.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp');
  await tmp.writeAsString('${const JsonEncoder.withIndent('  ').convert(settings)}\n', flush: true);
  await tmp.rename(path);
}

/// `Settings › Window › App windows` choices, optionally translated with [tr].
List<(String, String)> windowStyleChoices([String Function(String)? tr]) {
  final t = tr ?? (s) => s;
  return [
    ('solid', t('Solid')),
    ('transparent', t('Transparent')),
    ('glassy', t('Glassy (blurred)')),
    ('follow', t('Follow the desktop')),
  ];
}
