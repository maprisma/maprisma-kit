/// Core data models for Maprisma self-update and desktop compatibility checks.
library;

import 'dart:typed_data';

/// How often an app checks for updates automatically.
enum UpdateSchedule {
  off('off'),
  startup('startup'),
  daily('daily'),
  weekly('weekly');

  const UpdateSchedule(this.wireName);

  /// Stable JSON wire name shared between Dart and Rust kits.
  final String wireName;

  static UpdateSchedule fromWire(Object? raw, {UpdateSchedule fallback = UpdateSchedule.daily}) {
    if (raw is! String) return fallback;
    final lower = raw.trim().toLowerCase();
    for (final value in UpdateSchedule.values) {
      if (value.wireName == lower) return value;
    }
    return fallback;
  }
}

/// How the running Maprisma binary was installed on this machine.
enum InstallMode {
  appImage('appimage'),
  userTarball('user_tarball'),
  system('system'),
  dev('dev'),
  unknown('unknown');

  const InstallMode(this.wireName);

  final String wireName;
}

/// Effective desktop compatibility status for the running app.
enum CompatState {
  ok('ok'),
  note('note'),
  updateNeeded('update_needed'),
  unknown('unknown');

  const CompatState(this.wireName);

  final String wireName;

  static CompatState fromWire(Object? raw) {
    if (raw is! String) return CompatState.unknown;
    final lower = raw.trim().toLowerCase();
    for (final value in CompatState.values) {
      if (value.wireName == lower) return value;
    }
    return CompatState.unknown;
  }
}

/// Primary user-facing action offered when an update is available.
enum UpdateAction { none, updateNow, viaSettings, openReleasePage, pacmanHint }

final _validRepoPattern = RegExp(r'^maprisma/[a-z0-9._-]+$');
final _validIdPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
final _validAssetPrefixPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');

/// Validates a GitHub repository slug (`maprisma/<name>`).
bool isValidUpdateRepo(String? repo) => repo != null && _validRepoPattern.hasMatch(repo);

/// Compile-time app identity passed by each Maprisma app into [Updater].
///
/// Never loaded from user config or remote JSON.
final class UpdateApp {
  UpdateApp({
    required this.id,
    required this.repo,
    required this.assetPrefix,
    required this.version,
    this.isTray = false,
    String? catalogId,
  }) : catalogId = (catalogId == null || catalogId.trim().isEmpty) ? id : catalogId.trim() {
    if (!_validIdPattern.hasMatch(id)) {
      throw ArgumentError.value(id, 'id', 'Invalid Maprisma app id');
    }
    if (repo != null && !isValidUpdateRepo(repo)) {
      throw ArgumentError.value(repo, 'repo', 'Repo must match ^maprisma/[a-z0-9._-]+\$');
    }
    if (!_validIdPattern.hasMatch(this.catalogId)) {
      throw ArgumentError.value(catalogId, 'catalogId', 'Invalid Settings catalog id');
    }
    if (!_validAssetPrefixPattern.hasMatch(assetPrefix)) {
      throw ArgumentError.value(assetPrefix, 'assetPrefix', 'Invalid asset prefix');
    }
    if (version.trim().isEmpty) {
      throw ArgumentError.value(version, 'version', 'Version must not be empty');
    }
  }

  /// Stable app identifier used for `~/.config/maprisma/updates.json` and cache filenames.
  final String id;

  /// Public GitHub repository slug (`maprisma/<repo>`), or `null` for local-only apps
  /// (compat checks stay active while release update checks remain off).
  final String? repo;

  /// Expected release asset prefix (`<assetPrefix>-<ver>-x86_64.AppImage`).
  final String assetPrefix;

  /// Currently running app version (e.g. `0.3.0`).
  final String version;

  /// Whether this process is a panel applet / tray daemon restarted by COSMIC or KDE
  /// (stages and swaps only, exits without self-relaunching).
  final bool isTray;

  /// App identifier used to match `affected_apps` in `compat.json` (defaults to [id]).
  final String catalogId;

  /// Expected exact AppImage asset filename for [targetVersion].
  String expectedAppImageName(String targetVersion) => '$assetPrefix-$targetVersion-x86_64.AppImage';

  /// Expected exact `.sha256` sidecar filename for [assetName].
  String expectedSha256Name(String assetName) => '$assetName.sha256';
}

/// Effective update preferences for an app (global defaults merged with per-app override).
final class UpdatePrefs {
  const UpdatePrefs({
    this.schedule = UpdateSchedule.daily,
    this.compat = true,
    this.autoInstall = false,
  });

  final UpdateSchedule schedule;
  final bool compat;

  /// Reserved for future versions; stays `false` in v1 (updating is always user-initiated).
  final bool autoInstall;

  UpdatePrefs copyWith({UpdateSchedule? schedule, bool? compat, bool? autoInstall}) => UpdatePrefs(
    schedule: schedule ?? this.schedule,
    compat: compat ?? this.compat,
    autoInstall: autoInstall ?? this.autoInstall,
  );

  Map<String, dynamic> toJson() => {
    'schedule': schedule.wireName,
    'compat': compat,
    'auto_install': autoInstall,
  };

  factory UpdatePrefs.fromJson(Map<String, dynamic>? raw, {UpdatePrefs fallback = const UpdatePrefs()}) {
    if (raw == null) return fallback;
    return UpdatePrefs(
      schedule: UpdateSchedule.fromWire(raw['schedule'], fallback: fallback.schedule),
      compat: raw['compat'] is bool ? raw['compat'] as bool : fallback.compat,
      autoInstall: raw['auto_install'] is bool ? raw['auto_install'] as bool : fallback.autoInstall,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is UpdatePrefs &&
      other.schedule == schedule &&
      other.compat == compat &&
      other.autoInstall == autoInstall;

  @override
  int get hashCode => Object.hash(schedule, compat, autoInstall);
}

/// One downloadable release asset advertised by `releases.php` or GitHub Releases API.
final class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.size,
    required this.url,
    this.sha256,
  });

  final String name;
  final int size;
  final Uri url;
  final String? sha256;

  Map<String, dynamic> toJson() => {
    'name': name,
    'size': size,
    'url': url.toString(),
    if (sha256 != null) 'sha256': sha256,
  };

  static ReleaseAsset? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    final urlRaw = raw['url'] ?? raw['browser_download_url'];
    if (name is! String || name.isEmpty || name.contains('/') || name.contains('..') || name.contains('\x00')) {
      return null;
    }
    if (urlRaw is! String || urlRaw.isEmpty) return null;
    final uri = Uri.tryParse(urlRaw);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
    final sizeRaw = raw['size'];
    final size = sizeRaw is int ? sizeRaw : (sizeRaw is num ? sizeRaw.toInt() : 0);
    if (size < 0) return null;

    String? sha;
    final shaRaw = raw['sha256'];
    if (shaRaw is String && _hex64.hasMatch(shaRaw.trim())) {
      sha = shaRaw.trim().toLowerCase();
    } else if (raw['digest'] is String) {
      final m = _ghDigest.firstMatch((raw['digest'] as String).trim());
      if (m != null) sha = m.group(1)!.toLowerCase();
    }

    return ReleaseAsset(name: name, size: size, url: uri, sha256: sha);
  }
}

final _hex64 = RegExp(r'^[0-9a-fA-F]{64}$');
final _ghDigest = RegExp(r'^sha256:([0-9a-fA-F]{64})$');

/// Metadata for a newer stable release.
final class ReleaseInfo {
  const ReleaseInfo({
    required this.version,
    required this.releaseUrl,
    this.assets = const [],
  });

  /// Normalized semver string without leading `v` (e.g. `0.3.1`).
  final String version;

  /// Verified HTTPS release page URL.
  final Uri releaseUrl;

  /// Optional list of release assets (present when supplied by `releases.php` or GitHub API).
  final List<ReleaseAsset> assets;

  Map<String, dynamic> toJson() => {
    'version': version,
    'release_url': releaseUrl.toString(),
    if (assets.isNotEmpty) 'assets': [for (final a in assets) a.toJson()],
  };
}

/// One matched compatibility advisory or local probe finding.
final class CompatHit {
  const CompatHit({
    required this.key,
    required this.id,
    required this.app,
    required this.source,
    required this.status,
    required this.kind,
    required this.severity,
    required this.title,
    required this.hint,
    this.package,
    this.packageVersion,
    this.fixedIn,
  });

  final String key;
  final String id;
  final String app;
  final String source;
  final String status;
  final String kind;
  final String severity;
  final String? package;
  final String? packageVersion;
  final String? fixedIn;
  final String title;
  final String hint;

  Map<String, dynamic> toJson() => {
    'key': key,
    'id': id,
    'app': app,
    'source': source,
    'status': status,
    'kind': kind,
    'severity': severity,
    if (package != null) 'package': package,
    if (packageVersion != null) 'packageVersion': packageVersion,
    if (fixedIn != null) 'fixedIn': fixedIn,
    'title': title,
    'hint': hint,
  };

  static CompatHit? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final title = raw['title'];
    if (id is! String || id.isEmpty || title is! String) return null;
    final app = raw['app'] is String ? raw['app'] as String : '';
    final key = raw['key'] is String && (raw['key'] as String).isNotEmpty
        ? raw['key'] as String
        : 'advisory:$id:$app';
    return CompatHit(
      key: key,
      id: id,
      app: app,
      source: raw['source'] is String ? raw['source'] as String : 'advisory',
      status: raw['status'] is String ? raw['status'] as String : 'investigating',
      kind: raw['kind'] is String ? raw['kind'] as String : 'known_issue',
      severity: raw['severity'] is String ? raw['severity'] as String : 'warning',
      package: raw['package'] is String ? raw['package'] as String : null,
      packageVersion: raw['packageVersion'] is String ? raw['packageVersion'] as String : null,
      fixedIn: raw['fixedIn'] is String
          ? raw['fixedIn'] as String
          : (raw['fixed_in'] is String ? raw['fixed_in'] as String : null),
      title: title,
      hint: raw['hint'] is String ? raw['hint'] as String : title,
    );
  }
}

/// Alias matching the architecture spec.
typedef CompatAdvisory = CompatHit;

/// Aggregated desktop compatibility result for one app.
final class CompatResult {
  const CompatResult({
    required this.state,
    this.hits = const [],
    this.fixedIn,
    this.missingLibs = const [],
  });

  static const ok = CompatResult(state: CompatState.ok);
  static const unknown = CompatResult(state: CompatState.unknown);

  final CompatState state;
  final List<CompatHit> hits;
  final String? fixedIn;
  final List<String> missingLibs;

  List<String> get ids => [for (final h in hits) h.id];

  Map<String, dynamic> toJson() => {
    'state': state.wireName,
    'ids': ids,
    'fixed_in': fixedIn,
    'missing_libs': missingLibs,
    if (hits.isNotEmpty) 'hits': [for (final h in hits) h.toJson()],
  };

  factory CompatResult.fromJson(Object? raw) {
    if (raw is! Map) return CompatResult.unknown;
    final state = CompatState.fromWire(raw['state']);
    final fixedIn = raw['fixed_in'] is String && (raw['fixed_in'] as String).trim().isNotEmpty
        ? (raw['fixed_in'] as String).trim()
        : null;
    final rawMissing = raw['missing_libs'];
    final missingLibs = [
      if (rawMissing is List)
        for (final item in rawMissing)
          if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
    final rawHits = raw['hits'];
    final hits = <CompatHit>[
      if (rawHits is List)
        for (final item in rawHits)
          ?CompatHit.fromJson(item),
    ];
    return CompatResult(
      state: state,
      hits: List.unmodifiable(hits),
      fixedIn: fixedIn,
      missingLibs: List.unmodifiable(missingLibs),
    );
  }
}

/// Record of the last self-update attempt (used for restart loop protection).
final class UpdateAttempt {
  const UpdateAttempt({
    required this.version,
    required this.result,
    required this.at,
    required this.count,
  });

  final String version;

  /// `'ok'` or `'failed:<code>'`.
  final String result;
  final DateTime at;
  final int count;

  bool get failed => result.startsWith('failed');

  Map<String, dynamic> toJson() => {
    'version': version,
    'result': result,
    'at': at.toUtc().toIso8601String(),
    'count': count,
  };

  static UpdateAttempt? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final version = raw['version'];
    final result = raw['result'];
    final atRaw = raw['at'];
    final countRaw = raw['count'];
    if (version is! String || version.isEmpty || result is! String || result.isEmpty || atRaw is! String) {
      return null;
    }
    final at = DateTime.tryParse(atRaw)?.toUtc();
    if (at == null) return null;
    final count = countRaw is int && countRaw >= 0 ? countRaw : 1;
    return UpdateAttempt(version: version, result: result, at: at, count: count);
  }
}

/// Complete update + compatibility snapshot exposed to the UI.
final class UpdateStatus {
  const UpdateStatus({
    required this.current,
    this.latest,
    this.compat = CompatResult.unknown,
    this.mode = InstallMode.unknown,
    this.checkedAt,
    this.action = UpdateAction.none,
    this.error,
    this.skippedVersion,
    this.checking = false,
  });

  final String current;
  final ReleaseInfo? latest;
  final CompatResult compat;
  final InstallMode mode;
  final DateTime? checkedAt;
  final UpdateAction action;
  final String? error;
  final String? skippedVersion;
  final bool checking;

  /// Whether a newer non-skipped release is available.
  bool get hasUpdate => latest != null && latest!.version != skippedVersion;

  /// Whether a newer release exists but was explicitly skipped by the user.
  bool get isSkipped => latest != null && latest!.version == skippedVersion;

  UpdateStatus copyWith({
    String? current,
    ReleaseInfo? latest,
    bool clearLatest = false,
    CompatResult? compat,
    InstallMode? mode,
    DateTime? checkedAt,
    UpdateAction? action,
    String? error,
    bool clearError = false,
    String? skippedVersion,
    bool clearSkipped = false,
    bool? checking,
  }) => UpdateStatus(
    current: current ?? this.current,
    latest: clearLatest ? null : (latest ?? this.latest),
    compat: compat ?? this.compat,
    mode: mode ?? this.mode,
    checkedAt: checkedAt ?? this.checkedAt,
    action: action ?? this.action,
    error: clearError ? null : (error ?? this.error),
    skippedVersion: clearSkipped ? null : (skippedVersion ?? this.skippedVersion),
    checking: checking ?? this.checking,
  );
}

/// Progress states emitted by [Updater.updateNow].
sealed class UpdateProgress {
  const UpdateProgress();
}

final class UpdateChecking extends UpdateProgress {
  const UpdateChecking();
}

final class UpdateDownloading extends UpdateProgress {
  const UpdateDownloading(this.got, this.total);

  final int got;
  final int total;
}

final class UpdateVerifying extends UpdateProgress {
  const UpdateVerifying();
}

final class UpdateInstalling extends UpdateProgress {
  const UpdateInstalling();
}

final class UpdateRestarting extends UpdateProgress {
  const UpdateRestarting();
}

final class UpdateFailed extends UpdateProgress {
  const UpdateFailed(this.code, [this.message]);

  final String code;
  final String? message;
}

/// Optional cryptographic signature verifier hook (no-op in v1; ready for v1.1 ed25519 signing).
typedef SignatureVerifier = Future<bool> Function(Uint8List payload, String? signature);
