/// Shared Desktop Compatibility evaluator and bounded local probes
/// (`pacman -Q` and `ldd /proc/self/exe`).
///
/// Pure evaluation functions match `maprisma-settings` so both Settings and every
/// standalone Maprisma app produce identical compatibility results.
library;

import 'dart:io' show Link;

import '../files/private_files.dart' show whichCommand;
import '../i18n/i18n.dart' show formatTemplate;
import '../process/bounded.dart' show readBoundedText;
import '../process/runner.dart';
import 'models.dart';

/// Public HTTPS advisory feed published by Maprisma on Netcup.
const defaultCompatFeedUrl = 'https://maprisma.com/api/compat.json';

/// Desktop and CachyOS/Arch runtime packages tracked for compatibility checks.
const compatTrackedPackages = <String>[
  'hyprland',
  'quickshell',
  'quickshell-git',
  'plasma-desktop',
  'kwin',
  'kglobalaccel',
  'cosmic-session',
  'cosmic-comp',
  'cosmic-panel',
  'cosmic-applets',
  'gtk3',
  'qt6-base',
  'wayland',
  'pipewire',
  'python',
  'icu',
  'openssl',
];

const _compatProbeTimeout = Duration(seconds: 2);
const _compatProbeMaxBytes = 256 * 1024;

final _ctrlChars = RegExp(r'[\x00-\x1f\x7f]');
final _validPacmanPkg = RegExp(r'^[a-z0-9@._+-]{1,128}$');

/// Callback signature for bounded subprocess execution (injectable in tests): stdout when the
/// exit code is in `okCodes` (empty: any), else `null`. New code passes a [ProcessRunner]
/// (`processRunner:`) instead; [commandOutputRunnerFor] adapts one to this shape.
typedef CommandOutputRunner =
    Future<String?> Function(
      List<String> command, {
      Duration timeout,
      int maxBytes,
      Set<int> okCodes,
    });

/// Strips terminal control characters, collapses whitespace, and caps untrusted text length.
/// A [CommandOutputRunner] over [runner]: stdout when the program ended by itself with an exit
/// code in `okCodes` (empty: any code), else `null` (not started, timed out, too much output).
CommandOutputRunner commandOutputRunnerFor(ProcessRunner runner) =>
    (command, {Duration timeout = _compatProbeTimeout, int maxBytes = _compatProbeMaxBytes, Set<int> okCodes = const {0}}) async {
      final out = await runner.run(command, timeout: timeout, maxBytes: maxBytes);
      final code = out.exitCode;
      if (code == null || out.timedOut || out.truncated) return null;
      return okCodes.isEmpty || okCodes.contains(code) ? out.stdout : null;
    };

String sanitizeCompatText(Object? raw, {int maxLength = 300}) {
  if (raw is! String) return '';
  final cleaned = raw.replaceAll(_ctrlChars, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  return cleaned.length <= maxLength ? cleaned : '${cleaned.substring(0, maxLength - 1)}…';
}

/// Strips Arch epoch (`1:1.12.0-1.1` -> `1.12.0`), leading `v`, and numeric pkgrel.
String normalizeCompatVersion(String raw) {
  var v = raw.trim();
  if (v.startsWith('v') || v.startsWith('V')) v = v.substring(1);
  final colon = v.indexOf(':');
  if (colon > 0 && RegExp(r'^\d+$').hasMatch(v.substring(0, colon))) {
    v = v.substring(colon + 1);
  }
  final dash = v.lastIndexOf('-');
  if (dash > 0) {
    final tail = v.substring(dash + 1);
    if (RegExp(r'^[0-9]+(\.[0-9]+)?$').hasMatch(tail)) {
      v = v.substring(0, dash);
    }
  }
  return v;
}

/// Pacman/semver segment comparison (negative: a < b, 0: equal, positive: a > b).
int compareCompatVersions(String a, String b) {
  List<Object> tok(String s) => [
    for (final m in RegExp(r'(\d+|[A-Za-z]+)').allMatches(normalizeCompatVersion(s)))
      int.tryParse(m.group(0)!) ?? m.group(0)!.toLowerCase(),
  ];
  final ta = tok(a);
  final tb = tok(b);
  final len = ta.length > tb.length ? ta.length : tb.length;
  for (var i = 0; i < len; i++) {
    final va = i < ta.length ? ta[i] : 0;
    final vb = i < tb.length ? tb[i] : 0;
    if (va is int && vb is int) {
      final c = va.compareTo(vb);
      if (c != 0) return c;
    } else if (va is String && vb is String) {
      final c = va.compareTo(vb);
      if (c != 0) return c;
    } else {
      return va is int ? 1 : -1;
    }
  }
  return 0;
}

/// Parses `pacman -Q` output lines (`<name> <ver>`).
Map<String, String> parseCompatPacmanQuery(String output) {
  final out = <String, String>{};
  for (final line in output.split('\n')) {
    final s = line.trim();
    final idx = s.indexOf(' ');
    if (idx > 0) out[s.substring(0, idx)] = s.substring(idx + 1).trim();
  }
  return out;
}

/// Parses `ldd` output for missing shared libraries (`foo.so => not found`).
List<String> parseCompatLddMissing(String output) => [
  for (final line in output.split('\n'))
    if (line.contains('=> not found')) sanitizeCompatText(line.split('=>').first, maxLength: 80),
].where((s) => s.isNotEmpty).toList();

String? _optStr(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;

/// Extracts package names referenced by `tested_baselines` and `advisories` in [manifest]
/// (validated against pacman package name rules).
Set<String> extractCompatTrackedPackages(Map<String, dynamic>? manifest) {
  final out = <String>{...compatTrackedPackages};
  if (manifest == null) return out;

  void addIfValid(Object? raw) {
    if (raw is String) {
      final name = raw.trim();
      if (_validPacmanPkg.hasMatch(name)) out.add(name);
    }
  }

  final baselines = manifest['tested_baselines'];
  if (baselines is Map) {
    for (final entry in baselines.values) {
      if (entry is Map) {
        for (final key in entry.keys) {
          addIfValid(key);
        }
      }
    }
  }

  final advisories = manifest['advisories'];
  if (advisories is List) {
    for (final entry in advisories) {
      if (entry is Map && entry['trigger'] is Map) {
        addIfValid((entry['trigger'] as Map)['package']);
      }
    }
  }
  return out;
}

/// Evaluates `compat.json` advisories defensively against [desktop], [installedPackages],
/// and [installedApps] (map of app id -> installed version string or empty).
///
/// Malformed entries are skipped individually without breaking the check.
/// Advisories with `status` of `'resolved'` or `'draft'` are skipped.
List<Map<String, dynamic>> evaluateCompatAdvisories({
  required Map<String, dynamic> manifest,
  required String desktop,
  required Map<String, String> installedPackages,
  required Map<String, String> installedApps,
  String language = 'en',
  String Function(String id)? canonicalizeAppId,
  String Function(String template, List<Object?> values)? formatHint,
}) {
  final rawAdvisories = manifest['advisories'];
  if (rawAdvisories is! List) return const [];
  final canon = canonicalizeAppId ?? (id) => id;
  final fmt = formatHint ?? formatTemplate;
  final findings = <Map<String, dynamic>>[];

  for (final entry in rawAdvisories) {
    if (entry is! Map) continue;
    final status = _optStr(entry['status']) ?? 'investigating';
    if (status == 'resolved' || status == 'draft') continue;

    final rawDesktops = entry['desktops'];
    if (rawDesktops is! List) continue;
    final desktops = [for (final d in rawDesktops) if (d is String) d.toLowerCase()];
    if (desktops.isNotEmpty && !desktops.contains(desktop.toLowerCase()) && !desktops.contains('all')) {
      continue;
    }

    final trigger = entry['trigger'];
    if (trigger is! Map) continue;
    final pkgName = _optStr(trigger['package']);
    if (pkgName == null) continue;
    final pkgVer = installedPackages[pkgName];
    if (pkgVer == null || pkgVer.isEmpty) continue;

    final minVerRaw = trigger['min_version'];
    final maxVerRaw = trigger['max_version'];
    // Reject non-string, non-null range bounds instead of crashing.
    if (minVerRaw != null && minVerRaw is! String) continue;
    if (maxVerRaw != null && maxVerRaw is! String) continue;
    final minVer = _optStr(minVerRaw);
    final maxVer = _optStr(maxVerRaw);
    if (minVer != null && compareCompatVersions(pkgVer, minVer) < 0) continue;
    if (maxVer != null && compareCompatVersions(pkgVer, maxVer) > 0) continue;

    final advisoryId = sanitizeCompatText(entry['id'], maxLength: 80);
    if (advisoryId.isEmpty) continue;

    final rawSeverity = (_optStr(entry['severity']) ?? 'warning').toLowerCase();
    final severity = (rawSeverity == 'info' || rawSeverity == 'warning' || rawSeverity == 'breaking')
        ? rawSeverity
        : 'warning';

    final titleMap = entry['title'] is Map ? entry['title'] as Map : const <Object?, Object?>{};
    final hintMap = entry['hint'] is Map ? entry['hint'] as Map : const <Object?, Object?>{};
    final title = sanitizeCompatText(titleMap[language] ?? titleMap['en'] ?? advisoryId, maxLength: 120);
    final baseHint = sanitizeCompatText(hintMap[language] ?? hintMap['en'] ?? '', maxLength: 360);

    final rawApps = entry['affected_apps'];
    if (rawApps is! List) continue;
    for (final appSpec in rawApps) {
      if (appSpec is! Map) continue;
      final rawId = _optStr(appSpec['id']);
      if (rawId == null) continue;
      final appId = canon(rawId);
      if (!installedApps.containsKey(appId)) continue;

      final fixedRaw = appSpec['fixed_in'];
      if (fixedRaw != null && fixedRaw is! String) continue;
      final fixedIn = _optStr(fixedRaw);
      final appVer = installedApps[appId] ?? '';
      if (fixedIn != null && appVer.isNotEmpty && compareCompatVersions(appVer, fixedIn) >= 0) {
        continue; // User already has the fixed version installed.
      }

      final hasFix = fixedIn != null;
      final hint = hasFix
          ? fmt('{0} (fixed in {1})', [baseHint.isEmpty ? title : baseHint, fixedIn])
          : (baseHint.isEmpty ? title : baseHint);

      findings.add({
        'key': 'advisory:$advisoryId:$appId',
        'id': advisoryId,
        'app': appId,
        'source': 'advisory',
        'status': status,
        'kind': hasFix ? 'fix_available' : 'known_issue',
        'severity': severity,
        'package': pkgName,
        'packageVersion': pkgVer,
        'fixedIn': ?fixedIn,
        'title': title,
        'hint': hint,
      });
    }
  }
  return findings;
}

/// Evaluates compatibility state for a single app from [manifest], [installedPackages],
/// and optional [missingLibs].
///
/// State rule:
/// - [CompatState.updateNeeded] iff `missingLibs.isNotEmpty` OR any hit has `severity == 'breaking'`
///   OR `fixedIn != null`.
/// - [CompatState.note] iff any hit has `severity == 'warning'` (without fix).
/// - [CompatState.unknown] when probes failed and no manifest findings are available.
/// - [CompatState.ok] otherwise.
CompatResult evaluateAppCompat({
  required Map<String, dynamic>? manifest,
  required Iterable<String> appIds,
  required String appVersion,
  required String desktop,
  required Map<String, String> installedPackages,
  List<String> missingLibs = const [],
  String language = 'en',
  bool probeFailed = false,
}) {
  final normalizedIds = {
    for (final id in appIds)
      if (id.trim().isNotEmpty) id.trim(),
  };
  final installedApps = {for (final id in normalizedIds) id: appVersion};

  final rawFindings = manifest == null
      ? const <Map<String, dynamic>>[]
      : evaluateCompatAdvisories(
          manifest: manifest,
          desktop: desktop,
          installedPackages: installedPackages,
          installedApps: installedApps,
          language: language,
        );

  final hits = <CompatHit>[];
  final seenIds = <String>{};
  String? highestFixedIn;

  for (final raw in rawFindings) {
    final hit = CompatHit.fromJson(raw);
    if (hit == null) continue;
    if (!seenIds.add(hit.id)) continue;
    hits.add(hit);
    final fix = hit.fixedIn;
    if (fix != null && fix.isNotEmpty) {
      if (highestFixedIn == null || compareCompatVersions(fix, highestFixedIn) > 0) {
        highestFixedIn = fix;
      }
    }
  }

  final cleanMissing = List<String>.unmodifiable({
    for (final lib in missingLibs)
      if (sanitizeCompatText(lib, maxLength: 80) case final s when s.isNotEmpty) s,
  });

  final hasBreaking = hits.any((h) => h.severity == 'breaking');
  final hasWarning = hits.any((h) => h.severity == 'warning');

  final CompatState state;
  if (cleanMissing.isNotEmpty || hasBreaking || highestFixedIn != null) {
    state = CompatState.updateNeeded;
  } else if (hasWarning) {
    state = CompatState.note;
  } else if (probeFailed && manifest == null) {
    state = CompatState.unknown;
  } else {
    state = CompatState.ok;
  }

  return CompatResult(
    state: state,
    hits: List.unmodifiable(hits),
    fixedIn: highestFixedIn,
    missingLibs: cleanMissing,
  );
}

/// Runs a bounded `pacman -Q <packages>` query (2 s, 256 KiB).
///
/// Returns `null` if `pacman` is unavailable, timed out, or failed to start
/// (treated as `unknown`, never false `updateNeeded`).
Future<Map<String, String>?> probeCompatPacmanPackages({
  Iterable<String> packages = compatTrackedPackages,
  @Deprecated('Pass processRunner (a ProcessRunner) instead.') CommandOutputRunner? run,
  ProcessRunner? processRunner,
  String? Function(String cmd)? which,
}) async {
  final findCmd = which ?? whichCommand;
  final pacman = findCmd('pacman');
  if (pacman == null) return null;

  final validPkgs = <String>{
    for (final pkg in packages)
      if (_validPacmanPkg.hasMatch(pkg.trim())) pkg.trim(),
  }.toList()..sort();
  if (validPkgs.isEmpty) return const {};

  final runner = run ?? (processRunner == null ? _defaultCommandRunner : commandOutputRunnerFor(processRunner));
  // `pacman -Q` exits 1 when any queried package is not installed while still
  // printing all installed packages to stdout.
  final stdout = await runner(
    [pacman, '-Q', ...validPkgs],
    timeout: _compatProbeTimeout,
    maxBytes: _compatProbeMaxBytes,
    okCodes: const {0, 1},
  );
  if (stdout == null) return null;
  return parseCompatPacmanQuery(stdout);
}

/// Runs a bounded `ldd` check exclusively on the currently running executable
/// (`/proc/self/exe`), capped at 2 s and 256 KiB.
///
/// Never runs `ldd` on arbitrary extracted AppImage contents. Returns `null` if
/// `ldd` is missing, fails, or times out (treated as `unknown`, never false `updateNeeded`).
Future<List<String>?> probeSelfLdd({
  String exePath = '/proc/self/exe',
  @Deprecated('Pass processRunner (a ProcessRunner) instead.') CommandOutputRunner? run,
  ProcessRunner? processRunner,
  String? Function(String cmd)? which,
}) async {
  if (exePath.isEmpty || exePath.contains('\x00')) return null;
  var resolvedExe = exePath;
  if (resolvedExe == '/proc/self/exe') {
    try {
      resolvedExe = Link('/proc/self/exe').resolveSymbolicLinksSync();
    } on Object {
      return null;
    }
    if (resolvedExe.isEmpty || resolvedExe.contains('\x00')) return null;
  }
  final findCmd = which ?? whichCommand;
  final ldd = findCmd('ldd');
  if (ldd == null) return null;

  final runner = run ?? (processRunner == null ? _defaultCommandRunner : commandOutputRunnerFor(processRunner));
  final stdout = await runner(
    [ldd, resolvedExe],
    timeout: _compatProbeTimeout,
    maxBytes: _compatProbeMaxBytes,
    okCodes: const {0},
  );
  if (stdout == null) return null;
  return parseCompatLddMissing(stdout);
}

Future<String?> _defaultCommandRunner(
  List<String> command, {
  Duration timeout = _compatProbeTimeout,
  int maxBytes = _compatProbeMaxBytes,
  Set<int> okCodes = const {0},
}) => readBoundedText(command, timeout: timeout, maxBytes: maxBytes, okCodes: okCodes);
