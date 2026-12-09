/// Shared update configuration (`~/.config/maprisma/updates.json`), per-app state cache
/// (`~/.cache/maprisma/updates/<app_id>.json`), and shared feed cache (`_releases.json`, `_compat.json`).
///
/// Implements the exact cross-kit JSON contract shared between Dart (`maprisma_core_kit`)
/// and Rust (`maprisma-kit-rs`). Every file is treated as untrusted: unknown schema, parse
/// errors, wrong ownership, symlinks, or oversized files safely fall back to defaults.
library;

import 'dart:async';
import 'dart:convert';

import 'package:path/path.dart' as p;

import '../files/paths.dart';
import '../files/private_files.dart';
import 'models.dart';

/// Current schema version for `updates.json` and `<app_id>.json`.
const updateSchemaVersion = 1;

/// Max accepted size for `updates.json` and per-app cache files (256 KiB).
const maxUpdateStateBytes = 256 * 1024;

/// Max accepted size for shared `_releases.json` and `_compat.json` caches (1 MiB).
const maxSharedFeedCacheBytes = 1024 * 1024;

/// Freshness window for shared `_releases.json` and `_compat.json` caches (1 hour).
const sharedFeedCacheTtl = Duration(hours: 1);

/// Default total wait deadline for non-blocking `flock` retries.
const defaultLockTimeout = Duration(seconds: 10);

/// Default delay between non-blocking `flock` retry attempts.
const defaultLockRetryInterval = Duration(milliseconds: 50);

Map<String, dynamic> _deepCopyMap(Map<Object?, Object?> source) {
  final out = <String, dynamic>{};
  for (final entry in source.entries) {
    final key = entry.key;
    if (key is! String) continue;
    out[key] = _deepCopyValue(entry.value);
  }
  return out;
}

Object? _deepCopyValue(Object? value) {
  if (value is Map) return _deepCopyMap(value);
  if (value is List) return [for (final item in value) _deepCopyValue(item)];
  return value;
}

/// Resolved filesystem paths for update configuration and caches.
final class UpdatePaths {
  UpdatePaths({
    String? configFile,
    String? cacheDir,
    Map<String, String>? environment,
  }) : configFile = configFile ?? p.join(xdgConfigHome(environment), 'maprisma', 'updates.json'),
       cacheDir = cacheDir ?? p.join(xdgCacheHome(environment), 'maprisma', 'updates');

  /// `~/.config/maprisma/updates.json`.
  final String configFile;

  /// `~/.cache/maprisma/updates`.
  final String cacheDir;

  String get configLockFile => p.join(cacheDir, '_config.lock');
  String get fetchLockFile => p.join(cacheDir, '_fetch.lock');
  String get releasesCacheFile => p.join(cacheDir, '_releases.json');
  String get compatCacheFile => p.join(cacheDir, '_compat.json');

  String appCacheFile(String appId) => p.join(cacheDir, '${_safeFilenameSegment(appId)}.json');
  String appLockFile(String appId) => p.join(cacheDir, '${_safeFilenameSegment(appId)}.lock');

  static String _safeFilenameSegment(String appId) {
    if (appId.isEmpty || appId.contains('/') || appId.contains('..') || appId.contains('\x00') || appId.startsWith('_')) {
      throw ArgumentError.value(appId, 'appId', 'Unsafe app id for cache path');
    }
    return appId;
  }
}

/// Parsed `~/.config/maprisma/updates.json`.
final class UpdateConfig {
  const UpdateConfig({
    this.schema = updateSchemaVersion,
    this.defaults = const UpdatePrefs(),
    this.apps = const {},
    this.rawMap = const {},
  });

  final int schema;
  final UpdatePrefs defaults;
  final Map<String, Map<String, dynamic>> apps;

  /// Raw parsed JSON map kept so unknown top-level, default, and per-app keys
  /// (e.g. written by `maprisma-kit-rs`) survive round-trips.
  final Map<String, dynamic> rawMap;

  /// Whether this file was written by a newer schema version than this kit understands.
  bool get hasNewerSchema => schema > updateSchemaVersion;

  /// Resolves effective preferences for [appId] (`defaults` overlaid with `apps[appId]`).
  UpdatePrefs prefsFor(String appId) {
    final override = apps[appId];
    if (override == null) return defaults;
    return UpdatePrefs.fromJson(override, fallback: defaults);
  }

  /// Returns a copy with [prefs.schedule] and [prefs.compat] merged into `apps[appId]`,
  /// preserving `auto_install` and any unknown extra keys.
  UpdateConfig withAppPrefs(String appId, UpdatePrefs prefs) {
    final nextApps = <String, Map<String, dynamic>>{
      for (final e in apps.entries) e.key: _deepCopyMap(e.value),
    };
    final existing = nextApps[appId] ?? <String, dynamic>{};
    existing['schedule'] = prefs.schedule.wireName;
    existing['compat'] = prefs.compat;
    nextApps[appId] = existing;
    return UpdateConfig(
      schema: schema,
      defaults: defaults,
      apps: nextApps,
      rawMap: rawMap,
    );
  }

  /// Returns a copy with updated global [defaults], preserving unknown keys.
  UpdateConfig withDefaults(UpdatePrefs nextDefaults) => UpdateConfig(
    schema: schema,
    defaults: nextDefaults,
    apps: apps,
    rawMap: rawMap,
  );

  Map<String, dynamic> toJson() {
    final out = _deepCopyMap(rawMap);
    out['schema'] = schema;

    final rawDefault = out['default'];
    final mergedDefault = rawDefault is Map ? _deepCopyMap(rawDefault) : <String, dynamic>{};
    mergedDefault['schedule'] = defaults.schedule.wireName;
    mergedDefault['compat'] = defaults.compat;
    mergedDefault['auto_install'] = defaults.autoInstall;
    out['default'] = mergedDefault;

    final rawApps = out['apps'];
    final mergedApps = rawApps is Map ? _deepCopyMap(rawApps) : <String, dynamic>{};
    for (final entry in apps.entries) {
      final existing = mergedApps[entry.key];
      final target = existing is Map ? _deepCopyMap(existing) : <String, dynamic>{};
      target.addAll(_deepCopyMap(entry.value));
      mergedApps[entry.key] = target;
    }
    out['apps'] = mergedApps;
    return out;
  }

  factory UpdateConfig.fromJson(Object? raw) {
    if (raw is! Map) return const UpdateConfig();
    final rawSchema = raw['schema'];
    if (rawSchema is int && rawSchema > updateSchemaVersion) {
      return UpdateConfig(
        schema: rawSchema,
        rawMap: _deepCopyMap(raw),
      );
    }
    if (rawSchema != updateSchemaVersion) return const UpdateConfig();

    final copiedRaw = _deepCopyMap(raw);
    final rawDefault = copiedRaw['default'];
    final defaults = rawDefault is Map
        ? UpdatePrefs.fromJson(Map<String, dynamic>.from(rawDefault))
        : const UpdatePrefs();

    final parsedApps = <String, Map<String, dynamic>>{};
    final rawApps = copiedRaw['apps'];
    if (rawApps is Map) {
      for (final entry in rawApps.entries) {
        final key = entry.key;
        final val = entry.value;
        if (key is! String || key.trim().isEmpty || val is! Map) continue;
        final preserved = _deepCopyMap(val);
        if (preserved['schedule'] is String) {
          preserved['schedule'] = UpdateSchedule.fromWire(preserved['schedule'], fallback: defaults.schedule).wireName;
        }
        parsedApps[key] = preserved;
      }
    }

    return UpdateConfig(
      schema: updateSchemaVersion,
      defaults: defaults,
      apps: parsedApps,
      rawMap: copiedRaw,
    );
  }
}

/// Per-app cached update state (`~/.cache/maprisma/updates/<app_id>.json`).
final class AppUpdateCache {
  const AppUpdateCache({
    this.checkedAt,
    this.nextDue,
    this.backoffUntil,
    this.current,
    this.latest,
    this.releaseUrl,
    this.assets = const [],
    this.compat = CompatResult.unknown,
    this.etags = const {},
    this.skipped,
    this.lastAttempt,
    this.pendingFrom,
    this.pendingTarget,
  });

  final DateTime? checkedAt;
  final DateTime? nextDue;
  final DateTime? backoffUntil;
  final String? current;
  final String? latest;
  final Uri? releaseUrl;
  final List<ReleaseAsset> assets;
  final CompatResult compat;
  final Map<String, String> etags;
  final String? skipped;
  final UpdateAttempt? lastAttempt;
  final String? pendingFrom;
  final String? pendingTarget;

  AppUpdateCache copyWith({
    DateTime? checkedAt,
    DateTime? nextDue,
    bool clearNextDue = false,
    DateTime? backoffUntil,
    bool clearBackoff = false,
    String? current,
    String? latest,
    bool clearLatest = false,
    Uri? releaseUrl,
    bool clearReleaseUrl = false,
    List<ReleaseAsset>? assets,
    CompatResult? compat,
    Map<String, String>? etags,
    String? skipped,
    bool clearSkipped = false,
    UpdateAttempt? lastAttempt,
    bool clearLastAttempt = false,
    String? pendingFrom,
    bool clearPendingFrom = false,
    String? pendingTarget,
    bool clearPendingTarget = false,
  }) => AppUpdateCache(
    checkedAt: checkedAt ?? this.checkedAt,
    nextDue: clearNextDue ? null : (nextDue ?? this.nextDue),
    backoffUntil: clearBackoff ? null : (backoffUntil ?? this.backoffUntil),
    current: current ?? this.current,
    latest: clearLatest ? null : (latest ?? this.latest),
    releaseUrl: clearReleaseUrl ? null : (releaseUrl ?? this.releaseUrl),
    assets: assets ?? this.assets,
    compat: compat ?? this.compat,
    etags: etags ?? this.etags,
    skipped: clearSkipped ? null : (skipped ?? this.skipped),
    lastAttempt: clearLastAttempt ? null : (lastAttempt ?? this.lastAttempt),
    pendingFrom: clearPendingFrom ? null : (pendingFrom ?? this.pendingFrom),
    pendingTarget: clearPendingTarget ? null : (pendingTarget ?? this.pendingTarget),
  );

  Map<String, dynamic> toJson() => {
    'schema': updateSchemaVersion,
    'checked_at': checkedAt?.toUtc().toIso8601String(),
    'next_due': nextDue?.toUtc().toIso8601String(),
    'backoff_until': backoffUntil?.toUtc().toIso8601String(),
    'current': current,
    'latest': latest,
    'release_url': releaseUrl?.toString(),
    'assets': [for (final a in assets) a.toJson()],
    'compat': compat.toJson(),
    'etag': etags,
    'skipped': skipped,
    'last_attempt': lastAttempt?.toJson(),
    if (pendingFrom != null) 'pending_from': pendingFrom,
    if (pendingTarget != null) 'pending_target': pendingTarget,
  };

  static AppUpdateCache? fromJson(Object? raw) {
    if (raw is! Map) return null;
    if (raw['schema'] != updateSchemaVersion) return null;

    DateTime? parseTs(Object? v) => v is String ? DateTime.tryParse(v)?.toUtc() : null;

    Uri? parseReleaseUrl(Object? v) {
      if (v is! String || v.isEmpty) return null;
      final uri = Uri.tryParse(v);
      return (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty) ? uri : null;
    }

    final rawAssets = raw['assets'];
    final assets = <ReleaseAsset>[
      if (rawAssets is List)
        for (final item in rawAssets)
          ?ReleaseAsset.fromJson(item),
    ];

    final etags = <String, String>{};
    if (raw['etag'] is Map) {
      for (final e in (raw['etag'] as Map).entries) {
        if (e.key is String && e.value is String && (e.value as String).isNotEmpty) {
          etags[e.key as String] = e.value as String;
        }
      }
    }

    return AppUpdateCache(
      checkedAt: parseTs(raw['checked_at']),
      nextDue: parseTs(raw['next_due']),
      backoffUntil: parseTs(raw['backoff_until']),
      current: raw['current'] is String ? raw['current'] as String : null,
      latest: raw['latest'] is String && (raw['latest'] as String).isNotEmpty ? raw['latest'] as String : null,
      releaseUrl: parseReleaseUrl(raw['release_url']),
      assets: List.unmodifiable(assets),
      compat: raw['compat'] is Map ? CompatResult.fromJson(raw['compat']) : CompatResult.unknown,
      etags: Map.unmodifiable(etags),
      skipped: raw['skipped'] is String && (raw['skipped'] as String).isNotEmpty ? raw['skipped'] as String : null,
      lastAttempt: UpdateAttempt.fromJson(raw['last_attempt']),
      pendingFrom: raw['pending_from'] is String && (raw['pending_from'] as String).isNotEmpty
          ? raw['pending_from'] as String
          : null,
      pendingTarget: raw['pending_target'] is String && (raw['pending_target'] as String).isNotEmpty
          ? raw['pending_target'] as String
          : null,
    );
  }
}

/// Cached entry for shared feeds (`_releases.json` or `_compat.json`).
final class SharedFeedCacheEntry {
  const SharedFeedCacheEntry({
    required this.fetchedAt,
    required this.body,
    this.etag,
  });

  final DateTime fetchedAt;
  final Map<String, dynamic> body;
  final String? etag;

  bool isFresh(DateTime now, {Duration ttl = sharedFeedCacheTtl}) {
    final age = now.toUtc().difference(fetchedAt.toUtc());
    return !age.isNegative && age < ttl;
  }

  Map<String, dynamic> toJson() => {
    'schema': updateSchemaVersion,
    'fetched_at': fetchedAt.toUtc().toIso8601String(),
    'etag': etag,
    'body': body,
  };

  static SharedFeedCacheEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    if (raw['schema'] != updateSchemaVersion) return null;
    final fetchedRaw = raw['fetched_at'];
    if (fetchedRaw is! String) return null;
    final fetchedAt = DateTime.tryParse(fetchedRaw)?.toUtc();
    if (fetchedAt == null) return null;

    final rawBody = raw['body'];
    Map<String, dynamic>? body;
    if (rawBody is Map) {
      body = Map<String, dynamic>.from(rawBody);
    } else if (rawBody is String && rawBody.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawBody);
        if (decoded is Map) body = Map<String, dynamic>.from(decoded);
      } on Object {
        return null;
      }
    }
    if (body == null) return null;

    final etag = raw['etag'] is String && (raw['etag'] as String).isNotEmpty ? raw['etag'] as String : null;
    return SharedFeedCacheEntry(fetchedAt: fetchedAt, body: body, etag: etag);
  }
}

/// Private, atomic JSON store for update config, per-app state, and shared feeds.
final class UpdateStore {
  UpdateStore(
    this.paths, {
    this.lockTimeout = defaultLockTimeout,
    this.lockRetryInterval = defaultLockRetryInterval,
  });

  final UpdatePaths paths;
  final Duration lockTimeout;
  final Duration lockRetryInterval;

  static const _prettyJson = JsonEncoder.withIndent('  ');

  /// Reads `~/.config/maprisma/updates.json`, falling back to safe defaults on any error.
  UpdateConfig readConfig() {
    try {
      final decoded = _readPrivateJson(paths.configFile, maxBytes: maxUpdateStateBytes);
      return UpdateConfig.fromJson(decoded);
    } on Object {
      return const UpdateConfig();
    }
  }

  /// Writes per-app preferences into `~/.config/maprisma/updates.json` atomically (`0600`),
  /// serialized via non-blocking `_config.lock` so concurrent apps never clobber each other
  /// or block the UI isolate.
  ///
  /// Refuses to overwrite a file whose `schema` is newer than [updateSchemaVersion].
  Future<void> writeAppPrefs(String appId, UpdatePrefs prefs) async {
    _ensureCacheDir();
    final res = await _acquireNonBlockingLock<void>(paths.configLockFile, () async {
      final current = readConfig();
      if (current.hasNewerSchema) {
        throw StateError('Refusing to overwrite updates.json with newer schema ${current.schema}');
      }
      final next = current.withAppPrefs(appId, prefs);
      _writePrivateJson(paths.configFile, next.toJson());
    });
    if (!res.acquired) {
      throw TimeoutException('Timed out waiting for update config lock', lockTimeout);
    }
  }

  /// Writes global default preferences into `~/.config/maprisma/updates.json` atomically (`0600`).
  ///
  /// Refuses to overwrite a file whose `schema` is newer than [updateSchemaVersion].
  Future<void> writeDefaultPrefs(UpdatePrefs defaults) async {
    _ensureCacheDir();
    final res = await _acquireNonBlockingLock<void>(paths.configLockFile, () async {
      final current = readConfig();
      if (current.hasNewerSchema) {
        throw StateError('Refusing to overwrite updates.json with newer schema ${current.schema}');
      }
      final next = current.withDefaults(defaults);
      _writePrivateJson(paths.configFile, next.toJson());
    });
    if (!res.acquired) {
      throw TimeoutException('Timed out waiting for update config lock', lockTimeout);
    }
  }

  /// Reads per-app state cache `~/.cache/maprisma/updates/<app_id>.json` (or `null` if invalid/missing).
  AppUpdateCache? readAppCache(String appId) {
    try {
      final decoded = _readPrivateJson(paths.appCacheFile(appId), maxBytes: maxUpdateStateBytes);
      return AppUpdateCache.fromJson(decoded);
    } on Object {
      return null;
    }
  }

  /// Atomically writes per-app state cache (`0600`).
  void writeAppCache(String appId, AppUpdateCache cache) {
    _writePrivateJson(paths.appCacheFile(appId), cache.toJson());
  }

  /// Reads shared `_releases.json` cache (or `null` if missing/corrupt/oversized).
  SharedFeedCacheEntry? readReleasesCache() {
    try {
      final decoded = _readPrivateJson(paths.releasesCacheFile, maxBytes: maxSharedFeedCacheBytes);
      return SharedFeedCacheEntry.fromJson(decoded);
    } on Object {
      return null;
    }
  }

  /// Writes shared `_releases.json` cache compactly and atomically (`0600`).
  void writeReleasesCache(SharedFeedCacheEntry entry) {
    _writePrivateJson(paths.releasesCacheFile, entry.toJson(), compact: true);
  }

  /// Reads shared `_compat.json` cache (or `null` if missing/corrupt/oversized).
  SharedFeedCacheEntry? readCompatCache() {
    try {
      final decoded = _readPrivateJson(paths.compatCacheFile, maxBytes: maxSharedFeedCacheBytes);
      return SharedFeedCacheEntry.fromJson(decoded);
    } on Object {
      return null;
    }
  }

  /// Writes shared `_compat.json` cache compactly and atomically (`0600`).
  void writeCompatCache(SharedFeedCacheEntry entry) {
    _writePrivateJson(paths.compatCacheFile, entry.toJson(), compact: true);
  }

  /// Runs [action] under the shared non-blocking `_fetch.lock` retry loop so apps starting
  /// together make at most one HTTP request per feed without freezing the UI isolate.
  ///
  /// When [onTimeout] is provided and the lock cannot be acquired within [timeout] (defaults
  /// to [lockTimeout]), returns `onTimeout()` instead of throwing.
  Future<T> withSharedFetchLock<T>(
    Future<T> Function() action, {
    Duration? timeout,
    T Function()? onTimeout,
  }) async {
    _ensureCacheDir();
    final effectiveTimeout = timeout ?? lockTimeout;
    final res = await _acquireNonBlockingLock<T>(
      paths.fetchLockFile,
      action,
      timeout: effectiveTimeout,
    );
    if (res.acquired) {
      return res.value as T;
    }
    if (onTimeout != null) {
      return onTimeout();
    }
    throw TimeoutException('Timed out waiting for shared update fetch lock', effectiveTimeout);
  }

  /// Non-blocking single-flight lock for an app's download + install (`<app_id>.lock`).
  /// Returns `null` immediately if another window of the same app is already updating.
  Future<T?> tryWithAppUpdateLock<T>(String appId, Future<T> Function() action) {
    _ensureCacheDir();
    return tryWithFileLock(paths.appLockFile(appId), action);
  }

  Future<({bool acquired, T? value})> _acquireNonBlockingLock<T>(
    String lockPath,
    Future<T> Function() action, {
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? lockTimeout;
    // a lock wait is about elapsed time, not the wall clock (which can jump)
    final waited = Stopwatch()..start();
    while (true) {
      final attempt = await tryWithFileLock<({T value})>(
        lockPath,
        () async => (value: await action()),
      );
      if (attempt != null) {
        return (acquired: true, value: attempt.value);
      }
      if (waited.elapsed >= effectiveTimeout) {
        return (acquired: false, value: null);
      }
      await Future<void>.delayed(lockRetryInterval);
    }
  }

  void _ensureCacheDir() {
    makePrivateFolder(paths.cacheDir);
  }

  Object? _readPrivateJson(String filePath, {required int maxBytes}) {
    try {
      final result = readOwnFile(filePath, maxBytes: maxBytes);
      if (result.bytes == null) return null;
      return jsonDecode(utf8.decode(result.bytes!, allowMalformed: false));
    } on Object {
      return null;
    }
  }

  void _writePrivateJson(String filePath, Map<String, dynamic> data, {bool compact = false}) {
    makePrivateFolder(p.dirname(filePath));
    final text = compact ? jsonEncode(data) : '${_prettyJson.convert(data)}\n';
    atomicPrivateWrite(filePath, text);
  }
}

/// Computes the next automatic check timestamp for [schedule] starting at [now]
/// with optional ±20 min [jitterSeconds] (for `daily` / `weekly`).
DateTime? computeNextDue(
  UpdateSchedule schedule,
  DateTime now, {
  int jitterSeconds = 0,
}) {
  final utc = now.toUtc();
  final clampedJitter = jitterSeconds.clamp(-1200, 1200);
  return switch (schedule) {
    UpdateSchedule.off => null,
    UpdateSchedule.startup => utc,
    UpdateSchedule.daily => utc.add(Duration(hours: 24, seconds: clampedJitter)),
    UpdateSchedule.weekly => utc.add(Duration(days: 7, seconds: clampedJitter)),
  };
}

/// Whether an automatic update check is currently due given [schedule], [cache], and [now].
bool isUpdateCheckDue({
  required UpdateSchedule schedule,
  required AppUpdateCache? cache,
  required DateTime now,
}) {
  if (schedule == UpdateSchedule.off) return false;
  final utc = now.toUtc();
  final backoff = cache?.backoffUntil;
  if (backoff != null && utc.isBefore(backoff)) return false;
  if (schedule == UpdateSchedule.startup) return true;
  final nextDue = cache?.nextDue;
  if (nextDue == null) return true;
  return !utc.isBefore(nextDue);
}
