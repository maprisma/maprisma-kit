/// The AI helpers catalog shared across Maprisma apps (`/usr/lib/maprisma/data/helpers.json`
/// with a built-in fallback snapshot).
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../files/paths.dart' show xdgConfigHome;
import '../files/private_files.dart';
import '../process/bounded.dart';
import 'helpers_shipped.g.dart';

const helperPrompt = '{prompt}';
const systemHelpersPath = '/usr/lib/maprisma/data/helpers.json';
const helpersCatalogMax = 1024 * 1024;

/// Longest prompt one argv element may carry (Linux `MAX_ARG_STRLEN`, 32 pages minus NUL).
/// Kept for compatibility: since 0.3.4 a catalog ask never carries the prompt in argv.
const argvPromptMax = 128 * 1024 - 1;

/// Where Maprisma's installed catalog is read from (overridable in tests).
var systemHelpersCatalog = systemHelpersPath;

/// One catalog entry with a one-shot `ask` definition: [argv] starts with [command] and never
/// carries `{prompt}`; [stdin] is always `true` (the prompt goes on the helper's stdin, never into
/// process arguments, which other local users can read in `/proc`).
typedef CatalogHelper = ({String id, String name, String command, List<String> argv, bool stdin, bool verified});
typedef HelpersCatalog = ({int version, List<CatalogHelper> helpers});

final _plain = RegExp(r'^[A-Za-z0-9_+][A-Za-z0-9._+-]{0,63}$');
final _controlChars = RegExp(r'[\x00-\x1f\x7f]');

/// Whether [text] is a plain helper id or command name (no paths, spaces, or leading `-`).
bool plainHelperName(String text) => _plain.hasMatch(text);

CatalogHelper? _entry(Object? h) {
  if (h is! Map) return null;
  final id = h['id'], command = h['command'], ask = h['ask'];
  if (id is! String || !plainHelperName(id) || command is! String || !plainHelperName(command)) return null;
  if (ask is! Map || ask['argv'] is! List) return null;
  final raw = ask['argv'] as List;
  if (raw.isEmpty || raw.length > 64 || raw.any((a) => a is! String || a.contains('\x00'))) return null;
  final argv = [for (final a in raw) a as String];
  final stdin = ask['stdin'] == true;
  if (argv.first != command) return null;
  if (!stdin || argv.any((a) => a.contains(helperPrompt))) return null; // prompt only on stdin
  final rawName = h['name'];
  var name = rawName is String ? rawName.replaceAll(_controlChars, '').trim() : '';
  if (name.isEmpty) name = id;
  if (name.length > 64) name = name.substring(0, 64);
  return (id: id, name: name, command: command, argv: List.unmodifiable(argv), stdin: stdin, verified: h['verified'] == true);
}

/// Parses a helpers catalog JSON document; returns `null` when invalid.
/// Entries without `ask` or with malformed fields are skipped; duplicate ids keep the first entry.
HelpersCatalog? parseHelpersCatalog(String text) {
  Object? v;
  try {
    v = jsonDecode(text);
  } on FormatException {
    return null;
  }
  if (v is! Map || v['version'] is! int || v['helpers'] is! List) return null;
  final out = <CatalogHelper>[];
  for (final h in v['helpers'] as List) {
    final e = _entry(h);
    if (e != null && !out.any((o) => o.id == e.id)) out.add(e);
  }
  return (version: v['version'] as int, helpers: List.unmodifiable(out));
}

/// Returns [system] when it parsed and its version is at least [shipped.version], else [shipped].
HelpersCatalog pickHelpersCatalog(HelpersCatalog? system, HelpersCatalog shipped) =>
    system != null && system.version >= shipped.version ? system : shipped;

final HelpersCatalog _shippedHelpersCatalog = parseHelpersCatalog(shippedHelpersJson)!;

/// The built-in fallback catalog shipped with `maprisma_core_kit` (parsed once and memoized).
HelpersCatalog get shippedHelpersCatalog => _shippedHelpersCatalog;

(String, DateTime, int, HelpersCatalog?)? _cached;

/// Returns the active helpers catalog, re-reading [systemHelpersCatalog] only when mtime/size changes.
HelpersCatalog helpersCatalog({HelpersCatalog? fallback}) {
  final path = systemHelpersCatalog;
  HelpersCatalog? system;
  try {
    final stat = File(path).statSync();
    final c = _cached;
    if (stat.type != FileSystemEntityType.file) {
      system = null;
    } else if (c != null && c.$1 == path && c.$2 == stat.modified && c.$3 == stat.size) {
      system = c.$4;
    } else {
      final bytes = readRegularBytes(path, maxBytes: helpersCatalogMax, follow: true);
      system = bytes == null ? null : parseHelpersCatalog(utf8.decode(bytes, allowMalformed: true));
      _cached = (path, stat.modified, stat.size, system);
    }
  } on FileSystemException {
    system = null;
  }
  return pickHelpersCatalog(system, fallback ?? shippedHelpersCatalog);
}

bool _isProgram(String path) => FileSystemEntity.isFileSync(path) && executableByUser(path);

/// mise's shims directory (`$MISE_DATA_DIR/shims`, else `$XDG_DATA_HOME/mise/shims`, else `~/.local/share/mise/shims`).
String miseShims(String home, Map<String, String> environment) {
  final data = environment['MISE_DATA_DIR'] ?? '';
  if (data.startsWith('/')) return p.join(data, 'shims');
  final xdg = environment['XDG_DATA_HOME'] ?? '';
  return p.join(xdg.startsWith('/') ? xdg : p.join(home, '.local/share'), 'mise', 'shims');
}

/// Enriches [environment] with `PATH` directories declared in systemd's user
/// `environment.d/*.conf` files (e.g. `~/.config/environment.d/90-shared-ai.conf`),
/// so desktop and AppImage sessions still discover CLI helpers like `agy` and `pi`
/// installed in custom bin directories.
///
/// Pure filesystem read (never runs a shell), bounded to 32 files × 64 KiB,
/// accepting only absolute directory entries without control characters.
Map<String, String> effectiveHelperEnvironment(
  Map<String, String> environment, {
  String? home,
  String? configHome,
}) {
  final resolvedHome = (home != null && home.isNotEmpty) ? home : (environment['HOME'] ?? '');
  final cfg = (configHome != null && configHome.isNotEmpty)
      ? configHome
      : (resolvedHome.isNotEmpty ? xdgConfigHome({...environment, 'HOME': resolvedHome}) : '');
  if (cfg.isEmpty) return Map<String, String>.from(environment);

  final envDir = Directory(p.join(cfg, 'environment.d'));
  if (!envDir.existsSync()) return Map<String, String>.from(environment);

  List<File> files;
  try {
    files = envDir
        .listSync(followLinks: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.conf'))
        .toList()
      ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
  } on FileSystemException {
    return Map<String, String>.from(environment);
  }

  final inheritedPath = environment['PATH'] ?? '';
  var currentPath = inheritedPath;
  var changed = false;
  for (final file in files.take(32)) {
    final bytes = readRegularBytes(file.path, maxBytes: 64 * 1024, follow: true);
    if (bytes == null) continue;
    final text = utf8.decode(bytes, allowMalformed: true);
    for (final rawLine in text.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      final key = line.substring(0, eq).trim();
      if (key != 'PATH') continue;
      var val = line.substring(eq + 1).trim();
      if (val.length >= 2 &&
          ((val.startsWith('"') && val.endsWith('"')) || (val.startsWith("'") && val.endsWith("'")))) {
        val = val.substring(1, val.length - 1);
      }
      final expanded = val
          .replaceAll(r'${PATH}', currentPath)
          .replaceAll(r'$PATH', currentPath)
          .replaceAll(r'${HOME}', resolvedHome)
          .replaceAll(r'$HOME', resolvedHome);
      final seen = <String>{};
      final cleanDirs = <String>[];
      for (final seg in [...expanded.split(':'), ...inheritedPath.split(':')]) {
        final d = seg.trim();
        if (d.isEmpty || !d.startsWith('/') || _controlChars.hasMatch(d)) continue;
        if (seen.add(d)) cleanDirs.add(d);
      }
      if (cleanDirs.isNotEmpty) {
        currentPath = cleanDirs.join(':');
        changed = true;
      }
    }
  }

  final out = Map<String, String>.from(environment);
  if (changed) out['PATH'] = currentPath;
  return out;
}

/// Locates [command] on `PATH` (including `$XDG_CONFIG_HOME/environment.d/*.conf` `PATH`
/// entries), in `~/.local/bin`, in `~/.npm-global/bin`, or via `mise which`
/// (only if a shim for [command] already exists — never triggers installations).
Future<String?> findHelperCommand(String command, String home, Map<String, String> environment) async {
  if (!plainHelperName(command)) return null;
  final env = effectiveHelperEnvironment(environment, home: home);
  final onPath = whichCommand(command, env);
  if (onPath != null) return onPath;
  for (final dir in const ['.local/bin', '.npm-global/bin']) {
    final candidate = p.join(home, dir, command);
    if (_isProgram(candidate)) return candidate;
  }
  if (command == 'mise') return null;
  final shim = p.join(miseShims(home, env), command);
  if (FileSystemEntity.typeSync(shim, followLinks: false) == FileSystemEntityType.notFound) return null;
  final mise = await findHelperCommand('mise', home, env);
  if (mise == null) return null;
  final out = (await readBoundedText(
    [mise, 'which', command],
    maxBytes: 4096,
    timeout: const Duration(seconds: 5),
    environment: env,
  ))?.split('\n').first.trim();
  return out != null && out.isNotEmpty && p.isAbsolute(out) && _isProgram(out) ? out : null;
}

/// Builds the argv list for running a catalog helper's one-shot ask (never via a shell).
/// Prompt content is never placed in argv: send [catalogAskStdin] of it on the helper's stdin.
/// Throws [ArgumentError] for a helper that does not read its prompt from stdin or whose argv
/// carries `{prompt}` (a hand-built [CatalogHelper] that bypassed [parseHelpersCatalog]).
/// [prompt] is ignored (kept so existing callers compile).
List<String> catalogAskArgv(CatalogHelper h, String program, [String? prompt]) {
  if (!h.stdin || h.argv.any((a) => a.contains(helperPrompt))) {
    throw ArgumentError.value(h.id, 'h', 'helper must read the prompt from stdin');
  }
  return [program, ...h.argv.skip(1)];
}

/// How a catalog helper reads its prompt and writes its answer, from its own argv: `stream-json`
/// when it asks for `--input-format stream-json` (agy: its `-p` needs the prompt as an argument, so
/// it reads stdin only as one NDJSON user message and answers with a final `result` event), else
/// `text` (the prompt as plain text on stdin, the answer as plain text on stdout).
String catalogAskFormat(CatalogHelper h) {
  final i = h.argv.indexOf('--input-format');
  return i >= 0 && i + 1 < h.argv.length && h.argv[i + 1] == 'stream-json' ? 'stream-json' : 'text';
}

/// The bytes a catalog helper gets on stdin for [prompt] (UTF-8, NULs dropped). Pass [helper]:
/// a `stream-json` helper (agy) gets one NDJSON user message instead of plain text.
List<int> catalogAskStdin(String prompt, {CatalogHelper? helper}) {
  final clean = prompt.replaceAll('\x00', '');
  if (helper != null && catalogAskFormat(helper) == 'stream-json') {
    final message = {
      'event': 'user',
      'message': {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': clean},
        ],
      },
    };
    return utf8.encode('${jsonEncode(message)}\n');
  }
  return utf8.encode(clean);
}

/// The answer in what a catalog helper printed: plain text as it is, or a `stream-json` helper's
/// final `result` event's `response`. Throws [FormatException] when a `stream-json` helper printed
/// no result, and [StateError] with its error message when its result is not `SUCCESS`.
String catalogAskAnswer(CatalogHelper h, String stdout) {
  if (catalogAskFormat(h) != 'stream-json') return stdout;
  for (final line in stdout.split('\n').reversed) {
    Object? event;
    try {
      event = jsonDecode(line);
    } on FormatException {
      continue;
    }
    if (event is! Map || event['event'] != 'result') continue;
    final result = event['result'];
    if (result is! Map) throw const FormatException('no answer');
    if (result['status'] != 'SUCCESS') {
      final error = result['error'] ?? result['status'] ?? 'failed';
      final text = '$error';
      throw StateError(text.length > 200 ? text.substring(0, 200) : text);
    }
    final response = result['response'];
    return response is String ? response : '';
  }
  throw const FormatException('no answer');
}
