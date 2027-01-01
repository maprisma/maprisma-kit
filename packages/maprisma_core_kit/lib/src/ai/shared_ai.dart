/// Shared AI helper selection across all Maprisma apps (`Maprisma Settings -> AI`):
/// `${XDG_CONFIG_HOME:-$HOME/.config}/maprisma-ai/settings.json`.
///
/// Missing or unreadable files fall back to `"auto"`; a file not owned by this account, with
/// more than one hard link, writable by group or others, over 64 KiB, nested deeper than 64
/// levels or holding an infinite number counts as unreadable. Writes go through the pinned
/// folder (`PrivateFolder`: a real directory of this account, not writable by group or others,
/// then `fchmod` `0700`): `flock` on `settings.lock`, the read, the new `0600` file (`O_EXCL`)
/// and the `renameat` all use its descriptor. Unknown keys are preserved; an existing
/// unreadable file is never overwritten, and a file over 64 KiB never written.
library;

import 'dart:convert';
import 'dart:io';

import '../files/paths.dart' show xdgConfigHome;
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

/// Reads `settings.json` ([readOwnFile]: never through a symlink, bounded to 64 KiB, only a
/// regular file of this account with one hard link, not writable by group or others): returns
/// `{}` when the file does not exist, or `null` when it exists but cannot be read, is refused,
/// is not a JSON object, is nested deeper than 64 levels or holds a number JSON cannot write
/// back (`1e500`).
Map<String, dynamic>? readSharedObject(String path) {
  final found = readOwnFile(path, maxBytes: _maxSettingsBytes);
  return found.missing ? {} : _decodeSettings(found.bytes);
}

Map<String, dynamic>? _decodeSettings(List<int>? bytes) {
  if (bytes == null) return null;
  try {
    final value = jsonDecode(utf8.decode(bytes));
    return value is Map<String, dynamic> && !_unwritable(value, 1) ? value : null;
  } on FormatException {
    return null;
  }
}

/// Too deep, or a value `jsonEncode` refuses (an infinite number).
bool _unwritable(Object? v, int depth) {
  if (v is double) return !v.isFinite;
  if (v is! Map && v is! List) return false;
  if (depth > _maxSettingsDepth) return true;
  final children = v is Map ? v.values : v as List;
  for (final c in children) {
    if (_unwritable(c, depth + 1)) return true;
  }
  return false;
}

/// Returns the shared helper choice (`"auto"` or a valid helper id).
///
/// A file that exists but is refused or unreadable, or a `helper` that is no valid id, also
/// reads as `"auto"`. An app that must fail closed then (never let Automatic pick a cloud agent
/// for someone who chose a local model) uses [readSharedHelperStrict].
String readSharedHelper(String path) {
  final v = readSharedObject(path)?['helper'];
  return validSharedHelperId(v) ? v as String : sharedHelperAuto;
}

/// [readSharedHelper] that fails closed, with one read: `"auto"` only when the file or its
/// `helper` key is missing or says `"auto"`; `null` when the file exists but is refused or
/// unreadable, or its `helper` is anything else that is no valid id (the app then says the
/// choice cannot be read instead of picking a helper itself).
String? readSharedHelperStrict(String path) {
  final data = readSharedObject(path);
  if (data == null) return null;
  final v = data['helper'];
  if (v == null || v == sharedHelperAuto) return sharedHelperAuto;
  return validSharedHelperId(v) ? v as String : null;
}

/// Atomically writes [helper] (`"auto"` or a valid id; throws [ArgumentError] otherwise)
/// while preserving all other keys in [path]. Throws [ArgumentError] for a [path] without a
/// plain file name, and a [FileSystemException] when the folder or file is refused.
void writeSharedHelper(String path, String helper) {
  if (helper != sharedHelperAuto && !validSharedHelperId(helper)) {
    throw ArgumentError.value(helper, 'helper');
  }
  if (Platform.isWindows) path = path.replaceAll(r'\', '/');
  final cut = path.lastIndexOf('/');
  final name = path.substring(cut + 1);
  if (path.contains('\x00') || name.isEmpty || name == '.' || name == '..') {
    throw ArgumentError.value(path, 'path', 'not a file path');
  }
  // a real folder of this account, not writable by group or others, pinned by its descriptor:
  // the lock, the read, the new file and the rename all go through it
  final folder = PrivateFolder.open(cut < 0 ? '.' : (cut == 0 ? '/' : path.substring(0, cut)));
  try {
    folder.restrictToOwner();
    folder.withLock('settings.lock', () {
      final found = folder.readOwn(name, maxBytes: _maxSettingsBytes);
      final data = found.missing ? <String, dynamic>{} : _decodeSettings(found.bytes);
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

// --- local, Ollama, agents: one order for every place that lists or picks a helper ----------
//
// "Local" ("runs on this PC", "never leaves this computer") is decided by the helper id alone:
// only llama-server (`llama:`) and LM Studio (`lmstudio:`), which an app talks to itself over
// loopback and which run every model on this PC. Ollama (`ollama:`) is not local (0.3.3): its
// daemon can forward a question to a cloud model (`*-cloud` models, `remote_host` /
// `remote_model`), and its /api/chat takes a bare model name with no local-only switch, so no
// check before the send can hold for the send itself. An AI agent (Claude Code, Codex, pi,
// Hermes, …) is never local, whatever model it is set up with (it can switch to an online model
// under the same id).
//
// Every list, shown helper, Automatic choice and sender's pick uses one order
// ([sharedHelperTier]): llama-server / LM Studio first, then Ollama, AI agents last (Automatic
// stays local first as before 0.3.3; only Ollama's "local" status changed). A chosen helper that
// is not ready is an error, never a fallback; a model server is asked once (no retry, no weaker
// resend) and never started by an app for a question (down: "Ollama is not running").
//
// The names carry "Shared"/"Server" so they never clash with an app's own helpers of the same
// meaning (Maprisma Chords keeps its own `helperTier`, `automaticOrder`, `isOllamaHelperId`).

/// Whether [id] is a local model server: llama-server (`llama:`) or LM Studio (`lmstudio:`),
/// talked to over loopback. Never an `ollama:` id ([isOllamaServerHelperId]; it can forward to a
/// cloud model) and never an AI agent. Only these may be called "local" / "stays on this PC" or
/// pass a privacy gate that allows local helpers only.
bool isLocalServerHelperId(String id) => id.startsWith('llama:') || id.startsWith('lmstudio:');

/// Whether [id] is an Ollama model (`ollama:<model>`): a model server of its own tier
/// ([sharedHelperTier] 1), never local ([isLocalServerHelperId]).
bool isOllamaServerHelperId(String id) => id.startsWith('ollama:');

/// A helper's place in Automatic's order, by the id alone: 0 a local model server (llama-server /
/// LM Studio), 1 Ollama, 2 an AI agent.
int sharedHelperTier(String id) => isLocalServerHelperId(id) ? 0 : (isOllamaServerHelperId(id) ? 1 : 2);

/// [ids] in Automatic's order ([sharedHelperTier]: llama-server / LM Studio, then Ollama, AI
/// agents last), stable within a tier (the app's own order, e.g. the catalog's).
List<String> orderSharedHelperIds(Iterable<String> ids) => [
  for (var tier = 0; tier < 3; tier++)
    for (final id in ids)
      if (sharedHelperTier(id) == tier) id,
];

/// The helper states (maps with a String `id`, e.g. `{'id': 'claude', 'signed_in': true}`) in
/// Automatic's order, like [orderSharedHelperIds]; states without a String `id` are left out.
/// Lists, the shown helper and the pick at the send all go through this order, so they agree.
List<Map<String, dynamic>> automaticSharedOrder(Iterable<Map<String, dynamic>> states) => [
  for (var tier = 0; tier < 3; tier++)
    for (final s in states)
      if (s['id'] case final String id when sharedHelperTier(id) == tier) s,
];

/// Resolves [choice] against the [ready] helper ids.
///
/// A chosen helper (not `"auto"`) is used only while it is ready: otherwise `null` (the app says
/// it is not available), never another helper, so a chosen model that is down never hands the
/// question to Ollama or a signed-in cloud agent. `"auto"` (or an empty choice) picks the first
/// ready helper in Automatic's order ([orderSharedHelperIds]: llama-server / LM Studio, else
/// Ollama, else an AI agent), whatever order [ready] came in; `null` when none is ready.
String? resolveSharedHelper(String choice, List<String> ready) {
  if (choice.isNotEmpty && choice != sharedHelperAuto) return ready.contains(choice) ? choice : null;
  return orderSharedHelperIds(ready).firstOrNull;
}

// --- which models a local model server can actually load ----------------------------------
//
// A llama.cpp router (`llama-server --models-preset models.ini`) lists every `[section]` of
// models.ini in /v1/models and /models, also when no GGUF file exists for it: such a row has
// `source: "preset"` and a `status` whose `args` carry no model argument. Models found in the
// models folder come as `source: "models_dir"` with `--model <path>`. Single-model servers and
// LM Studio / Ollama OpenAI endpoints have no `status` at all. Only loadable rows may become
// helpers (`llama:<id>`), so Automatic never picks a model that cannot load and a fresh install
// without models has no llama helpers. Nothing here downloads a model.

/// Arguments that name a model to load (bare form, then the value follows), as in
/// `llama-server --help`: `-m`, `-hf`/`-hfr`, `-mu`, `-dr`.
const _modelFlags = {'-m', '--model', '-hf', '-hfr', '--hf-repo', '-mu', '--model-url', '-dr', '--docker-repo'};

/// Options whose value may look like a flag (`--alias --model` names an alias, not a model).
const _aliasFlags = {'-a', '--alias'};

/// A usable flag value: not empty or blank, and no flag itself.
bool _modelValue(Object? v) {
  if (v is! String) return false;
  final t = v.trim();
  return t.isNotEmpty && !t.startsWith('-');
}

/// A built-in model shortcut (`--gpt-oss-20b-default`, `--fim-qwen-1.5b-default`,
/// `--fim-qwen-7b-spec`, …); not `--spec-default`, which only turns on speculative decoding.
bool _shortcutFlag(String a) {
  if (!a.startsWith('--') || a == '--spec-default') return false;
  final stem = a.substring(2);
  if (stem.endsWith('-default')) return stem.length > '-default'.length;
  return stem.startsWith('fim-') && stem.endsWith('-spec');
}

/// Whether `args` names a model: a model flag followed by a usable value, the
/// `--model=<value>` form, or a built-in `--…-default` shortcut. An argument that is the value of
/// `--alias` / `-a` never counts.
bool _namesModel(List args) {
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a is! String) continue;
    if (_aliasFlags.contains(a)) {
      i++; // its value is a name, never a flag
      continue;
    }
    if (_shortcutFlag(a)) return true;
    if (_modelFlags.contains(a)) {
      if (i + 1 < args.length && _modelValue(args[i + 1])) return true;
      continue;
    }
    final eq = a.indexOf('=');
    if (eq > 0 && _modelFlags.contains(a.substring(0, eq)) && _modelValue(a.substring(eq + 1))) return true;
  }
  return false;
}

/// llama.cpp router states in which the model is (or is being) in memory.
const _liveStates = {'loaded', 'loading', 'sleeping'};

/// llama.cpp router states in which the model file is not there (yet), whatever the args say.
const _missingStates = {'incomplete', 'downloading', 'download_failed', 'failed'};

/// Whether a model row of an OpenAI-style `/v1/models` (or llama.cpp `/models`) answer can be
/// loaded:
/// * true when the row has no `status` map (single-model llama-server, LM Studio, Ollama);
/// * by `status.value`: `loaded`, `loading`, `sleeping` are loadable, `incomplete`,
///   `downloading`, `download_failed`, `failed` are not (whatever the args or source say);
/// * otherwise (`unloaded`, unknown or missing value) true when `status.args` names a model
///   (`-m`, `--model`, `-hf`, `-hfr`, `--hf-repo`, `-mu`, `--model-url`, `-dr`,
///   `--docker-repo`, also as `--model=<value>`, or a built-in `--…-default` model shortcut),
///   or when `source` is a String other than `"preset"` (e.g. `"models_dir"`).
///
/// False for a llama.cpp router preset without a model file.
bool localServerModelLoadable(Map<String, dynamic> row) {
  final status = row['status'];
  if (status is! Map) return true;
  final value = status['value'];
  if (_liveStates.contains(value)) return true;
  if (_missingStates.contains(value)) return false;
  final args = status['args'];
  if (args is List && _namesModel(args)) return true;
  final source = row['source'];
  return source is String && source.isNotEmpty && source != 'preset';
}

/// The loadable rows ([localServerModelLoadable]) of a model list (`data` of `/v1/models`, or
/// `models` / `data` of `/models`), in their order; entries that are no JSON object are left out.
List<Map<String, dynamic>> loadableLocalServerModels(Iterable<Object?> rows) => [
  for (final r in rows)
    if (r is Map<String, dynamic> && localServerModelLoadable(r)) r,
];

/// What a running local model server offers ([localServerModelsState]).
enum LocalServerModels {
  /// It lists no models at all.
  none,

  /// It lists models, but none can be loaded (llama.cpp presets without a GGUF file): the app
  /// says `llama.cpp is running — no models in <folder> yet` ([llamaModelsDir]).
  notLoadable,

  /// At least one listed model can be loaded.
  loadable,
}

/// Whether the model list [rows] of a running server is empty, holds only models that cannot be
/// loaded, or at least one loadable model ([localServerModelLoadable]).
LocalServerModels localServerModelsState(Iterable<Object?> rows) {
  var any = false;
  for (final r in rows) {
    if (r is! Map<String, dynamic>) continue;
    if (localServerModelLoadable(r)) return LocalServerModels.loadable;
    any = true;
  }
  return any ? LocalServerModels.notLoadable : LocalServerModels.none;
}

/// Largest `server.env` read.
const _maxServerEnvBytes = 65536;

final _exportPrefix = RegExp(r'^export\s+');
final _trailingComment = RegExp(r'\s+#.*$');

/// The llama.cpp models folder: `LLAMA_ARG_MODELS_DIR` from `<configHome>/llama.cpp/server.env`
/// ([configHome] defaults to [xdgConfigHome] of [env], itself `Platform.environment` by default).
///
/// Reads like a shell would for the simple cases: `export NAME=value`, a value in single quotes
/// (taken as it is) or double quotes, an unquoted value up to a ` #comment`; `~`, `$HOME` and
/// `${HOME}` (alone or before `/`) expand outside single quotes. The last assignment wins.
/// `null` when there is no home (`HOME` unset or empty and no [configHome]), the file is missing,
/// unreadable or over 64 KiB, the value is empty or blank, or it needs a home that is not set.
/// Only read to show the folder to the user, never used to load or download a model.
String? llamaModelsDir({String? configHome, Map<String, String>? env}) {
  final e = env ?? Platform.environment;
  final home = e['HOME'] ?? '';
  if (configHome == null && home.isEmpty) return null;
  final bytes = readRegularBytes(
    '${configHome ?? xdgConfigHome(e)}/llama.cpp/server.env',
    maxBytes: _maxServerEnvBytes,
    follow: true,
  );
  if (bytes == null) return null;
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    return null;
  }
  const name = 'LLAMA_ARG_MODELS_DIR=';
  String? dir;
  for (var line in const LineSplitter().convert(text)) {
    line = line.trim().replaceFirst(_exportPrefix, '');
    if (!line.startsWith(name)) continue;
    var v = line.substring(name.length);
    var expand = true;
    if (v.startsWith("'") || v.startsWith('"')) {
      final end = v.indexOf(v[0], 1);
      expand = v[0] == '"';
      v = end < 0 ? v.substring(1) : v.substring(1, end);
    } else {
      v = v.replaceFirst(_trailingComment, '').trim();
    }
    dir = v.trim().isEmpty ? null : (expand ? _expandHome(v, home) : v);
  }
  return dir;
}

/// [v] with a leading `~`, `$HOME` or `${HOME}` (alone or before `/`) replaced by [home];
/// `null` when it needs a home and [home] is empty.
String? _expandHome(String v, String home) {
  for (final h in const ['~', r'${HOME}', r'$HOME']) {
    if (v == h || v.startsWith('$h/')) return home.isEmpty ? null : '$home${v.substring(h.length)}';
  }
  return v;
}
