/// Canonical Ask AI helper definitions, error hierarchy, discovery, and 3-state app AI settings.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../errors/errors.dart' show MaprismaErrorLike;
import '../files/private_files.dart' show whichCommand;
import 'ask_strings.dart';
import 'helpers_catalog.dart';
import 'local_servers.dart';
import 'shared_ai.dart';

/// A short user-facing reason why an Ask did not produce an answer.
class AskError implements Exception, MaprismaErrorLike {
  AskError(this.message, {this.code = 'ask_error'});

  final String message;

  @override
  final String code;

  @override
  String? get userMessage => message;

  @override
  String toString() => message;
}

/// The chosen helper is not installed, not signed in, or its model server is not running.
class HelperUnavailable extends AskError {
  HelperUnavailable(
    this.helper, {
    String? message,
    this.helperId = '',
    super.code = 'helper_unavailable',
  }) : super(message ?? '$helper is not available');

  /// Display name of the unavailable helper.
  final String helper;

  final String helperId;
}

/// A helper or model (such as an Ollama cloud model) is not local when a local-only policy applies.
class HelperNotLocal extends HelperUnavailable {
  HelperNotLocal(
    super.helper, {
    super.message,
    super.helperId,
    super.code = 'helper_not_local',
  });
}

/// The active helper or model changed mid-session.
class HelperChanged extends AskError {
  HelperChanged(
    this.helper, {
    String? message,
    super.code = 'helper_changed',
  }) : super(message ?? 'the AI helper changed to $helper');

  /// Display name of the helper that would now be used.
  final String helper;
}

/// One CLI helper: how it runs without tools, how sign-in is recognised, and optional jail/web config.
typedef Helper = ({
  String id,
  String name,
  List<String> argv,
  List<String> files,
  List<String> env,
  String login,
  String note,
  ({List<String> fresh, List<String> keep})? jail,
  ({List<String> off, List<String> on})? web,
  CatalogHelper? catalog,
  bool verified,
});

/// Codex features disabled for an Ask: shell/exec/code-mode/browser/computer-use/MCP/hooks.
const codexOff = <String>[
  'shell_tool',
  'unified_exec',
  'shell_snapshot',
  'code_mode_host',
  'view_image',
  'image_generation',
  'browser_use',
  'computer_use',
  'multi_agent',
  'sleep_tool',
  'goals',
  'tool_suggest',
  'apps',
  'plugins',
  'hooks',
];

/// API key variables forwarded to a catalog helper (no other provider's key reaches it).
const catalogEnv = <String, List<String>>{
  'gemini': [
    'GEMINI_API_KEY',
    'GOOGLE_API_KEY',
    'GOOGLE_CLOUD_PROJECT',
    'GOOGLE_CLOUD_LOCATION',
    'GOOGLE_GENAI_USE_VERTEXAI',
  ],
  'agy': ['GEMINI_API_KEY', 'GOOGLE_API_KEY'],
  'cursor-agent': ['CURSOR_API_KEY'],
  'copilot': ['COPILOT_GITHUB_TOKEN', 'GH_TOKEN', 'GITHUB_TOKEN'],
  'grok': ['XAI_API_KEY', 'GROK_API_KEY'],
  'omp': ['ANTHROPIC_API_KEY', 'OPENAI_API_KEY', 'GEMINI_API_KEY', 'OPENROUTER_API_KEY'],
  'openclaw': ['ANTHROPIC_API_KEY', 'OPENAI_API_KEY', 'OPENROUTER_API_KEY'],
};

/// Wraps a [CatalogHelper] entry into a [Helper].
Helper catalogAskHelper(CatalogHelper e) => (
  id: e.id,
  name: e.name,
  argv: e.argv,
  files: const [],
  env: catalogEnv[e.id] ?? const [],
  login: '',
  note: '',
  jail: null,
  web: null,
  catalog: e,
  verified: e.verified,
);

/// Built-in hardened CLI helpers (Claude Code, Codex in bubblewrap, pi, Hermes).
List<Helper> ownAskHelpers({
  String appName = 'Maprisma',
  String language = 'en',
  AskMessageFormatter? fmt,
}) {
  final format = fmt ?? askFormatterFor(language);
  return [
    (
      id: 'claude',
      name: 'Claude Code',
      argv: [
        'claude',
        '-p',
        '--tools',
        '',
        '--strict-mcp-config',
        '--no-session-persistence',
        '--disable-slash-commands',
        '--output-format',
        'text',
        '--settings',
        '{"disableAllHooks": true}',
      ],
      files: ['.claude/.credentials.json'],
      env: ['ANTHROPIC_API_KEY'],
      login: 'claude auth login',
      note: format('No tools: it only reads what {0} sends.', [appName]),
      jail: null,
      web: (off: ['--tools', ''], on: ['--tools', 'WebSearch,WebFetch', '--allowedTools', 'WebSearch,WebFetch']),
      catalog: null,
      verified: true,
    ),
    (
      id: 'codex',
      name: 'Codex',
      argv: [
        'codex',
        'exec',
        '--sandbox',
        'read-only',
        '--skip-git-repo-check',
        '--ephemeral',
        '--ignore-user-config',
        '--ignore-rules',
        '-c',
        'web_search="disabled"',
        for (final feature in codexOff) ...['--disable', feature],
        '--output-last-message',
        '{answer}',
        '-',
      ],
      files: ['.codex/auth.json'],
      env: ['OPENAI_API_KEY'],
      login: 'codex login',
      note: format('Read-only sandbox, inside a bubblewrap jail that shows it none of your files.', const []),
      jail: (fresh: ['.codex'], keep: ['.codex/auth.json']),
      web: null,
      catalog: null,
      verified: true,
    ),
    (
      id: 'pi',
      name: 'pi',
      argv: [
        'pi',
        '-p',
        '--no-session',
        '--no-tools',
        '--no-mcp',
        '--no-extensions',
        '--no-context-files',
        '--no-approve',
      ],
      files: ['.pi/agent/auth.json'],
      env: ['ANTHROPIC_API_KEY', 'OPENAI_API_KEY', 'GEMINI_API_KEY'],
      login: 'pi',
      note: format('No tools, MCP servers, extensions or project files.', const []),
      jail: null,
      web: null,
      catalog: null,
      verified: true,
    ),
    (
      id: 'hermes',
      name: 'Hermes',
      argv: ['hermes', 'chat', '--query-file', '-', '--oneshot', '-t', 'todo', '--ignore-rules'],
      files: ['.hermes/auth.json'],
      env: ['OPENROUTER_API_KEY', 'ANTHROPIC_API_KEY', 'OPENAI_API_KEY'],
      login: 'hermes',
      note: format('Only its in-memory task list: no files, terminal, web or MCP.', const []),
      jail: null,
      web: null,
      catalog: null,
      verified: true,
    ),
  ];
}

/// Merges [ownAskHelpers] with every `ask`-capable helper in [catalog] in catalog order.
List<Helper> askHelpersFrom(
  HelpersCatalog catalog, {
  String appName = 'Maprisma',
  String language = 'en',
  AskMessageFormatter? fmt,
  List<Helper>? own,
}) {
  final builtIn = own ?? ownAskHelpers(appName: appName, language: language, fmt: fmt);
  final out = <Helper>[
    for (final e in catalog.helpers) builtIn.where((h) => h.id == e.id).firstOrNull ?? catalogAskHelper(e),
  ];
  for (final h in builtIn) {
    if (!out.any((o) => o.id == h.id)) out.add(h);
  }
  return out;
}

/// Default helper list from the active [helpersCatalog].
List<Helper> askHelpers({String appName = 'Maprisma', String language = 'en', AskMessageFormatter? fmt}) =>
    askHelpersFrom(helpersCatalog(), appName: appName, language: language, fmt: fmt);

/// Looks up the [Helper] for [id] (handling `pi:<provider>/<model>` -> `pi`).
Helper? askHelperFor(String id, {List<Helper>? helpers}) {
  final base = id.startsWith('pi:') ? 'pi' : id;
  final list = helpers ?? askHelpers();
  for (final h in list) {
    if (h.id == base) return h;
  }
  return null;
}

/// Whether [helperId] supports web search tools (`Helper.web != null`).
bool canSearchWeb(String helperId, {List<Helper>? helpers}) => askHelperFor(helperId, helpers: helpers)?.web != null;

/// Replaces [Helper.web]'s `off` slice in [argv] with `on` (unchanged if absent).
List<String> withWebTools(Helper helper, List<String> argv) {
  final web = helper.web;
  if (web == null) return argv;
  for (var i = 0; i + web.off.length <= argv.length; i++) {
    var match = true;
    for (var j = 0; j < web.off.length && match; j++) {
      match = argv[i + j] == web.off[j];
    }
    if (match) return [...argv.sublist(0, i), ...web.on, ...argv.sublist(i + web.off.length)];
  }
  return argv;
}

/// Loopback [LocalModel] configured for `pi` / `pi:<provider>/<model>` / `hermes`, else `null`.
LocalModel? localModelOf(String? helperId, String home) {
  if (helperId == null) return null;
  if (helperId == 'pi' || helperId.startsWith('pi:')) {
    final pi = piModels(home);
    if (helperId == 'pi') {
      return pi.local.where((m) => m.provider == pi.provider && m.model == pi.model).firstOrNull;
    }
    return pi.local.where((m) => localHelperId(m) == helperId).firstOrNull;
  }
  if (helperId == 'hermes') return hermesModel(home).local;
  return null;
}

/// Whether [helperId] is sealed (no tools / read-only jailed sandbox): `llama:`/`lmstudio:`/
/// `ollama:` direct chat servers and built-in hardened helpers (`claude`, `codex`, `pi`, `hermes`).
/// External catalog helpers return `false` (fail closed).
bool isAskHelperSealed(String helperId, {List<Helper>? helpers}) {
  if (isLocalServerHelperId(helperId) || isOllamaServerHelperId(helperId)) return true;
  final h = askHelperFor(helperId, helpers: helpers);
  if (h == null) return false;
  return h.catalog == null;
}

/// Where a question to helper [h] is sent (its name, plus loopback address for model servers).
String helperDestination(Map h, {String language = 'en', AskMessageFormatter? fmt}) {
  final format = fmt ?? askFormatterFor(language);
  final address = h['address'];
  return address is String && address.isNotEmpty
      ? format('{0} at {1}', [h['name'], address])
      : '${h['name']}';
}

/// Standard forwarding warning for helper [h].
String helperForwardingWarning(
  Map h, {
  String appName = 'Maprisma',
  String language = 'en',
  AskMessageFormatter? fmt,
}) {
  final format = fmt ?? askFormatterFor(language);
  return format(
    '{0} may pass your question on to other services (for example a cloud model); {1} cannot check this.',
    [h['server'] ?? h['name'], appName],
  );
}

/// Discovers installed/signed-in CLI helpers and (optionally) direct loopback model servers
/// (`llama-server`, LM Studio, Ollama) and `pi` loopback models.
///
/// Always ordered in Automatic's tier order ([automaticSharedOrder]) when [orderAutomatically]
/// is `true`.
Future<List<Map<String, dynamic>>> discoverAskHelpers({
  required String home,
  required Map<String, String> environment,
  String appName = 'Maprisma',
  String language = 'en',
  AskMessageFormatter? fmt,
  List<Helper>? helpers,
  bool includeDirectLocalServers = false,
  List<DirectLocalServer> localServers = directLocalServers,
  bool includePiLocalModels = true,
  bool filterOllamaCloud = false,
  bool includeDestination = false,
  bool orderAutomatically = true,
  bool? Function(int port)? trustPort,
  Duration probeTimeout = localProbeTimeout,
  List<Map<String, dynamic>>? notReadyServers,
}) async {
  final format = fmt ?? askFormatterFor(language);
  final env = effectiveHelperEnvironment(environment, home: home);
  final all = helpers ?? askHelpers(appName: appName, language: language, fmt: format);
  final commands = {for (final h in all) h.argv.first}.toList();

  final directFuture = includeDirectLocalServers
      ? discoverDirectLocalModels(
          servers: localServers,
          trustPort: trustPort,
          timeout: probeTimeout,
          limit: maxLocalModels,
          filterOllamaCloud: filterOllamaCloud,
          appName: appName,
          language: language,
          fmt: format,
          onNoLoadableModels: notReadyServers == null
              ? null
              : (s) => notReadyServers.add(noModelsServer(s, home, env, language: language, fmt: format)),
        )
      : Future.value(const <Map<String, dynamic>>[]);

  final paths = await Future.wait([for (final c in commands) findHelperCommand(c, home, env)]);
  final directLocal = await directFuture;

  final found = <String, String?>{for (var i = 0; i < commands.length; i++) commands[i]: paths[i]};
  Future<bool> has(String program) async =>
      (found.containsKey(program) ? found[program] : found[program] = await findHelperCommand(program, home, env)) !=
      null;

  final jail = whichCommand('bwrap', env) != null;
  final pi = await has('pi') ? piModels(home) : null;
  final hermes = await has('hermes') ? hermesModel(home) : null;
  final piLocalDefault = pi != null && pi.local.any((m) => m.provider == pi.provider && m.model == pi.model);
  final bwrapNote = format('Needs bubblewrap (bwrap) to run jailed.', const []);

  final out = <Map<String, dynamic>>[...directLocal];
  for (final h in all) {
    final installed = await has(h.argv.first) && (jail || h.jail == null);
    final signedIn =
        h.catalog != null ||
        h.env.any((e) => (environment[e] ?? '').isNotEmpty) ||
        h.files.any(
          (f) => FileSystemEntity.typeSync(p.join(home, f), followLinks: false) != FileSystemEntityType.notFound,
        );
    var name = h.name;
    var hasLocalDefault = false;
    String? address;
    if (h.id == 'pi' && pi?.model != null) {
      name = 'pi · ${pi!.model}';
      hasLocalDefault = piLocalDefault;
      if (piLocalDefault) {
        final m = pi.local.firstWhere((x) => x.provider == pi.provider && x.model == pi.model);
        address = '${m.host}:${m.port}';
      }
    } else if (h.id == 'hermes' && hermes?.model != null) {
      name = 'Hermes · ${hermes!.model}';
      hasLocalDefault = hermes.local != null;
      if (hermes.local != null) address = '${hermes.local!.host}:${hermes.local!.port}';
    }
    final entry = <String, dynamic>{
      'id': h.id,
      'name': name,
      'installed': installed,
      'signed_in': installed && (signedIn || hasLocalDefault),
      // AI agents are never promised to be local (they can switch to online models under the same id).
      'local': false,
      'login': h.login,
      'note': h.jail != null && !jail && found[h.argv.first] != null ? bwrapNote : h.note,
      'verified': h.verified,
    };
    if (includeDestination) {
      entry['model_server'] = hasLocalDefault;
      entry['destination'] = address != null ? '$name ($address)' : name;
    }
    out.add(entry);
  }

  if (includePiLocalModels) {
    for (final m in pi?.local ?? const <LocalModel>[]) {
      if (m.provider == pi!.provider && m.model == pi.model) continue;
      final name = 'pi · ${m.model}';
      final entry = <String, dynamic>{
        'id': localHelperId(m),
        'name': name,
        'installed': true,
        'signed_in': true,
        'local': false,
        'login': '',
        'note': '',
        'verified': true,
      };
      if (includeDestination) {
        entry['model_server'] = true;
        entry['destination'] = '$name (${m.host}:${m.port})';
      }
      out.add(entry);
    }
  }

  return orderAutomatically ? automaticSharedOrder(out) : out;
}

// --- Shared 3-state per-app Ask AI settings ------------------------------------------------

/// Per-app Ask AI settings shared across Maprisma apps (`ai_enabled`, `ai_helper`, `ai_token_hint`).
final class AppAiSettings {
  const AppAiSettings({
    this.enabled,
    this.helper = '',
    this.tokenHint = true,
  });

  /// `null` = automatic (enabled while at least one helper is ready); `true`/`false` = explicit.
  final bool? enabled;

  /// `''` or `'auto'` = follow shared `maprisma-ai/settings.json`; otherwise an explicit helper id.
  final String helper;

  /// Whether to show the closable cloud-token notice banner.
  final bool tokenHint;

  factory AppAiSettings.fromJson(Object? json) {
    final map = json is Map ? json : const {};
    final enabledRaw = map['ai_enabled'];
    final helperRaw = map['ai_helper'];
    final hintRaw = map['ai_token_hint'];
    final helper = helperRaw is String && validSharedHelperId(helperRaw) ? helperRaw : '';
    return AppAiSettings(
      enabled: enabledRaw is bool ? enabledRaw : null,
      helper: helper,
      tokenHint: hintRaw is bool ? hintRaw : true,
    );
  }

  /// Effective enabled state given whether at least one helper is currently ready.
  bool isEffectiveEnabled({required bool anyReady}) => enabled ?? anyReady;

  /// Effective helper choice (`'auto'` or explicit id), falling back to [sharedChoice] when this
  /// app is set to follow shared settings.
  String effectiveHelperChoice(String sharedChoice) =>
      helper.isNotEmpty && helper != sharedHelperAuto ? helper : sharedChoice;

  /// Resolves the helper id to use against [readyIds], respecting [sharedChoice] and failing
  /// closed (`null`) if an explicit choice is not ready.
  String? resolveHelper(List<String> readyIds, {String sharedChoice = sharedHelperAuto}) =>
      resolveSharedHelper(effectiveHelperChoice(sharedChoice), readyIds);

  @override
  bool operator ==(Object other) =>
      other is AppAiSettings &&
      other.enabled == enabled &&
      other.helper == helper &&
      other.tokenHint == tokenHint;

  @override
  int get hashCode => Object.hash(enabled, helper, tokenHint);
}
