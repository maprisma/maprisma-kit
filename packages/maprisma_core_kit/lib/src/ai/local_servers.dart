/// Loopback model-server discovery, HTTP JSON client, Ollama cloud-model filtering,
/// and `pi` / `Hermes` local model config readers.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../files/private_files.dart' show readRegularBytes;
import 'ask_strings.dart';
import 'netlink_sock_diag.dart';
import 'shared_ai.dart';

/// A loopback model endpoint configured in `pi` or `Hermes`.
typedef LocalModel = ({String provider, String model, String host, int port});

/// A direct loopback model server probed via HTTP (`llama-server`, LM Studio, Ollama).
typedef DirectLocalServer = ({
  String idPrefix,
  String label,
  int port,
  String listPath,
  String chatPath,
  bool isOllama,
});

/// Canonical IPv4 loopback host used for direct model-server probing & requests.
const localHost = '127.0.0.1';

/// Loopback hosts recognised in `pi` / `Hermes` configs.
const localHosts = {'127.0.0.1', 'localhost', '::1'};

/// Ollama's default TCP port.
const ollamaPort = 11434;

const localProbeTimeout = Duration(milliseconds: 600);
const maxLocalModels = 40;
const maxLocalProbeBytes = 1024 * 1024;

/// Default direct loopback model servers in Automatic's order:
/// first-tier (`llama-server`, LM Studio) first, Ollama last.
const directLocalServers = <DirectLocalServer>[
  (
    idPrefix: 'llama',
    label: 'llama.cpp',
    port: 8080,
    listPath: '/v1/models',
    chatPath: '/v1/chat/completions',
    isOllama: false,
  ),
  (
    idPrefix: 'lmstudio',
    label: 'LM Studio',
    port: 1234,
    listPath: '/v1/models',
    chatPath: '/v1/chat/completions',
    isOllama: false,
  ),
  (
    idPrefix: 'ollama',
    label: 'Ollama',
    port: 11434,
    listPath: '/api/tags',
    chatPath: '/api/chat',
    isOllama: true,
  ),
];

final _modelNameRe = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:/@+-]{0,127}$');
final _notChatModelRe = RegExp(
  r'tts|whisper|embed|rerank|tokenizer|mmproj|clip|vae|diffusion|flux|sdxl|stable-?diffusion|speech|asr|vision-encoder',
  caseSensitive: false,
);
final _ollamaCloudNameRe = RegExp(r'(?:^|[-_.:/@])cloud(?:[-_.:/@]|$)', caseSensitive: false);

/// Whether [id] is a valid model name (1..128 safe chars, no `..`).
bool isValidLocalModelName(String id) => id.isNotEmpty && !id.contains('..') && _modelNameRe.hasMatch(id);

/// Whether [id] looks like an embedding, audio, vision-encoder or image-generation model.
bool isNonChatModelName(String id) => _notChatModelRe.hasMatch(id);

/// Whether [id] is a valid chat model name for local servers.
bool isValidLocalChatModel(String id) => isValidLocalModelName(id) && !isNonChatModelName(id);

/// Parses a direct model-server helper id (`llama:<model>`, `lmstudio:<model>`, `ollama:<model>`).
(DirectLocalServer, String)? parseDirectLocalHelper(
  String helperId, {
  List<DirectLocalServer> servers = directLocalServers,
}) {
  if (helperId.length > 160 || helperId.contains('..')) return null;
  for (final s in servers) {
    final prefix = '${s.idPrefix}:';
    if (helperId.startsWith(prefix)) {
      final model = helperId.substring(prefix.length);
      return isValidLocalModelName(model) ? (s, model) : null;
    }
  }
  return null;
}

String localHelperId(LocalModel m) => 'pi:${m.provider}/${m.model}';
String localKey(LocalModel m) => '${m.host}|${m.port}|${m.model}';

// --- Ollama cloud-model checks -------------------------------------------------------------

/// Whether an Ollama model name indicates a cloud model (`…-cloud`, `:cloud`, …).
bool ollamaCloudName(String model) => _ollamaCloudNameRe.hasMatch(model);

/// Whether an Ollama `/api/tags` or `/api/show` entry names a non-empty `remote*` field.
bool ollamaRemoteEntry(Object? entry) =>
    entry is Map &&
    entry.entries.any(
      (e) =>
          '${e.key}'.toLowerCase().startsWith('remote') &&
          e.value != null &&
          e.value != '' &&
          !(e.value is Map && (e.value as Map).isEmpty) &&
          !(e.value is List && (e.value as List).isEmpty),
    );

/// True only when [show] (decoded `/api/show` for [model]) describes a model on this PC:
/// not a cloud name, has a `details` map, and has no `remote_*` fields. Fails closed.
bool ollamaShowIsLocal(String model, Object? show) {
  if (model.trim().isEmpty || ollamaCloudName(model)) return false;
  if (show is! Map || show['details'] is! Map) return false;
  return !ollamaRemoteEntry(show) && !ollamaRemoteEntry(show['details']);
}

/// Helper-state map for an Ollama `/api/tags` entry [item] under [id].
Map<String, dynamic> ollamaHelperState(
  String id,
  Map item, {
  String appName = 'Maprisma',
  String language = 'en',
  AskMessageFormatter? fmt,
  int port = ollamaPort,
}) {
  final format = fmt ?? askFormatterFor(language);
  final cloud = ollamaCloudName(id) || ollamaRemoteEntry(item) || ollamaRemoteEntry(item['details']);
  final address = '$localHost:$port';
  return {
    'id': 'ollama:$id',
    'name': 'Ollama · $id',
    'installed': true,
    'signed_in': !cloud,
    'local': false,
    'kind': cloud ? 'cloud' : 'ollama',
    'server': 'Ollama',
    'address': address,
    'login': '',
    'note': cloud
        ? format('Ollama runs this model in the cloud: {0} does not use it.', [appName])
        : (port == ollamaPort
            ? format('Ollama at 127.0.0.1:11434; it may pass a question on to a cloud model.', const [])
            : format('{0} model at {1}.', ['Ollama', address])),
    'verified': true,
  };
}

/// Helper-state maps for `llama-server`'s `/v1/models` [data] (`llama:<id>`), returning a single
/// `no_models: true` status entry when the router lists presets without any loadable GGUF.
List<Map<String, dynamic>> llamaServerHelpers(
  Object? data, {
  Map<String, String>? environment,
  String? configHome,
  int port = 8080,
}) {
  if (data is! List) return const [];
  final state = localServerModelsState(data);
  if (state == LocalServerModels.notLoadable) {
    final env = environment ?? Platform.environment;
    final dir = llamaModelsDir(configHome: configHome, env: env);
    return [
      {
        'id': 'llama:',
        'name': 'llama.cpp',
        'installed': true,
        'signed_in': false,
        'local': true,
        'server': 'llama.cpp',
        'address': '$localHost:$port',
        'login': '',
        'note': 'llama-server at $localHost:$port has no models yet.',
        'verified': true,
        'no_models': true,
        'models_dir': dir == null ? '' : _homeShort(dir, env['HOME'] ?? ''),
      },
    ];
  }
  final out = <Map<String, dynamic>>[];
  final seen = <String>{};
  for (final item in loadableLocalServerModels(data)) {
    final id = '${item['id'] ?? ''}'.trim();
    if (!isValidLocalChatModel(id) || !seen.add(id)) continue;
    out.add({
      'id': 'llama:$id',
      'name': 'llama.cpp · $id',
      'installed': true,
      'signed_in': true,
      'local': true,
      'server': 'llama.cpp',
      'address': '$localHost:$port',
      'login': '',
      'note': 'llama.cpp model at $localHost:$port.',
      'verified': true,
    });
    if (out.length >= maxLocalModels) break;
  }
  return out;
}

/// Status map for a running `llama.cpp` server that has no loadable models yet.
Map<String, dynamic> noModelsServer(
  DirectLocalServer s,
  String home,
  Map<String, String> environment, {
  String language = 'en',
  AskMessageFormatter? fmt,
}) {
  final format = fmt ?? askFormatterFor(language);
  final env = (environment['HOME'] ?? '').isEmpty ? {...environment, 'HOME': home} : environment;
  final dir = llamaModelsDir(env: env);
  final folder = dir == null ? null : _homeShort(dir, env['HOME']!);
  return {
    'server': s.label,
    'address': '$localHost:${s.port}',
    'folder': folder,
    'text': format(
      'llama.cpp is running — no models in {0} yet.',
      [folder ?? format('its model folder', const [])],
    ),
  };
}

String _homeShort(String path, String home) =>
    home.isEmpty || home == '/' || (path != home && !path.startsWith('$home/'))
        ? path
        : '~${path.substring(home.length)}';

// --- pi & Hermes local config readers ------------------------------------------------------

(String, int)? _localUrl(Object? value) {
  final url = Uri.tryParse('${value ?? ''}');
  if (url == null || !localHosts.contains(url.host)) return null;
  return (url.host, url.hasPort ? url.port : (url.scheme == 'https' ? 443 : 80));
}

/// `pi`'s loopback chat models (`~/.pi/agent/models.json`) and default provider/model
/// (`~/.pi/agent/settings.json`), using bounded `O_NOFOLLOW` regular-file reads.
({List<LocalModel> local, String? provider, String? model}) piModels(String home) {
  Map? read(String name) {
    final bytes = readRegularBytes(p.join(home, '.pi/agent', name), maxBytes: 1024 * 1024, follow: false);
    if (bytes == null) return null;
    try {
      final data = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      return data is Map ? data : null;
    } on FormatException {
      return null;
    }
  }

  final local = <LocalModel>[];
  final providers = read('models.json')?['providers'];
  if (providers is Map) {
    for (final e in providers.entries) {
      final provider = '${e.key}';
      final conf = e.value;
      if (conf is! Map || !_modelNameRe.hasMatch(provider)) continue;
      final where = _localUrl(conf['baseUrl']);
      if (where == null) continue;
      final seen = <String>{};
      final models = conf['models'];
      for (final m in models is List ? models : const []) {
        final id = m is Map ? '${m['id'] ?? ''}' : '$m';
        if (!_modelNameRe.hasMatch(id) || _notChatModelRe.hasMatch(id) || !seen.add(id)) continue;
        local.add((provider: provider, model: id, host: where.$1, port: where.$2));
      }
    }
  }
  final settings = read('settings.json');
  final provider = settings?['defaultProvider'];
  final model = settings?['defaultModel'];
  return (
    local: local.take(maxLocalModels).toList(),
    provider: provider is String && _modelNameRe.hasMatch(provider) ? provider : null,
    model: model is String && _modelNameRe.hasMatch(model) ? model : null,
  );
}

/// `pi`'s default model name (`~/.pi/agent/settings.json`), for labels only.
String? piDefaultModel(String home) => piModels(home).model;

/// `Hermes`'s default model (`~/.hermes/config.yaml`) and loopback location if configured.
({String? model, LocalModel? local}) hermesModel(String home) {
  final bytes = readRegularBytes(p.join(home, '.hermes/config.yaml'), maxBytes: 1024 * 1024, follow: false);
  if (bytes == null) return (model: null, local: null);
  String? model, provider;
  final apis = <String, String>{};
  final path = <(int, String)>[];
  final lineRe = RegExp(r'^(\s*)([A-Za-z0-9_.-]+):\s*(.*?)\s*$');
  for (final raw in utf8.decode(bytes, allowMalformed: true).split('\n')) {
    final line = raw.replaceAll('\t', '        ');
    final m = lineRe.firstMatch(line);
    if (m == null || line.trimLeft().startsWith('#')) continue;
    final indent = m[1]!.length;
    final key = m[2]!;
    var value = m[3]!;
    if (value.startsWith('"') || value.startsWith("'")) {
      final close = value.indexOf(value[0], 1);
      value = close > 0 ? value.substring(1, close) : value.substring(1);
    } else {
      final hash = value.indexOf(' #');
      if (hash >= 0) value = value.substring(0, hash).trimRight();
    }
    while (path.isNotEmpty && path.last.$1 >= indent) {
      path.removeLast();
    }
    final parents = [for (final (_, k) in path) k];
    if (parents.length == 1 && parents[0] == 'model') {
      if (key == 'default') model = value;
      if (key == 'provider') provider = value;
    } else if (parents.length == 2 && parents[0] == 'providers' && key == 'api') {
      apis[parents[1]] = value;
    }
    path.add((indent, key));
  }
  if (model == null || !_modelNameRe.hasMatch(model)) return (model: null, local: null);
  final where = provider != null && _modelNameRe.hasMatch(provider) ? _localUrl(apis[provider]) : null;
  return (
    model: model,
    local: where == null ? null : (provider: provider!, model: model, host: where.$1, port: where.$2),
  );
}

/// `Hermes`'s default model name (`~/.hermes/config.yaml`), for labels only.
String? hermesDefaultModel(String home) => hermesModel(home).model;

// --- Bounded loopback HTTP/1.0 JSON client -------------------------------------------------

/// Decodes a chunked HTTP transfer body with a chunk count cap; `null` if malformed.
Uint8List? unchunk(Uint8List payload, {int maxChunks = 4096}) {
  final out = BytesBuilder(copy: false);
  var pos = 0;
  for (var n = 0; n < maxChunks; n++) {
    var end = -1;
    for (var i = pos; i + 1 < payload.length; i++) {
      if (payload[i] == 13 && payload[i + 1] == 10) {
        end = i;
        break;
      }
    }
    if (end < 0) return null;
    final sizeText = latin1.decode(payload.sublist(pos, end)).split(';').first.trim();
    final size = int.tryParse(sizeText, radix: 16);
    if (size == null || size < 0) return null;
    if (size == 0) return out.takeBytes();
    final start = end + 2;
    if (start + 2 > payload.length || size > payload.length - start - 2) return null;
    if (payload[start + size] != 13 || payload[start + size + 1] != 10) return null;
    out.add(payload.sublist(start, start + size));
    pos = start + size + 2;
  }
  return null;
}

/// Sends one small bounded HTTP/1.0 JSON request to a loopback model server whose listening port
/// passes [trustPort] (default [portIsTrusted]). Returns decoded JSON (or `{}` on empty 2xx),
/// or `null` on any failure, timeout, oversize body, or untrusted port.
Future<Object?> localJson(
  String method,
  String host,
  int port,
  String path, [
  Object? body,
  Duration timeout = const Duration(seconds: 3),
  bool? Function(int port)? trustPort,
  int maxBytes = 1024 * 1024,
  Set<String> allowedHosts = localHosts,
  Future<void> Function(Socket socket, int port)? verifyPeer,
]) async {
  final trust = trustPort ?? portIsTrusted;
  if (!allowedHosts.contains(host) || port <= 0 || port >= 65536) return null;
  if (trust(port) != true) return null;
  final data = body == null ? const <int>[] : utf8.encode(jsonEncode(body));
  final hostHeader = host.contains(':') ? '[$host]' : host;
  final head =
      '$method $path HTTP/1.0\r\nHost: $hostHeader\r\nAccept: application/json\r\n'
      '${body == null ? '' : 'Content-Type: application/json\r\nContent-Length: ${data.length}\r\n'}'
      'Connection: close\r\n\r\n';
  final reply = BytesBuilder(copy: false);
  Socket? socket;
  var timedOut = false;
  try {
    final work = () async {
      final s = await Socket.connect(host, port, timeout: timeout);
      if (timedOut || trust(port) != true) {
        s.destroy();
        return;
      }
      socket = s;
      if (verifyPeer != null) {
        await verifyPeer(s, port);
        if (timedOut) {
          s.destroy();
          return;
        }
      }
      s.add([...utf8.encode(head), ...data]);
      await for (final chunk in s) {
        reply.add(chunk);
        if (reply.length > maxBytes) throw const FormatException('too large');
      }
    }();
    await work.timeout(timeout);
  } on Object {
    timedOut = true;
    socket?.destroy();
    return null;
  }
  socket?.destroy();
  try {
    final bytes = reply.takeBytes();
    var split = -1;
    for (var i = 0; i + 3 < bytes.length; i++) {
      if (bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10) {
        split = i;
        break;
      }
    }
    if (split < 0) return null;
    final lines = latin1.decode(bytes.sublist(0, split)).split('\r\n');
    final status = lines.first.split(' ');
    if (status.length < 2 || !status[0].startsWith('HTTP/1.')) return null;
    final code = int.tryParse(status[1]);
    if (code == null || code < 200 || code >= 300) return null;
    var payload = bytes.sublist(split + 4);
    if (lines.skip(1).any(
          (l) => l.toLowerCase().startsWith('transfer-encoding:') && l.toLowerCase().contains('chunked'),
        )) {
      final un = unchunk(payload);
      if (un == null) return null;
      payload = un;
    }
    final text = utf8.decode(payload, allowMalformed: true);
    if (text.trim().isEmpty) return const <String, dynamic>{};
    return jsonDecode(text);
  } on Object {
    return null;
  }
}

/// `(kind, loaded?)` of a loopback model on its server: `'llama'` (`llama.cpp` router) or
/// `'ollama'`; `loaded` is `null` when unknown.
Future<(String?, bool?)> localState(LocalModel m, {bool? Function(int port)? trustPort}) async {
  final routed = await localJson('GET', m.host, m.port, '/models', null, const Duration(seconds: 3), trustPort);
  if (routed is Map &&
      routed['data'] is List &&
      (routed['data'] as List).any((e) => e is Map && e.containsKey('status'))) {
    final entry = (routed['data'] as List).whereType<Map>().where((e) => e['id'] == m.model).firstOrNull;
    if (entry == null) return ('llama', null);
    final status = entry['status'];
    final value = status is Map ? status['value'] : status;
    return ('llama', value is String ? const {'loaded', 'loading', 'sleeping'}.contains(value) : null);
  }
  final running = await localJson('GET', m.host, m.port, '/api/ps', null, const Duration(seconds: 3), trustPort);
  if (running is Map && running['models'] is List) {
    final names = {for (final e in (running['models'] as List).whereType<Map>()) '${e['name'] ?? e['model'] ?? ''}'};
    return ('ollama', names.contains(m.model) || names.contains('${m.model}:latest'));
  }
  return (null, null);
}

/// Probes loopback (`127.0.0.1`), UID-verified model servers (`llama-server`, LM Studio, Ollama)
/// in parallel, deduplicated and capped at [limit] per tier (first-tier servers first, Ollama
/// second).
///
/// Only loadable models ([localServerModelLoadable]) become helpers. When [filterOllamaCloud] is
/// `true`, Ollama cloud models are returned with `signed_in: false` and `kind: 'cloud'` (via
/// [ollamaHelperState]).
Future<List<Map<String, dynamic>>> discoverDirectLocalModels({
  List<DirectLocalServer> servers = directLocalServers,
  bool? Function(int port)? trustPort,
  Duration timeout = localProbeTimeout,
  int limit = maxLocalModels,
  bool filterOllamaCloud = false,
  String appName = 'Maprisma',
  String language = 'en',
  AskMessageFormatter? fmt,
  void Function(DirectLocalServer server)? onNoLoadableModels,
}) async {
  final format = fmt ?? askFormatterFor(language);
  final trust = trustPort ?? portIsTrusted;
  final responses = await Future.wait([
    for (final s in servers)
      () async {
        if (trust(s.port) != true) return (s, null as Object?);
        final res = await localJson(
          'GET',
          localHost,
          s.port,
          s.listPath,
          null,
          timeout,
          trust,
          maxLocalProbeBytes,
          const {localHost},
        );
        return (s, res);
      }(),
  ]);
  final seenIds = <String>{};
  final seenPortModel = <String>{};
  final out = <Map<String, dynamic>>[];
  final perTier = <bool, int>{false: 0, true: 0};
  final ordered = [
    for (final r in responses)
      if (!r.$1.isOllama) r,
    for (final r in responses)
      if (r.$1.isOllama) r,
  ];
  for (final (s, res) in ordered) {
    if (res is! Map) continue;
    final rawList = s.isOllama ? res['models'] : res['data'];
    if (rawList is! List) continue;
    final rows = s.isOllama ? rawList.whereType<Map>().toList() : loadableLocalServerModels(rawList);
    if (s.idPrefix == 'llama' && localServerModelsState(rawList) == LocalServerModels.notLoadable) {
      onNoLoadableModels?.call(s);
    }
    for (final item in rows) {
      if (perTier[s.isOllama]! >= limit) break;
      final id = s.isOllama ? '${item['name'] ?? item['model'] ?? ''}'.trim() : '${item['id'] ?? ''}'.trim();
      if (!isValidLocalChatModel(id)) continue;
      final helperId = '${s.idPrefix}:$id';
      if (helperId.length > 160) continue;
      if (!seenIds.add(helperId) || !seenPortModel.add('${s.port}|$id')) continue;
      if (s.isOllama && filterOllamaCloud) {
        out.add(ollamaHelperState(id, item, appName: appName, language: language, fmt: format, port: s.port));
      } else {
        out.add({
          'id': helperId,
          'name': '${s.label} · $id',
          'installed': true,
          'signed_in': true,
          'local': false,
          'server': s.label,
          'address': '$localHost:${s.port}',
          'login': '',
          'note': format('{0} model at {1}.', [s.label, '$localHost:${s.port}']),
          'verified': true,
        });
      }
      perTier[s.isOllama] = perTier[s.isOllama]! + 1;
    }
  }
  return out;
}
