/// Hardened single-flight Ask AI runner: CLI agents (setsid + prlimit + bubblewrap jail +
/// bounded stdout/work dir) and direct loopback model-server chat (llama-server, LM Studio, Ollama).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../files/private_files.dart' show createPrivateTempDirectory, readRegularBytes, whichCommand;
import '../process/bounded.dart' show readBoundedText, runBounded;
import 'ask_helpers.dart';
import 'ask_strings.dart';
import 'helpers_catalog.dart';
import 'local_servers.dart';
import 'netlink_sock_diag.dart';

const askTimeout = Duration(seconds: 240);
const maxAnswerBytes = 256 * 1024;
const agentFileMax = 256 * 1024 * 1024;
const workMax = 64 * 1024 * 1024;
const jailTmpfs = 64 * 1024 * 1024;

/// Allowlisted environment variables forwarded to CLI helpers (no other provider's keys or
/// session secrets).
const askPassedEnv = <String>[
  'PATH',
  'LANG',
  'LC_ALL',
  'LC_MESSAGES',
  'LC_CTYPE',
  'TERM',
  'USER',
  'LOGNAME',
  'TZ',
  'HTTPS_PROXY',
  'HTTP_PROXY',
  'NO_PROXY',
  'ALL_PROXY',
  'https_proxy',
  'http_proxy',
  'no_proxy',
  'all_proxy',
  'SSL_CERT_FILE',
  'SSL_CERT_DIR',
];

/// Builds the minimal environment for running [h].
Map<String, String> helperEnv(Helper h, Map<String, String> environment, String home) => {
  for (final k in askPassedEnv)
    if (environment[k] != null) k: environment[k]!,
  'HOME': home,
  for (final k in h.env)
    if ((environment[k] ?? '').isNotEmpty) k: environment[k]!,
};

/// Resolves the real binary behind [command], resolving `mise` shims so bubblewrap does not need
/// writable `mise` state.
Future<String?> realBinary(String command, Map<String, String> environment) async {
  final found = whichCommand(command, environment);
  if (found == null) return null;
  String real;
  try {
    real = File(found).resolveSymbolicLinksSync();
  } on FileSystemException {
    return null;
  }
  if (p.basename(real) == 'mise') {
    final out = (await readBoundedText(
      [real, 'which', p.basename(command)],
      maxBytes: 4096,
      timeout: const Duration(seconds: 10),
      environment: environment,
      includeParentEnvironment: false,
    ))?.trim();
    if (out == null || out.isEmpty || !FileSystemEntity.isFileSync(out)) return null;
    try {
      return File(out).resolveSymbolicLinksSync();
    } on FileSystemException {
      return null;
    }
  }
  return real;
}

/// Wraps [argv] inside bubblewrap: read-only system, tmpfs empty home with only the helper's
/// `fresh` directories and `keep` auth files bound through, private [work] dir, no session bus.
Future<List<String>> jailArgv(
  Helper h,
  List<String> argv,
  String work,
  String home,
  Map<String, String> environment, {
  String language = 'en',
  AskMessageFormatter? fmt,
}) async {
  final format = fmt ?? askFormatterFor(language);
  final binary = await realBinary(argv.first, environment);
  if (binary == null) throw AskError(format('helper not found', const []));
  final bwrap = whichCommand('bwrap', environment);
  if (bwrap == null) throw AskError(format('bubblewrap (bwrap) is needed for this helper', const []));
  final jail = h.jail!;
  final args = <String>[
    bwrap,
    '--ro-bind',
    '/usr',
    '/usr',
    '--ro-bind',
    '/etc',
    '/etc',
    '--symlink',
    'usr/lib',
    '/lib',
    '--symlink',
    'usr/lib64',
    '/lib64',
    '--symlink',
    'usr/bin',
    '/bin',
    '--symlink',
    'usr/bin',
    '/sbin',
    '--unshare-pid',
    '--unshare-ipc',
    '--unshare-uts',
    '--unshare-cgroup-try',
    '--proc',
    '/proc',
    '--dev',
    '/dev',
    '--size',
    '$jailTmpfs',
    '--tmpfs',
    '/tmp',
    '--ro-bind-try',
    '/run/systemd/resolve',
    '/run/systemd/resolve',
    ..._resolvConfBind(),
    '--size',
    '$jailTmpfs',
    '--tmpfs',
    home,
    '--bind',
    work,
    work,
  ];
  if (p.isWithin(home, binary)) {
    final installs = p.join(home, '.local/share/mise/installs');
    var root = p.isWithin(installs, binary) ? installs : p.dirname(binary);
    final private = [for (final name in [...jail.fresh, ...jail.keep]) p.join(home, name)];
    if (p.equals(root, home) ||
        p.isWithin(root, home) ||
        private.any((f) => p.equals(root, f) || p.isWithin(f, root) || p.isWithin(root, f))) {
      root = binary;
    }
    args.addAll(['--ro-bind', root, root]);
  }
  for (final name in jail.fresh) {
    args.addAll(['--perms', '0700', '--dir', p.join(home, name)]);
  }
  for (final name in jail.keep) {
    final path = p.join(home, name);
    if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.file) {
      args.addAll(['--bind', path, path]);
    }
  }
  args.addAll(['--unsetenv', 'DBUS_SESSION_BUS_ADDRESS']);
  args.addAll([
    '--setenv',
    'HOME',
    home,
    '--die-with-parent',
    '--new-session',
    '--chdir',
    work,
    '--',
    binary,
    ...argv.skip(1),
  ]);
  return args;
}

List<String> _resolvConfBind() {
  try {
    final target = File('/etc/resolv.conf').resolveSymbolicLinksSync();
    if (!target.startsWith('/etc/') && !target.startsWith('/run/systemd/resolve/')) {
      return ['--ro-bind-try', target, target];
    }
  } on FileSystemException {
    // Missing or unreadable /etc/resolv.conf: leave default bindings.
  }
  return const [];
}

/// Removes an Ask's private temporary directory (restoring owner permissions first so overlayfs
/// `000` work folders can be deleted cleanly). Never throws.
Future<void> removeWork(String work) async {
  if (!work.startsWith('/') || FileSystemEntity.typeSync(work, followLinks: false) != FileSystemEntityType.directory) {
    return;
  }
  await runBounded(['chmod', '-R', 'u+rwx', '--', work], timeout: const Duration(seconds: 30));
  await runBounded(['rm', '-rf', '--', work], timeout: const Duration(seconds: 30));
}

/// Total size of regular files under [folder] (never following symlinks), returning `workMax + 1`
/// if more than [maxEntries] entries exist.
Future<int> folderSize(String folder, {int maxEntries = 2000}) async {
  var total = 0;
  var seen = 0;
  final stack = [folder];
  while (stack.isNotEmpty) {
    try {
      await for (final e in Directory(stack.removeLast()).list(followLinks: false)) {
        if (++seen > maxEntries) return workMax + 1;
        if (e is Directory) {
          stack.add(e.path);
        } else if (e is File) {
          try {
            total += (await e.stat()).size;
          } on FileSystemException {
            continue;
          }
        }
      }
    } on FileSystemException {
      continue;
    }
  }
  return total;
}

/// Extracts the first balanced JSON object (`{...}`) from an AI reply, stripping optional
/// markdown code fences. Returns `null` if no valid JSON object is found.
Map<String, dynamic>? extractJsonObject(String text) {
  var s = text.trim();
  if (s.startsWith('```')) {
    final firstNl = s.indexOf('\n');
    if (firstNl >= 0) s = s.substring(firstNl + 1);
    final closeFence = s.lastIndexOf('```');
    if (closeFence >= 0) s = s.substring(0, closeFence);
    s = s.trim();
  }
  try {
    final direct = jsonDecode(s);
    if (direct is Map<String, dynamic>) return direct;
  } on FormatException {
    // Fall through to balanced-brace scan.
  }
  final start = s.indexOf('{');
  if (start < 0) return null;
  var depth = 0;
  var inString = false;
  var escaped = false;
  for (var i = start; i < s.length; i++) {
    final ch = s.codeUnitAt(i);
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (ch == 0x5c /* \ */) {
        escaped = true;
      } else if (ch == 0x22 /* " */) {
        inString = false;
      }
    } else if (ch == 0x22) {
      inString = true;
    } else if (ch == 0x7b /* { */) {
      depth++;
    } else if (ch == 0x7d /* } */) {
      depth--;
      if (depth == 0) {
        try {
          final parsed = jsonDecode(s.substring(start, i + 1));
          return parsed is Map<String, dynamic> ? parsed : null;
        } on FormatException {
          return null;
        }
      }
    }
  }
  return null;
}

/// Cancellable handle for one Ask ([AskRunner.begin] … [AskRunner.end]).
///
/// A [AskRunner.cancel] while nothing is running is ignored, so it never cancels a future Ask.
final class AskSession {
  AskSession();
  var _cancelled = false;
  bool get cancelled => _cancelled;
  void markCancelled() => _cancelled = true;
}

/// Interface implemented by [AskRunner] and `FakeAskRunner` (in `testing.dart`).
abstract interface class AskRunnerApi {
  bool get busy;
  AskSession begin();
  void end(AskSession session);
  void cancel();
  Future<String> run(
    String helperId,
    String prompt, {
    Duration timeout = askTimeout,
    bool web = false,
    AskSession? session,
    double? temperature,
    Map<String, dynamic>? jsonSchema,
    String jsonSchemaName = 'answer',
  });
  Future<List<String>> release({String? keep});
}

/// Runs one Ask at a time: hardened CLI helpers (`setsid`, `prlimit --fsize`, bubblewrap jail,
/// private `0700` work dir, bounded stdout/stderr) and direct loopback model-server chat
/// (`llama-server`, LM Studio, Ollama).
class AskRunner implements AskRunnerApi {
  AskRunner({
    required this.home,
    required this.environment,
    this.tempPrefix = 'maprisma-ask-',
    this.appName = 'Maprisma',
    this.language = 'en',
    this.fmt,
    this.helpers,
    this.localServers = directLocalServers,
    this.enableDirectLocalLlm = true,
    this.rejectOllamaCloud = false,
    this.trustPort,
    this.verifyPeer,
    this.debugLocalLlmPort,
  });

  final String home;
  final Map<String, String> environment;
  final String tempPrefix;
  final String appName;
  final String language;
  final AskMessageFormatter? fmt;
  final List<Helper>? helpers;
  final List<DirectLocalServer> localServers;
  final bool enableDirectLocalLlm;
  final bool rejectOllamaCloud;
  final bool? Function(int port)? trustPort;
  final Future<void> Function(Socket socket, int port)? verifyPeer;

  /// Tests only: overrides the loopback port for direct model-server requests.
  final int? debugLocalLlmPort;

  Process? _running;
  Socket? _activeSocket;
  Completer<void>? _drainCancel;
  AskSession? _session;
  var _busy = false;

  /// Models loaded by an Ask: `localKey -> (LocalModel, serverKind)`.
  final owned = <String, (LocalModel, String?)>{};
  Future<void> _unloading = Future.value();

  AskMessageFormatter get _format => fmt ?? askFormatterFor(language);
  bool get _cancelled => _session?._cancelled ?? false;

  @override
  bool get busy => _busy;

  @override
  AskSession begin() {
    if (_busy) throw AskError(_format('another Ask is running', const []));
    _busy = true;
    return _session = AskSession();
  }

  @override
  void end(AskSession session) {
    if (!identical(_session, session)) return;
    _session = null;
    _busy = false;
  }

  @override
  void cancel() {
    _session?.markCancelled();
    final proc = _running;
    if (proc != null) _killGroup(proc);
    _activeSocket?.destroy();
    _activeSocket = null;
    final dc = _drainCancel;
    if (dc != null && !dc.isCompleted) dc.complete();
  }

  static void _killGroup(Process proc) {
    if (killProcessGroup(proc.pid, 9) != 0) proc.kill(ProcessSignal.sigkill);
  }

  @override
  Future<String> run(
    String helperId,
    String prompt, {
    Duration timeout = askTimeout,
    bool web = false,
    AskSession? session,
    double? temperature,
    Map<String, dynamic>? jsonSchema,
    String jsonSchemaName = 'answer',
  }) async {
    final own = session == null;
    final current = session ?? begin();
    if (!identical(current, _session)) throw AskError(_format('another Ask is running', const []));
    try {
      if (current.cancelled) throw AskError(_format('cancelled', const []));

      if (enableDirectLocalLlm) {
        final direct = parseDirectLocalHelper(helperId, servers: localServers);
        if (direct != null) {
          return await _runDirectLocalLlm(
            direct.$1,
            direct.$2,
            prompt,
            timeout,
            temperature: temperature,
            jsonSchema: jsonSchema,
            jsonSchemaName: jsonSchemaName,
          );
        }
      }

      final helperList = helpers ?? askHelpers(appName: appName, language: language, fmt: _format);
      final helper = askHelperFor(helperId, helpers: helperList);
      if (helper == null) throw AskError(_format('unknown helper', const []));
      final local = localModelOf(helperId, home);
      if (helper.id == 'pi' && helperId != 'pi' && local == null) {
        throw AskError(_format('unknown helper', const []));
      }

      final extra = <String>[];
      bool? before;
      if (local != null) {
        await _unloading;
        before = await portOpen(local.host, local.port) ? (await localState(local, trustPort: trustPort)).$2 : false;
        if (before == false) owned.putIfAbsent(localKey(local), () => (local, null));
        try {
          await ensureLocalServer(local);
        } on AskError {
          await _remember(local, before);
          rethrow;
        }
        if (helper.id == 'pi') extra.addAll(['--offline', '--provider', local.provider, '--model', local.model]);
      }

      try {
        return await _runHelper(helper, extra, prompt, timeout, web: web && helper.web != null);
      } finally {
        if (local != null) await _remember(local, before);
      }
    } finally {
      if (own) end(current);
    }
  }

  Future<String> _runDirectLocalLlm(
    DirectLocalServer server,
    String model,
    String prompt,
    Duration timeout, {
    double? temperature,
    Map<String, dynamic>? jsonSchema,
    String jsonSchemaName = 'answer',
  }) async {
    await _unloading;
    if (_cancelled) throw AskError(_format('cancelled', const []));
    final port = debugLocalLlmPort ?? server.port;
    final trust = trustPort ?? portIsTrusted;
    final trusted = trust(port);
    if (trusted == false) {
      throw AskError(_format('port {0} is not your model server: not used', [port]));
    }
    if (trusted != true) {
      throw HelperUnavailable(
        server.label,
        message: _format('{0} is not running', [server.label]),
        helperId: '${server.idPrefix}:$model',
      );
    }

    if (server.isOllama && rejectOllamaCloud) {
      if (ollamaCloudName(model)) {
        throw HelperNotLocal(
          'Ollama · $model',
          message: _format('Ollama runs this model in the cloud: {0} does not use it.', [appName]),
          helperId: 'ollama:$model',
        );
      }
      final show = await localJson(
        'POST',
        localHost,
        port,
        '/api/show',
        {'model': model},
        const Duration(seconds: 3),
        trustPort,
        maxLocalProbeBytes,
        const {localHost},
        verifyPeer,
      );
      if (_cancelled) throw AskError(_format('cancelled', const []));
      if (!ollamaShowIsLocal(model, show)) {
        throw HelperNotLocal(
          'Ollama · $model',
          message: _format('Ollama runs this model in the cloud: {0} does not use it.', [appName]),
          helperId: 'ollama:$model',
        );
      }
    }

    final payload = server.isOllama
        ? <String, dynamic>{
            'model': model,
            'stream': false,
            'format': ?jsonSchema,
            if (temperature != null) 'options': {'temperature': temperature},
            'messages': [
              {'role': 'user', 'content': prompt},
            ],
          }
        : <String, dynamic>{
            'model': model,
            'stream': false,
            'temperature': temperature ?? 0.2,
            if (jsonSchema != null)
              'response_format': {
                'type': 'json_schema',
                'json_schema': {
                  'name': _schemaNameRe.hasMatch(jsonSchemaName) ? jsonSchemaName : 'answer',
                  'strict': true,
                  'schema': jsonSchema,
                },
              },
            'messages': [
              {'role': 'user', 'content': prompt},
            ],
          };

    final data = utf8.encode(jsonEncode(payload));
    final head =
        'POST ${server.chatPath} HTTP/1.0\r\nHost: $localHost\r\nAccept: application/json\r\n'
        'Content-Type: application/json\r\nContent-Length: ${data.length}\r\n'
        'Connection: close\r\n\r\n';
    final reply = BytesBuilder(copy: false);
    Socket? socket;
    try {
      final s = await Socket.connect(localHost, port, timeout: const Duration(seconds: 5));
      if (_cancelled) {
        s.destroy();
        throw AskError(_format('cancelled', const []));
      }
      if (trust(port) != true) {
        s.destroy();
        throw AskError(_format('port {0} is not your model server: not used', [port]));
      }
      socket = _activeSocket = s;
      if (verifyPeer != null) {
        try {
          await verifyPeer!(s, port).timeout(const Duration(seconds: 5));
        } on AskError {
          s.destroy();
          if (_cancelled) throw AskError(_format('cancelled', const []));
          rethrow;
        } on Object catch (e) {
          s.destroy();
          if (_cancelled) throw AskError(_format('cancelled', const []));
          throw AskError('$e');
        }
        if (_cancelled) {
          s.destroy();
          throw AskError(_format('cancelled', const []));
        }
      }
      s.add([...utf8.encode(head), ...data]);
      await () async {
        await for (final chunk in s) {
          if (_cancelled) throw AskError(_format('cancelled', const []));
          reply.add(chunk);
          if (reply.length > maxAnswerBytes * 2) throw AskError(_format('the answer is too long', const []));
        }
      }().timeout(timeout, onTimeout: () => throw AskError(_format('no answer in time', const [])));
    } on AskError {
      rethrow;
    } on Object catch (e) {
      if (_cancelled) throw AskError(_format('cancelled', const []));
      throw AskError(_format('{0} request failed: {1}', [server.label, '$e']));
    } finally {
      socket?.destroy();
      _activeSocket = null;
    }

    if (_cancelled) throw AskError(_format('cancelled', const []));
    Object? decoded;
    try {
      final bytes = reply.takeBytes();
      var split = -1;
      for (var i = 0; i + 3 < bytes.length; i++) {
        if (bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10) {
          split = i;
          break;
        }
      }
      if (split < 0) throw AskError(_format('invalid reply from {0}', [server.label]));
      final lines = latin1.decode(bytes.sublist(0, split)).split('\r\n');
      final status = lines.first.split(' ');
      final code = status.length >= 2 ? int.tryParse(status[1]) : null;
      if (code == null || code < 200 || code >= 300) {
        throw AskError(_format('{0} returned HTTP {1}', [server.label, code ?? 'error']));
      }
      var body = bytes.sublist(split + 4);
      if (lines.skip(1).any(
            (l) => l.toLowerCase().startsWith('transfer-encoding:') && l.toLowerCase().contains('chunked'),
          )) {
        final un = unchunk(body);
        if (un == null) throw AskError(_format('invalid reply from {0}', [server.label]));
        body = un;
      }
      decoded = jsonDecode(utf8.decode(body, allowMalformed: true));
    } on AskError {
      rethrow;
    } on Object {
      throw AskError(_format('invalid reply from {0}', [server.label]));
    }
    if (decoded is! Map) throw AskError(_format('invalid reply from {0}', [server.label]));
    String? content;
    if (server.isOllama) {
      final msg = decoded['message'];
      if (msg is Map && msg['content'] is String) content = msg['content'] as String;
    } else {
      final choices = decoded['choices'];
      if (choices is List && choices.isNotEmpty && choices.first is Map) {
        final msg = (choices.first as Map)['message'];
        if (msg is Map && msg['content'] is String) content = msg['content'] as String;
      }
    }
    if (content == null || content.trim().isEmpty) {
      throw AskError(_format('empty reply from {0}', [server.label]));
    }
    if (utf8.encode(content).length > maxAnswerBytes) {
      throw AskError(_format('the answer is too long', const []));
    }
    return content;
  }

  Future<void> _remember(LocalModel m, bool? before) async {
    if (before != false) return;
    final (kind, now) = await localState(m, trustPort: trustPort);
    final key = localKey(m);
    if (kind != null && now == true) {
      owned[key] = (m, kind);
    } else if (owned[key]?.$2 == null) {
      owned.remove(key);
    }
  }

  @override
  Future<List<String>> release({String? keep}) {
    final done = <String>[];
    final job = _unloading.then((_) async {
      if (_busy) return;
      for (final e in owned.entries.toList()) {
        if (_busy) return;
        if (e.key == keep) continue;
        final m = e.value.$1;
        final kind = e.value.$2 ?? (await localState(m, trustPort: trustPort)).$1;
        final reply = switch (kind) {
          'llama' => await localJson(
            'POST',
            m.host,
            m.port,
            '/models/unload',
            {'model': m.model},
            const Duration(seconds: 3),
            trustPort,
          ),
          'ollama' => await localJson(
            'POST',
            m.host,
            m.port,
            '/api/generate',
            {'model': m.model, 'prompt': '', 'keep_alive': 0},
            const Duration(seconds: 3),
            trustPort,
          ),
          _ => null,
        };
        if (reply != null) {
          owned.remove(e.key);
          done.add(e.key);
        }
      }
    });
    _unloading = job.catchError((_) {});
    return job.then((_) => done, onError: (_) => done);
  }

  /// Ensures [m]'s loopback server is already listening and trusted; never starts a model server.
  Future<void> ensureLocalServer(LocalModel m) async {
    if (localHosts.contains(m.host) && await portOpen(m.host, m.port)) {
      if ((trustPort ?? portIsTrusted)(m.port) != true) {
        throw AskError(_format('port {0} is not your model server: not used', [m.port]));
      }
      return;
    }
    if (m.port == ollamaPort || m.provider.toLowerCase().contains('ollama')) {
      throw HelperUnavailable('Ollama', message: _format('Ollama is not running', const []));
    }
    final host = m.host.contains(':') ? '[${m.host}]' : m.host;
    throw HelperUnavailable(
      '$host:${m.port}',
      message: _format('the model server at {0} is not running', ['$host:${m.port}']),
    );
  }

  Future<String> _runHelper(
    Helper helper,
    List<String> extra,
    String prompt,
    Duration timeout, {
    bool web = false,
  }) async {
    final env = effectiveHelperEnvironment(environment, home: home);
    final setsid = whichCommand('setsid', env);
    final prlimit = whichCommand('prlimit', env);
    if (setsid == null || prlimit == null) {
      throw AskError(_format('setsid and prlimit (util-linux) are needed', const []));
    }
    final binary = await findHelperCommand(helper.argv.first, home, env);
    if (binary == null) {
      throw HelperUnavailable(helper.name, message: _format('not installed', const []), helperId: helper.id);
    }
    final catalog = helper.catalog;
    final usesAnswerFile = catalog == null && helper.argv.contains('{answer}');
    final work = createPrivateTempDirectory(prefix: tempPrefix).path;
    final answerFile = p.join(work, 'answer.txt');
    Process? process;
    var reaped = false;
    try {
      List<String> argv;
      if (catalog != null) {
        try {
          argv = catalogAskArgv(catalog, binary);
        } on ArgumentError {
          throw AskError(_format('this helper cannot read the question from stdin', const []));
        }
      } else {
        argv = [
          binary,
          ...[for (final a in helper.argv) a == '{answer}' ? answerFile : a].skip(1),
          ...extra,
        ];
        if (web) argv = withWebTools(helper, argv);
        if (helper.jail != null) {
          argv = await jailArgv(helper, argv, work, home, env, language: language, fmt: _format);
        }
      }
      final full = [setsid, '-w', prlimit, '--fsize=$agentFileMax:$agentFileMax', '--', ...argv];
      if (_cancelled) throw AskError(_format('cancelled', const []));
      process = _running = await Process.start(
        full.first,
        full.sublist(1),
        workingDirectory: work,
        environment: helperEnv(helper, env, home),
        includeParentEnvironment: false,
      );
      final proc = process;
      if (_cancelled) {
        _killGroup(proc);
        await proc.exitCode;
        reaped = true;
        throw AskError(_format('cancelled', const []));
      }
      final out = BytesBuilder(copy: false);
      var errTail = <int>[];
      var errBytes = 0;
      var tooLong = false;
      final outSub = proc.stdout.listen((chunk) {
        if (out.length + chunk.length > maxAnswerBytes) {
          tooLong = true;
          _killGroup(proc);
        } else {
          out.add(chunk);
        }
      });
      final errSub = proc.stderr.listen((chunk) {
        errBytes += chunk.length;
        if (errBytes > maxAnswerBytes) {
          tooLong = true;
          _killGroup(proc);
          return;
        }
        errTail = [...errTail, ...chunk];
        if (errTail.length > 4096) errTail = errTail.sublist(errTail.length - 4096);
      });
      final outDone = outSub.asFuture<void>().catchError((_) {});
      final errDone = errSub.asFuture<void>().catchError((_) {});
      proc.stdin.done.ignore();
      try {
        proc.stdin.add(catalog != null ? catalogAskStdin(prompt, helper: catalog) : utf8.encode(prompt));
      } on Object {
        // Exit code reports failure.
      }
      unawaited(proc.stdin.close().catchError((_) {}));
      int? code;
      unawaited(
        proc.exitCode.then((c) {
          code = c;
          reaped = true;
        }),
      );
      final sw = Stopwatch()..start();
      while (code == null) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (code != null) break;
        if (_cancelled) {
          _killGroup(proc);
          await proc.exitCode;
          reaped = true;
          unawaited(outSub.cancel().catchError((_) {}));
          unawaited(errSub.cancel().catchError((_) {}));
          throw AskError(_format('cancelled', const []));
        }
        if (sw.elapsed > timeout) {
          _killGroup(proc);
          await proc.exitCode;
          reaped = true;
          unawaited(outSub.cancel().catchError((_) {}));
          unawaited(errSub.cancel().catchError((_) {}));
          throw AskError(_format('no answer in time', const []));
        }
        if (tooLong ||
            (usesAnswerFile && _fileSize(answerFile) > maxAnswerBytes) ||
            await folderSize(work) > workMax) {
          _killGroup(proc);
          await proc.exitCode;
          reaped = true;
          unawaited(outSub.cancel().catchError((_) {}));
          unawaited(errSub.cancel().catchError((_) {}));
          throw AskError(_format('the answer is too long', const []));
        }
      }
      // Kill any descendant left in the helper's process group so holding stdout cannot stall us.
      killProcessGroup(proc.pid, 9);
      final remaining = timeout - sw.elapsed;
      final drainCancel = _drainCancel = Completer<void>();
      if (_cancelled) drainCancel.complete();
      var drainTimedOut = false;
      try {
        await Future.any<void>([
          Future.wait([outDone, errDone]).then((_) {}),
          drainCancel.future,
        ]).timeout(
          remaining > Duration.zero ? remaining : Duration.zero,
          onTimeout: () {
            drainTimedOut = true;
          },
        );
      } finally {
        if (identical(_drainCancel, drainCancel)) _drainCancel = null;
      }
      if (_cancelled) {
        unawaited(outSub.cancel().catchError((_) {}));
        unawaited(errSub.cancel().catchError((_) {}));
        throw AskError(_format('cancelled', const []));
      }
      if (drainTimedOut) {
        unawaited(outSub.cancel().catchError((_) {}));
        unawaited(errSub.cancel().catchError((_) {}));
        throw AskError(_format('no answer in time', const []));
      }
      if (_cancelled) throw AskError(_format('cancelled', const []));
      if (tooLong || (usesAnswerFile && _fileSize(answerFile) > maxAnswerBytes)) {
        throw AskError(_format('the answer is too long', const []));
      }
      if (code != 0) {
        if (catalog != null) {
          final rawOut = utf8.decode(out.takeBytes(), allowMalformed: true);
          if (rawOut.trim().isNotEmpty) {
            try {
              catalogAskAnswer(catalog, rawOut);
            } on StateError catch (e) {
              throw AskError(_format('{0} gave no answer: {1}', [helper.name, e.message]));
            } on FormatException {
              // Fall through to stderr / exit code below.
            }
          }
        }
        var tail = utf8.decode(errTail, allowMalformed: true).trim();
        if (tail.length > 400) tail = tail.substring(tail.length - 400);
        throw AskError(tail.isEmpty ? _format('exit {0}', [code]) : tail);
      }
      String text;
      if (usesAnswerFile &&
          FileSystemEntity.typeSync(answerFile, followLinks: false) != FileSystemEntityType.notFound) {
        final bytes = readRegularBytes(answerFile, maxBytes: maxAnswerBytes, follow: false);
        if (bytes == null) {
          throw AskError(_format('the answer file is not a regular file within the size limit', const []));
        }
        text = utf8.decode(bytes, allowMalformed: true);
      } else {
        text = utf8.decode(out.takeBytes(), allowMalformed: true);
      }
      if (catalog != null) {
        try {
          text = catalogAskAnswer(catalog, text);
        } on StateError catch (e) {
          throw AskError(_format('{0} gave no answer: {1}', [helper.name, e.message]));
        } on FormatException {
          throw AskError(_format('{0} gave no answer: {1}', [helper.name, 'no result']));
        }
      }
      return text;
    } on ProcessException catch (e) {
      throw AskError(e.message);
    } finally {
      final proc = process;
      if (proc != null && !reaped) killProcessGroup(proc.pid, 9);
      _running = null;
      await removeWork(work);
    }
  }

  static final _schemaNameRe = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  static int _fileSize(String path) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return 0;
    if (type != FileSystemEntityType.file) return maxAnswerBytes + 1;
    try {
      return File(path).lengthSync();
    } on FileSystemException {
      return maxAnswerBytes + 1;
    }
  }
}
