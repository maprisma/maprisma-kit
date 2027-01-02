/// Main self-update & desktop compatibility controller for Maprisma apps.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../clock/clock.dart';
import '../files/paths.dart' show detectDesktop, userHome;
import '../files/private_files.dart' show whichCommand;
import '../net/http.dart';
import '../process/runner.dart';
import 'appimage_swap.dart';
import 'compat.dart';
import 'install_mode.dart';
import 'installed.dart';
import 'models.dart';
import 'network.dart';
import 'store.dart';
import 'version.dart';
import 'windows_update.dart';

/// Callback for spawning a detached process (injectable in tests).
typedef DetachedProcessSpawner =
    Future<void> Function(
      String executable,
      List<String> arguments,
      Map<String, String> environment,
    );

typedef _SharedFeedResult = ({
  Map<String, dynamic>? body,
  String? etag,
  DateTime? backoffUntil,
  String? error,
});

/// Shared self-update & desktop-compatibility controller for any Maprisma app.
final class Updater {
  Updater(
    this.app, {
    Fetcher? fetcher,
    BinaryDownloader? downloader,
    UpdatePaths? paths,
    Clock? clock,
    @Deprecated('Pass processRunner (a ProcessRunner) instead.') CommandOutputRunner? runCommand,
    ProcessRunner? processRunner,
    InstallProbeEnv? installProbe,
    Map<String, String>? environment,
    String? exePath,
    String? Function(String cmd)? which,
    String language = 'en',
    this.releasesUrl = defaultReleasesUrl,
    this.compatUrl = defaultCompatFeedUrl,
    this.extraAllowedHosts,
    this.verifySignature,
    this.customUpdate,
    this.onExit,
    this.canUpdate,
    DetachedProcessSpawner? spawnDetached,
    Future<void> Function(Uri url)? urlOpener,
    int? jitterSeconds,
    Duration? lockTimeout,
    Duration? lockRetryInterval,
    String? operatingSystem,
    this.debugBeforeSwapHook,
  }) : _clock = clock ?? DateTime.now,
       _env = environment ?? Platform.environment,
       _which = which ?? whichCommand,
       _runCommand = runCommand ?? (processRunner == null ? null : commandOutputRunnerFor(processRunner)),
       _language = language,
       _spawnDetached = spawnDetached ?? _defaultSpawnDetached,
       _urlOpener = urlOpener,
       _jitterSeconds = jitterSeconds,
       _operatingSystem = operatingSystem ?? Platform.operatingSystem,
       _paths = paths ?? UpdatePaths(environment: environment ?? Platform.environment) {
    _store = UpdateStore(
      _paths,
      lockTimeout: lockTimeout ?? defaultLockTimeout,
      lockRetryInterval: lockRetryInterval ?? defaultLockRetryInterval,
    );
    _installProbe =
        installProbe ??
        InstallProbeEnv(
          environment: _env,
          exePath: exePath,
          which: _which,
        );
    if (fetcher != null) {
      _fetcher = fetcher;
      _ownedHttp = null;
    } else {
      final http = AllowlistedUpdateHttp(extraAllowedHosts: extraAllowedHosts);
      _ownedHttp = http;
      _fetcher = http;
    }
    _downloader = downloader ?? _defaultDownload;
    final detected = detectInstallMode(app, probe: _installProbe);
    if (_isWindows && detected != InstallMode.dev && customUpdate == null) {
      _windows = WindowsTarget.detect(app, _installProbe.exePath, _env);
    }
    _mode = _windows == null ? detected : InstallMode.userTarball;
    _current = UpdateStatus(current: app.version, mode: _mode);
  }

  final UpdateApp app;
  /// Optional app-wide cleanup and exit after a successful update handoff.
  final void Function()? onExit;
  /// Return false while unsaved work or an active task prevents a Windows update.
  final bool Function()? canUpdate;
  final String releasesUrl;
  final String compatUrl;
  final Set<String>? extraAllowedHosts;
  final SignatureVerifier? verifySignature;
  final Future<void> Function()? customUpdate;

  /// Optional test hook executed immediately before the AppImage `renameat` swap.
  final void Function()? debugBeforeSwapHook;

  final Clock _clock;
  final Map<String, String> _env;
  final String? Function(String cmd) _which;
  final CommandOutputRunner? _runCommand;
  final String _language;
  final DetachedProcessSpawner _spawnDetached;
  final Future<void> Function(Uri url)? _urlOpener;
  final int? _jitterSeconds;
  final String _operatingSystem;
  final UpdatePaths _paths;

  late final UpdateStore _store;
  late final InstallProbeEnv _installProbe;
  late final Fetcher _fetcher;
  late final AllowlistedUpdateHttp? _ownedHttp;
  late final BinaryDownloader _downloader;
  late final InstallMode _mode;

  final _controller = StreamController<UpdateStatus>.broadcast();
  late UpdateStatus _current;
  Timer? _scheduleTimer;
  DateTime? _updatedFromAt;
  String? _pendingRelaunchPath;
  WindowsTarget? _windows;
  WindowsUpdate? _pendingWindows;
  bool get _isWindows => _operatingSystem == 'windows';

  /// Interactive installer, managed ZIP or new standalone portable copy.
  WindowsInstall? get windowsInstall => _windows?.kind;
  String? get windowsUpdateFolder => _windows?.root.path;
  bool get supportsDesktopCompatibility => !_isWindows;

  bool _hasPlatformAssets(List<ReleaseAsset> assets) {
    if (_isWindows) {
      if (assets.isEmpty) return false;
      final target = _windows;
      if (target != null) {
        return assets.any((a) => a.name == target.asset && a.size <= maxUpdateBinaryBytes);
      }
    }
    return hasAssetsForCurrentPlatform(assets, operatingSystem: _operatingSystem);
  }
  Future<UpdateStatus>? _inFlightCheck;
  bool _disposed = false;

  static final _rng = Random.secure();
  static final _inFlightFeeds = <String, Future<_SharedFeedResult>>{};

  /// Broadcast status stream that replays [current] immediately to every new listener.
  Stream<UpdateStatus> get status => Stream<UpdateStatus>.multi((multi) {
    if (_disposed) {
      multi.close();
      return;
    }
    multi.add(_current);
    final sub = _controller.stream.listen(
      multi.add,
      onError: multi.addError,
      onDone: multi.close,
    );
    multi.onCancel = sub.cancel;
  });

  // 0.0.0-dev denotes a missing bundle version, not an installed old release.
  bool get _unknownBuild => (_operatingSystem == 'linux' || _isWindows) && app.version == '0.0.0-dev';

  /// Latest emitted [UpdateStatus].
  UpdateStatus get current => _current;

  /// Detected [InstallMode] of this process.
  InstallMode get installMode => _mode;

  /// Starts the updater:
  /// - cleans stale `.update-*` staging files (when running as AppImage)
  /// - checks the post-relaunch loop guard (`MAPRISMA_UPDATED_FROM`)
  /// - hydrates cached status immediately
  /// - runs or schedules automatic checks per `~/.config/maprisma/updates.json`.
  Future<void> start() async {
    if (_disposed) return;

    if (_mode == InstallMode.appImage) {
      final appImage = _env['APPIMAGE'] ?? '';
      if (appImage.isNotEmpty && isSafeAppImageTarget(appImage, probe: _installProbe)) {
        cleanupStaleAppImageStaging(
          p.dirname(appImage),
          appImageBaseName: p.basename(appImage),
          clock: _clock,
          euid: _installProbe.effectiveUid,
        );
      }
    }

    var cache = _store.readAppCache(app.id);
    cache = _handlePostRelaunchGuard(cache);

    final effectivePrefs = await prefs();
    _emitStatusFromCache(cache, effectivePrefs);

    if (isUpdateCheckDue(schedule: effectivePrefs.schedule, cache: cache, now: _clock())) {
      // Never auto-check during the 60 s post-relaunch cooldown when swap failed.
      if (_updatedFromAt == null) {
        unawaited(checkNow(force: false));
      } else {
        _scheduleNextCheck(effectivePrefs, cache);
      }
    } else {
      _scheduleNextCheck(effectivePrefs, cache);
    }
  }

  /// Checks for a newer stable release (via shared `_releases.json` cache) and desktop
  /// compatibility advisories (via shared `_compat.json` cache + bounded local probes).
  ///
  /// Concurrent calls on the same [Updater] share the single in-flight check.
  Future<UpdateStatus> checkNow({bool force = false}) async {
    if (_disposed) return _current;
    final existing = _inFlightCheck;
    if (existing != null) return existing;

    final future = _runCheckNow(force: force);
    _inFlightCheck = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightCheck, future)) {
        _inFlightCheck = null;
      }
    }
  }

  Future<UpdateStatus> _runCheckNow({required bool force}) async {
    if (_disposed) return _current;

    final now = _clock().toUtc();
    final effectivePrefs = await prefs();
    final initialCache = _store.readAppCache(app.id) ?? const AppUpdateCache();

    // Respect rate-limit backoff unless explicitly forced by user.
    if (!force && initialCache.backoffUntil != null && now.isBefore(initialCache.backoffUntil!)) {
      final nextStatus = _buildStatus(initialCache, effectivePrefs);
      _emit(nextStatus);
      return nextStatus;
    }

    _emit(_current.copyWith(checking: true, clearError: true));

    String? error;
    ReleaseInfo? latest = _releaseFromCache(initialCache);
    DateTime? backoffUntil = initialCache.backoffUntil;
    final etags = <String, String>{};

    // 1. Check public releases feed when the app has a public repo.
    if (app.repo != null && !_unknownBuild) {
      final feedRes = await _fetchSharedJsonFeed(
        url: releasesUrl,
        force: force,
        now: now,
        readCache: _store.readReleasesCache,
        writeCache: _store.writeReleasesCache,
      );
      if (feedRes.etag != null) etags['releases'] = feedRes.etag!;
      if (feedRes.backoffUntil != null) backoffUntil = feedRes.backoffUntil;
      if (feedRes.error != null) error = feedRes.error;
      final feed = feedRes.body;
      final repos = feed?['repos'];
      final entry = repos is Map ? repos[app.repo] : null;
      final timestamp = feed?['updatedAt'];
      final updated = timestamp is String ? DateTime.tryParse(timestamp) : null;
      final stale = feedRes.error != null || feed?['stale'] == true || feed?['rateLimited'] == true ||
          feed?['ok'] == false || entry is! Map || entry['version'] is! String ||
          SemVer.tryParse(entry['version'] as String) == null ||
          (updated != null && now.difference(updated) > sharedFeedCacheTtl);
      final candidate = feed == null ? null : _parseReleaseFromFeed(feed, app.repo!);
      if ((_operatingSystem == 'linux' && (stale || (force && updated != null))) ||
          (_isWindows && (stale || force || candidate == null))) {
        // A shared feed can return HTTP 200 with stale data when the server
        // hits its GitHub quota. A manual check also bypasses the catalog's TTL.
        final gh = await _fetchGitHubLatestRelease();
        final release = gh.release;
        if (release != null) {
          error = null;
          backoffUntil = null;
          latest = isNewerStableVersion(release.version, app.version) &&
                  release.assets.isNotEmpty &&
                  hasAssetsForCurrentPlatform(release.assets, operatingSystem: _operatingSystem)
              ? release
              : null;
        } else {
          if (gh.errorCode == null) latest = null;
          error = gh.errorMessage;
          if (gh.errorCode == 'rate_limited') {
            backoffUntil = _store.readAppCache(app.id)?.backoffUntil ?? backoffUntil;
          }
          // Preserve a previously verified update across a transient outage.
          if (gh.errorCode != null && candidate != null &&
              (latest == null || isNewerStableVersion(candidate.version, latest.version))) {
            latest = candidate;
          }
        }
      } else if (feed != null) {
        latest = candidate;
      }
    } else {
      latest = null;
    }

    // 2. Desktop compatibility check (feed + fast local probes).
    CompatResult compat = CompatResult.ok;
    if (effectivePrefs.compat && supportsDesktopCompatibility) {
      final compatFeed = await _fetchSharedJsonFeed(
        url: compatUrl,
        force: force,
        now: now,
        readCache: _store.readCompatCache,
        writeCache: _store.writeCompatCache,
      );
      if (compatFeed.etag != null) etags['compat'] = compatFeed.etag!;
      if (compatFeed.backoffUntil != null) {
        backoffUntil = backoffUntil == null || compatFeed.backoffUntil!.isAfter(backoffUntil)
            ? compatFeed.backoffUntil
            : backoffUntil;
      }

      final trackedPkgs = extractCompatTrackedPackages(compatFeed.body);
      final pacmanPkgs = await probeCompatPacmanPackages(
        packages: trackedPkgs,
        // ignore: deprecated_member_use_from_same_package
        run: _runCommand,
        which: _which,
      );
      final lddMissing = await probeSelfLdd(
        exePath: _installProbe.exePath.isEmpty ? '/proc/self/exe' : _installProbe.exePath,
        // ignore: deprecated_member_use_from_same_package
        run: _runCommand,
        which: _which,
      );

      final desktop = detectDesktop(_env).name;
      compat = evaluateAppCompat(
        manifest: compatFeed.body,
        appIds: {app.id, app.catalogId},
        appVersion: app.version,
        desktop: desktop,
        installedPackages: pacmanPkgs ?? const {},
        missingLibs: lddMissing ?? const [],
        language: _language,
        probeFailed: pacmanPkgs == null && lddMissing == null,
      );
    }

    final jitter = _jitterSeconds ?? (_rng.nextInt(2401) - 1200);
    final nextDue = computeNextDue(effectivePrefs.schedule, now, jitterSeconds: jitter);

    // Re-read just before writing so concurrent skip(), _recordAttempt(), or pendingFrom survive.
    final freshCache = _store.readAppCache(app.id) ?? const AppUpdateCache();
    final mergedEtags = <String, String>{...freshCache.etags, ...etags};
    final merged = freshCache.copyWith(
      checkedAt: now,
      nextDue: nextDue,
      clearNextDue: nextDue == null,
      backoffUntil: backoffUntil,
      clearBackoff: backoffUntil == null || !now.isBefore(backoffUntil),
      current: app.version,
      latest: latest?.version,
      clearLatest: latest == null,
      releaseUrl: latest?.releaseUrl,
      clearReleaseUrl: latest == null,
      assets: latest?.assets ?? const [],
      compat: compat,
      etags: mergedEtags,
    );
    _store.writeAppCache(app.id, merged);

    final nextStatus = _buildStatus(merged, effectivePrefs, error: error, checking: false);
    _emit(nextStatus);
    _scheduleNextCheck(effectivePrefs, merged);
    return nextStatus;
  }

  /// Downloads, verifies, and atomically installs the latest update for [app].
  ///
  /// Emits [UpdateProgress] phases ending in [UpdateRestarting] or [UpdateFailed].
  /// Caller invokes [relaunch] and exits upon receiving [UpdateRestarting].
  Stream<UpdateProgress> updateNow() async* {
    if (_disposed) {
      yield const UpdateFailed('disposed', 'Updater has been disposed.');
      return;
    }

    final now = _clock().toUtc();
    if (_updatedFromAt != null && now.difference(_updatedFromAt!) < const Duration(seconds: 60)) {
      yield const UpdateFailed('cooldown', 'Please wait a moment before updating again.');
      return;
    }

    final progressController = StreamController<UpdateProgress>();
    unawaited(_runUpdateWorkflow(progressController));
    yield* progressController.stream;
  }

  Future<void> _runUpdateWorkflow(StreamController<UpdateProgress> sink) async {
    try {
      final ran = await _store.tryWithAppUpdateLock<bool>(app.id, () async {
        await _executeUpdateLocked(sink);
        return true;
      });
      if (ran == null) {
        sink.add(const UpdateFailed('already_running', 'An update is already running in another window.'));
      }
    } on Object catch (e) {
      sink.add(UpdateFailed('unexpected', sanitizeCompatText('$e', maxLength: 180)));
    } finally {
      await sink.close();
    }
  }

  Future<void> _executeUpdateLocked(StreamController<UpdateProgress> sink) async {
    // Custom update backend (e.g. maprisma-settings' own self-update helper).
    if (customUpdate != null && _mode != InstallMode.dev) {
      sink.add(const UpdateInstalling());
      try {
        await customUpdate!();
        final targetVer = _current.latest?.version ?? app.version;
        _recordAttempt(targetVer, 'ok', pendingFrom: app.version, pendingTarget: targetVer);
        sink.add(const UpdateRestarting());
      } on Object catch (e) {
        _recordAttempt(_current.latest?.version ?? app.version, 'failed:custom');
        sink.add(UpdateFailed('custom_failed', sanitizeCompatText('$e', maxLength: 180)));
      }
      return;
    }

    final windows = _windows;
    const busy = UpdateFailed('busy', 'Save your work and finish active tasks before updating.');
    if (windows != null && canUpdate?.call() == false) {
      sink.add(busy);
      return;
    }
    if (windows == null && _mode != InstallMode.appImage) {
      sink.add(const UpdateFailed('unsupported_mode', 'This installation does not support self-update.'));
      return;
    }

    final repo = app.repo;
    if (repo == null || !isValidUpdateRepo(repo)) {
      sink.add(const UpdateFailed('no_repo', 'App has no public repository.'));
      return;
    }

    final appImagePath = _env['APPIMAGE'] ?? '';
    if (windows == null && !isSafeAppImageTarget(appImagePath, probe: _installProbe)) {
      sink.add(const UpdateFailed('unsafe_target', 'AppImage location is not eligible for in-place update.'));
      return;
    }

    sink.add(const UpdateChecking());

    var release = _current.latest;
    if (release == null) {
      final refreshed = await checkNow(force: true);
      release = refreshed.latest;
    }
    if (release == null || !isNewerStableVersion(release.version, app.version)) {
      sink.add(const UpdateFailed('no_update', 'No newer update is available.'));
      return;
    }

    final targetVersion = release.version;
    final expectedName = windows?.asset ?? app.expectedAppImageName(targetVersion);
    final expectedShaName = app.expectedSha256Name(expectedName);

    // Resolve asset metadata from releases.php or fall back to GitHub Releases API.
    // Always verify strict GitHub repo URL pinning and require the .sha256 sidecar from GitHub.
    var assets = release.assets;
    ReleaseAsset? binaryAsset = _findAsset(assets, expectedName);
    ReleaseAsset? sidecarAsset = _findAsset(assets, expectedShaName);

    if (binaryAsset != null &&
        !isPinnedGitHubReleaseAssetUri(
          binaryAsset.url,
          repo: repo,
          version: targetVersion,
          assetName: expectedName,
        )) {
      _recordAttempt(targetVersion, 'failed:disallowed_host');
      sink.add(const UpdateFailed('disallowed_host', 'Release download URL is not pinned to this repository on GitHub.'));
      return;
    }
    if (sidecarAsset != null &&
        !isPinnedGitHubReleaseAssetUri(
          sidecarAsset.url,
          repo: repo,
          version: targetVersion,
          assetName: expectedShaName,
        )) {
      _recordAttempt(targetVersion, 'failed:disallowed_host');
      sink.add(const UpdateFailed('disallowed_host', 'Checksum URL is not pinned to this repository on GitHub.'));
      return;
    }

    final feedInlineSha = binaryAsset?.sha256;

    if (binaryAsset == null || sidecarAsset == null) {
      final gh = await _fetchGitHubLatestRelease(targetVersion);
      if (gh.errorCode != null) {
        _recordAttempt(targetVersion, 'failed:${gh.errorCode}');
        sink.add(UpdateFailed(gh.errorCode!, gh.errorMessage));
        return;
      }
      assets = gh.release!.assets;
      binaryAsset = _findAsset(assets, expectedName);
      sidecarAsset = _findAsset(assets, expectedShaName);
    }

    if (binaryAsset == null) {
      _recordAttempt(targetVersion, 'failed:asset_missing');
      sink.add(UpdateFailed('asset_missing', 'Expected release asset $expectedName was not found.'));
      return;
    }
    if (!isPinnedGitHubReleaseAssetUri(
      binaryAsset.url,
      repo: repo,
      version: targetVersion,
      assetName: expectedName,
    )) {
      _recordAttempt(targetVersion, 'failed:disallowed_host');
      sink.add(const UpdateFailed('disallowed_host', 'Release download URL is not pinned to this repository on GitHub.'));
      return;
    }
    if (binaryAsset.size > maxUpdateBinaryBytes) {
      _recordAttempt(targetVersion, 'failed:asset_too_large');
      sink.add(const UpdateFailed('asset_too_large', 'Release asset exceeds the 512 MiB safety limit.'));
      return;
    }

    if (sidecarAsset == null) {
      _recordAttempt(targetVersion, 'failed:missing_checksum');
      sink.add(const UpdateFailed('missing_checksum', 'No verified GitHub .sha256 sidecar is available for this release.'));
      return;
    }
    if (!isPinnedGitHubReleaseAssetUri(
      sidecarAsset.url,
      repo: repo,
      version: targetVersion,
      assetName: expectedShaName,
    )) {
      _recordAttempt(targetVersion, 'failed:disallowed_host');
      sink.add(const UpdateFailed('disallowed_host', 'Checksum URL is not pinned to this repository on GitHub.'));
      return;
    }

    // Fetch and verify the required .sha256 sidecar directly from GitHub.
    String sidecarSha;
    try {
      final shaReply = await _fetcher.get(
        sidecarAsset.url.toString(),
        maxBytes: maxSha256SidecarBytes,
      );
      if (!shaReply.ok) {
        _recordAttempt(targetVersion, 'failed:checksum_fetch');
        sink.add(UpdateFailed('checksum_fetch', 'Checksum file download failed (HTTP ${shaReply.status}).'));
        return;
      }
      final parsedSha = parseSha256Sidecar(shaReply.body, expectedName);
      if (parsedSha == null) {
        _recordAttempt(targetVersion, 'failed:invalid_checksum_file');
        sink.add(const UpdateFailed('invalid_checksum_file', 'Checksum file format is invalid.'));
        return;
      }
      sidecarSha = parsedSha;
    } on FetchError catch (e) {
      _recordAttempt(targetVersion, 'failed:checksum_fetch');
      sink.add(UpdateFailed('checksum_fetch', e.message));
      return;
    }

    // Cross-check any inline hash (from releases.php and/or GitHub release digest) against the sidecar.
    final ghInlineSha = binaryAsset.sha256;
    if (feedInlineSha != null && !constantTimeEqualsHex(feedInlineSha, sidecarSha)) {
      _recordAttempt(targetVersion, 'failed:checksum_mismatch');
      sink.add(const UpdateFailed('checksum_mismatch', 'Inline SHA-256 and .sha256 sidecar do not match.'));
      return;
    }
    if (ghInlineSha != null && !constantTimeEqualsHex(ghInlineSha, sidecarSha)) {
      _recordAttempt(targetVersion, 'failed:checksum_mismatch');
      sink.add(const UpdateFailed('checksum_mismatch', 'Release digest and .sha256 sidecar do not match.'));
      return;
    }
    final expectedSha = sidecarSha;

    final downloadCap = binaryAsset.size > 0
        ? min(binaryAsset.size, maxUpdateBinaryBytes)
        : maxUpdateBinaryBytes;
    final downloadUrl = binaryAsset.url;

    sink.add(UpdateDownloading(0, binaryAsset.size));

    try {
      Future<void> download(void Function(List<int>) writeChunk) => _downloader(
        downloadUrl,
        maxBytes: downloadCap,
        onChunk: writeChunk,
        onProgress: (got, total) => sink.add(UpdateDownloading(got, total)),
      );
      if (windows != null) {
        final staged = await stageWindowsUpdate(
          target: windows,
          version: targetVersion,
          current: app.version,
          expectedSha256: expectedSha,
          size: binaryAsset.size,
          verifySignature: verifySignature,
          onVerifying: () => sink.add(const UpdateVerifying()),
          onInstalling: () => sink.add(const UpdateInstalling()),
          streamBody: download,
        );
        if (canUpdate?.call() == false) {
          staged.work.deleteSync(recursive: true);
          sink.add(busy);
          return;
        }
        _pendingWindows = staged;
      } else {
        await atomicSwapAppImage(
          appImagePath: appImagePath,
          expectedSha256: expectedSha,
          euid: _installProbe.effectiveUid,
          verifySignature: verifySignature,
          debugBeforeSwapHook: debugBeforeSwapHook,
          onVerifying: () => sink.add(const UpdateVerifying()),
          onInstalling: () => sink.add(const UpdateInstalling()),
          streamBody: download,
        );
      }
    } on UpdateSwapException catch (e) {
      _recordAttempt(targetVersion, 'failed:${e.code}');
      sink.add(UpdateFailed(e.code, e.message));
      return;
    } on FetchError catch (e) {
      _recordAttempt(targetVersion, 'failed:download_failed');
      sink.add(UpdateFailed('download_failed', e.message));
      return;
    }

    _recordAttempt(targetVersion, 'ok', pendingFrom: app.version, pendingTarget: targetVersion);
    if (windows == null) _pendingRelaunchPath = appImagePath;
    sink.add(const UpdateRestarting());
  }

  /// Starts the Windows handoff helper or launches the replaced AppImage in a detached session with sanitized environment variables
  /// and loop-guard markers (`MAPRISMA_UPDATED_FROM`, `MAPRISMA_UPDATE_JOB`).
  ///
  /// Returns `true` when the caller should exit (a new process was spawned, or `app.isTray`
  /// is `true` so COSMIC/KDE restarts the applet cleanly). Returns `false` when no new process
  /// was spawned (e.g. after a non-AppImage `customUpdate`), so the caller should prompt the
  /// user to restart manually rather than quitting unexpectedly.
  Future<bool> relaunch() async {
    final windows = _pendingWindows;
    if (windows != null) {
      final system = _env['SystemRoot'] ?? r'C:\Windows';
      final helper = p.join(system, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
      _pendingWindows = null;
      try {
        await _spawnDetached(
          helper,
          const ['-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command', windowsUpdateScript],
          {..._sanitizedChildEnv(), ...windows.parameters},
        );
        return true;
      } catch (_) {
        if (windows.work.existsSync()) windows.work.deleteSync(recursive: true);
        rethrow;
      }
    }
    if (app.isTray) return true;
    final target = _pendingRelaunchPath ?? (_mode == InstallMode.appImage ? _env['APPIMAGE'] : null);
    if (target == null || target.isEmpty) return false;

    final cleanEnv = _sanitizedChildEnv();
    cleanEnv['MAPRISMA_UPDATED_FROM'] = app.version;
    cleanEnv['MAPRISMA_UPDATE_JOB'] = app.id;

    await _spawnDetached(target, const [], cleanEnv);
    return true;
  }

  /// Opens the verified HTTPS release page in the default browser (`xdg-open`).
  Future<void> openReleasePage() async {
    final uri = _current.latest?.releaseUrl;
    if (uri == null) return;
    if (!isAllowedReleasePageUri(uri, extraAllowedHosts: extraAllowedHosts)) return;

    if (_urlOpener != null) {
      await _urlOpener(uri);
      return;
    }
    if (Platform.isWindows) {
      final sysRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
      final rundll = '$sysRoot\\System32\\rundll32.exe';
      await _spawnDetached(rundll, ['url.dll,FileProtocolHandler', uri.toString()], _sanitizedChildEnv());
      return;
    }
    final xdgOpen = _which('xdg-open');
    if (xdgOpen == null) return;
    await _spawnDetached(xdgOpen, [uri.toString()], _sanitizedChildEnv());
  }

  String? _settingsCommand(String command) {
    if (_isWindows) return null;
    if (_operatingSystem != 'linux') return _which(command);
    if (!settingsManagesApp(app, _installProbe.exePath, _mode, _env)) return null;
    // Desktop launchers often omit ~/.local/bin from PATH.
    final home = userHome(_env);
    if (home != '/' && p.isAbsolute(home)) {
      final local = whichCommand(p.join(home, '.local', 'bin', command));
      if (local != null) return local;
    }
    final path = _which(command);
    return path != null && p.isAbsolute(path) ? path : null;
  }

  /// Starts a Settings job detached so it can finish after replacing this app.
  /// Settings owns progress notifications and restarting the updated app.
  Future<void> launchSettingsUpdate() async {
    final cli = _settingsCommand('maprisma-settings-core');
    if (cli == null || _current.action != UpdateAction.viaSettings || _disposed) {
      throw StateError('The running app is not managed by Maprisma Settings.');
    }
    final env = _sanitizedChildEnv();
    if (_operatingSystem == 'linux') {
      env['MAPRISMA_UPDATE_FROM_APP'] = app.catalogId;
      env['MAPRISMA_UPDATE_TARGET'] = SemVer.tryParse(_current.latest!.version)!.normalized;
    }
    await _spawnDetached(cli, ['update', app.catalogId], env);
  }

  /// Marks [version] as skipped in the per-app cache and updates [status].
  Future<void> skip(String version) async {
    if (_disposed) return;
    final trimmed = version.trim();
    if (trimmed.isEmpty) return;
    final cache = (_store.readAppCache(app.id) ?? const AppUpdateCache()).copyWith(skipped: trimmed);
    _store.writeAppCache(app.id, cache);
    _emitStatusFromCache(cache, await prefs());
  }

  /// Returns effective preferences for [app] from `~/.config/maprisma/updates.json`.
  Future<UpdatePrefs> prefs() async => _store.readConfig().prefsFor(app.id);

  /// Updates this app's preferences in `~/.config/maprisma/updates.json`, reschedules
  /// background checks, and updates [status].
  Future<void> setPrefs(UpdatePrefs nextPrefs) async {
    if (_disposed) return;
    await _store.writeAppPrefs(app.id, nextPrefs);
    final cache = _store.readAppCache(app.id);
    _emitStatusFromCache(cache, nextPrefs);
    _scheduleNextCheck(nextPrefs, cache);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _scheduleTimer?.cancel();
    _scheduleTimer = null;
    _ownedHttp?.close();
    _controller.close();
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  Map<String, String> _sanitizedChildEnv() {
    var oldAppDir = _env['APPDIR'] ?? '';
    while (oldAppDir.length > 1 && oldAppDir.endsWith('/')) {
      oldAppDir = oldAppDir.substring(0, oldAppDir.length - 1);
    }
    final hasAppDir = oldAppDir.isNotEmpty && oldAppDir != '/';

    bool isUnderOldAppDir(String entry) {
      if (!hasAppDir || entry.isEmpty) return false;
      return entry == oldAppDir || entry.startsWith('$oldAppDir/');
    }

    final clean = Map<String, String>.from(_env)
      ..remove('APPIMAGE')
      ..remove('APPDIR')
      ..remove('ARGV0')
      ..remove('OWD')
      ..remove('MAPRISMA_UPDATED_FROM')
      ..remove('MAPRISMA_UPDATE_FROM_APP')
      ..remove('MAPRISMA_UPDATE_TARGET')
      ..remove('MAPRISMA_UPDATE_JOB');

    if (hasAppDir && !_isWindows) {
      const listVars = [
        'LD_LIBRARY_PATH',
        'PATH',
        'XDG_DATA_DIRS',
        'GSETTINGS_SCHEMA_DIR',
        'QT_PLUGIN_PATH',
      ];
      for (final key in listVars) {
        final raw = clean[key];
        if (raw == null) continue;
        final kept = [
          for (final entry in raw.split(':'))
            if (entry.isNotEmpty && !isUnderOldAppDir(entry)) entry,
        ];
        if (kept.isEmpty) {
          clean.remove(key);
        } else {
          clean[key] = kept.join(':');
        }
      }

      final gdkPixbuf = clean['GDK_PIXBUF_MODULE_FILE'];
      if (gdkPixbuf != null && (gdkPixbuf.isEmpty || isUnderOldAppDir(gdkPixbuf))) {
        clean.remove('GDK_PIXBUF_MODULE_FILE');
      }
    }

    return clean;
  }

  AppUpdateCache? _handlePostRelaunchGuard(AppUpdateCache? cache) {
    final envFrom = (_env['MAPRISMA_UPDATED_FROM'] ?? '').trim();
    final job = (_env['MAPRISMA_UPDATE_JOB'] ?? '').trim();
    final envMatches = envFrom.isNotEmpty && (job.isEmpty || job == app.id);
    final persistedFrom = (cache?.pendingFrom ?? '').trim();
    final updatedFrom = envMatches ? envFrom : persistedFrom;
    if (updatedFrom.isEmpty) return cache;

    final now = _clock().toUtc();
    _updatedFromAt = now;

    final currentSemver = SemVer.tryParse(app.version);
    final fromSemver = SemVer.tryParse(updatedFrom);
    final curCache = cache ?? const AppUpdateCache();

    // Did the update fail to take effect (still running <= previous version)?
    final notApplied = currentSemver != null && fromSemver != null
        ? currentSemver.compareTo(fromSemver) <= 0
        : compareCompatVersions(app.version, updatedFrom) <= 0;

    if (notApplied) {
      final targetVer = curCache.pendingTarget ?? curCache.lastAttempt?.version ?? curCache.latest ?? updatedFrom;
      final prevCount = curCache.lastAttempt?.version == targetVer ? (curCache.lastAttempt?.count ?? 0) : 0;
      final updated = curCache.copyWith(
        current: app.version,
        lastAttempt: UpdateAttempt(
          version: targetVer,
          result: 'failed:not-applied',
          at: now,
          count: prevCount + 1,
        ),
        clearPendingFrom: true,
        clearPendingTarget: true,
      );
      _store.writeAppCache(app.id, updated);
      return updated;
    }

    // Update succeeded! Record ok, clear pending swap markers, and clear outdated latest/skipped.
    var updated = curCache.copyWith(
      current: app.version,
      lastAttempt: UpdateAttempt(version: app.version, result: 'ok', at: now, count: 1),
      clearPendingFrom: true,
      clearPendingTarget: true,
    );
    if (updated.latest != null && !isNewerStableVersion(updated.latest!, app.version)) {
      updated = updated.copyWith(clearLatest: true, clearReleaseUrl: true, assets: const []);
    }
    if (updated.skipped != null && !isNewerStableVersion(updated.skipped!, app.version)) {
      updated = updated.copyWith(clearSkipped: true);
    }
    _store.writeAppCache(app.id, updated);
    return updated;
  }

  void _recordAttempt(
    String version,
    String result, {
    String? pendingFrom,
    String? pendingTarget,
  }) {
    final now = _clock().toUtc();
    final cur = _store.readAppCache(app.id) ?? const AppUpdateCache();
    final prevCount = cur.lastAttempt?.version == version ? (cur.lastAttempt?.count ?? 0) : 0;
    final nextCount = result == 'ok' ? 1 : prevCount + 1;
    final updated = cur.copyWith(
      current: app.version,
      lastAttempt: UpdateAttempt(version: version, result: result, at: now, count: nextCount),
      pendingFrom: pendingFrom,
      pendingTarget: pendingTarget,
    );
    _store.writeAppCache(app.id, updated);
    final effectivePrefs = _store.readConfig().prefsFor(app.id);
    _emit(_buildStatus(updated, effectivePrefs));
  }

  Future<_SharedFeedResult> _fetchSharedJsonFeed({
    required String url,
    required bool force,
    required DateTime now,
    required SharedFeedCacheEntry? Function() readCache,
    required void Function(SharedFeedCacheEntry) writeCache,
  }) async {
    final feedKey = '${_paths.fetchLockFile}\x00$url';
    final inFlight = _inFlightFeeds[feedKey];
    if (inFlight != null) return inFlight;

    final future = _store.withSharedFetchLock<_SharedFeedResult>(
      () async {
        final cached = readCache();
        if (!force && cached != null && cached.isFresh(now)) {
          return (body: cached.body, etag: cached.etag, backoffUntil: null, error: null);
        }

        try {
          final reply = await _fetcher.get(
            url,
            maxBytes: maxUpdateApiBytes,
            etag: cached?.etag,
          );

          if (reply.status == 304 && cached != null) {
            final refreshed = SharedFeedCacheEntry(
              fetchedAt: now,
              etag: reply.etag ?? cached.etag,
              body: cached.body,
            );
            writeCache(refreshed);
            return (body: cached.body, etag: refreshed.etag, backoffUntil: null, error: null);
          }

          if (reply.status == 403 || reply.status == 429) {
            final backoff = reply is UpdateReply
                ? parseRateLimitBackoff(
                    retryAfter: reply.retryAfter,
                    rateLimitReset: reply.rateLimitReset,
                    now: now,
                  )
                : null;
            return (
              body: cached?.body,
              etag: cached?.etag,
              backoffUntil: backoff ?? now.add(const Duration(minutes: 15)),
              error: 'Rate limited (${reply.status})',
            );
          }

          if (reply.ok) {
            final decoded = jsonDecode(reply.body);
            if (decoded is Map<String, dynamic>) {
              final entry = SharedFeedCacheEntry(
                fetchedAt: now,
                etag: reply.etag,
                body: decoded,
              );
              writeCache(entry);
              return (body: decoded, etag: reply.etag, backoffUntil: null, error: null);
            }
            return (body: cached?.body, etag: cached?.etag, backoffUntil: null, error: 'Invalid JSON payload');
          }

          return (body: cached?.body, etag: cached?.etag, backoffUntil: null, error: 'HTTP ${reply.status}');
        } on FetchError catch (e) {
          return (body: cached?.body, etag: cached?.etag, backoffUntil: null, error: e.message);
        } on Object catch (e) {
          return (
            body: cached?.body,
            etag: cached?.etag,
            backoffUntil: null,
            error: sanitizeCompatText('$e', maxLength: 160),
          );
        }
      },
      onTimeout: () {
        final cached = readCache();
        return (
          body: cached?.body,
          etag: cached?.etag,
          backoffUntil: null,
          error: cached == null ? 'Timed out waiting for shared feed lock' : null,
        );
      },
    );

    _inFlightFeeds[feedKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightFeeds[feedKey], future)) {
        _inFlightFeeds.remove(feedKey);
      }
    }
  }

  ReleaseInfo? _parseReleaseFromFeed(Map<String, dynamic> feed, String repo) {
    final repos = feed['repos'];
    if (repos is! Map) return null;
    final entry = repos[repo];
    if (entry is! Map) return null;

    final rawVersion = entry['version'];
    if (rawVersion is! String) return null;
    final semver = SemVer.tryParse(rawVersion);
    if (semver == null || semver.isPreRelease) return null;
    if (!isNewerStableVersion(semver.normalized, app.version)) return null;

    final rawUrl = entry['releaseUrl'] ?? entry['release_url'];
    Uri? releaseUri;
    if (rawUrl is String && rawUrl.isNotEmpty) {
      final parsed = Uri.tryParse(rawUrl);
      if (parsed != null && isAllowedReleasePageUri(parsed, extraAllowedHosts: extraAllowedHosts)) {
        releaseUri = parsed;
      }
    }
    releaseUri ??= Uri.parse('https://github.com/$repo/releases/tag/v${semver.normalized}');

    final assets = <ReleaseAsset>[];
    final rawAssets = entry['assets'];
    if (rawAssets is List) {
      for (final rawAsset in rawAssets) {
        final asset = ReleaseAsset.fromJson(rawAsset);
        if (asset != null &&
            isPinnedGitHubReleaseAssetUri(
              asset.url,
              repo: repo,
              version: semver.normalized,
              assetName: asset.name,
            )) {
          assets.add(asset);
        }
      }
    }

    if (!_hasPlatformAssets(assets)) {
      return null;
    }

    return ReleaseInfo(
      version: semver.normalized,
      releaseUrl: releaseUri,
      assets: List.unmodifiable(assets),
    );
  }

  Future<({ReleaseInfo? release, String? errorCode, String? errorMessage})> _fetchGitHubLatestRelease([
    String? expectedVersion,
  ]) async {
    final repo = app.repo;
    if (repo == null || !isValidUpdateRepo(repo)) {
      return (release: null, errorCode: 'no_repo', errorMessage: 'App has no public repository.');
    }

    // The latest release can be Linux-only. Windows checks a bounded list,
    // or retrieves a specific tag when verifying a feed's missing sidecar.
    final endpoint = !_isWindows ? '/latest' : expectedVersion == null ? '?per_page=20' : '/tags/v$expectedVersion';
    final url = 'https://api.github.com/repos/$repo/releases$endpoint';
    final now = _clock().toUtc();

    try {
      // Do not send If-None-Match on this one-off verification call so retries never receive
      // a stale 304 referencing overwritten feed assets.
      final reply = await _fetcher.get(
        url,
        headers: const {
          'Accept': 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2022-11-28',
        },
        maxBytes: _isWindows ? 4 * maxUpdateApiBytes : maxUpdateApiBytes,
      );

      if (reply.status == 403 || reply.status == 429) {
        final backoff = reply is UpdateReply
            ? parseRateLimitBackoff(
                retryAfter: reply.retryAfter,
                rateLimitReset: reply.rateLimitReset,
                now: now,
              )
            : null;
        final fresh = _store.readAppCache(app.id) ?? const AppUpdateCache();
        _store.writeAppCache(
          app.id,
          fresh.copyWith(backoffUntil: backoff ?? now.add(const Duration(minutes: 15))),
        );
        return (release: null, errorCode: 'rate_limited', errorMessage: 'GitHub API rate limit reached.');
      }

      if (!reply.ok) {
        return (
          release: null,
          errorCode: 'github_http_${reply.status}',
          errorMessage: 'GitHub API returned HTTP ${reply.status}.',
        );
      }

      final decoded = jsonDecode(reply.body);
      if (_isWindows && expectedVersion == null) {
        if (decoded is! List) {
          return (release: null, errorCode: 'invalid_release', errorMessage: 'Invalid GitHub releases list.');
        }
        ReleaseInfo? newest;
        for (final entry in decoded) {
          final release = _parseGitHubRelease(entry, repo, null).release;
          if (release != null && _hasPlatformAssets(release.assets) &&
              (newest == null || isNewerStableVersion(release.version, newest.version))) {
            newest = release;
          }
        }
        return (release: newest, errorCode: null, errorMessage: null);
      }
      return _parseGitHubRelease(decoded, repo, expectedVersion);
    } on FetchError catch (e) {
      return (release: null, errorCode: 'network_error', errorMessage: e.message);
    } on Object catch (e) {
      return (
        release: null,
        errorCode: 'network_error',
        errorMessage: sanitizeCompatText('$e', maxLength: 160),
      );
    }
  }

  ({ReleaseInfo? release, String? errorCode, String? errorMessage}) _parseGitHubRelease(
    Object? decoded,
    String repo,
    String? expectedVersion,
  ) {
    if (decoded is! Map<String, dynamic>) {
      return (release: null, errorCode: 'invalid_release', errorMessage: 'Invalid GitHub release JSON.');
    }
    if (decoded['prerelease'] == true || decoded['draft'] == true) {
      return (release: null, errorCode: 'prerelease_refused', errorMessage: 'Pre-release versions are refused.');
    }
    final tagRaw = decoded['tag_name'];
    final ghVer = tagRaw is String ? SemVer.tryParse(tagRaw) : null;
    if (ghVer == null || ghVer.isPreRelease || (expectedVersion != null && ghVer.normalized != expectedVersion)) {
      return (
        release: null,
        errorCode: 'version_mismatch',
        errorMessage: 'Release version does not match GitHub tag_name.',
      );
    }
    final rawAssets = decoded['assets'];
    final assets = <ReleaseAsset>[
      if (rawAssets is List)
        for (final item in rawAssets)
          if (item is Map)
            // GitHub's url is an API resource. Only browser_download_url
            // points to the pinned, user-downloadable release file.
            if (ReleaseAsset.fromJson({...item, 'url': item['browser_download_url']}) case final asset?)
              if (isPinnedGitHubReleaseAssetUri(
                asset.url,
                repo: repo,
                version: ghVer.normalized,
                assetName: asset.name,
              ))
                asset,
    ];
    return (
      release: ReleaseInfo(
        version: ghVer.normalized,
        releaseUrl: Uri.https('github.com', '/$repo/releases/tag/v${ghVer.normalized}'),
        assets: List.unmodifiable(assets),
      ),
      errorCode: null,
      errorMessage: null,
    );
  }

  ReleaseAsset? _findAsset(List<ReleaseAsset> assets, String exactName) {
    for (final a in assets) {
      if (a.name == exactName) return a;
    }
    return null;
  }

  ReleaseInfo? _releaseFromCache(AppUpdateCache? cache) {
    if (_unknownBuild || cache == null || cache.latest == null) return null;
    if (!isNewerStableVersion(cache.latest!, app.version)) return null;
    final uri = cache.releaseUrl;
    if (uri == null || !isAllowedReleasePageUri(uri, extraAllowedHosts: extraAllowedHosts)) {
      return null;
    }
    if (!_hasPlatformAssets(cache.assets)) {
      return null;
    }
    return ReleaseInfo(version: cache.latest!, releaseUrl: uri, assets: cache.assets);
  }

  UpdateStatus _buildStatus(
    AppUpdateCache? cache,
    UpdatePrefs effectivePrefs, {
    String? error,
    bool checking = false,
  }) {
    final latest = _releaseFromCache(cache);
    final compat = effectivePrefs.compat ? (cache?.compat ?? CompatResult.unknown) : CompatResult.ok;
    final action = resolveUpdateAction(
      app: app,
      mode: _mode,
      latest: latest,
      skippedVersion: cache?.skipped,
      lastAttempt: cache?.lastAttempt,
      hasCustomUpdate: customUpdate != null || _windows != null,
      which: _settingsCommand,
      extraAllowedHosts: extraAllowedHosts,
    );
    return UpdateStatus(
      current: app.version,
      latest: latest,
      compat: compat,
      mode: _mode,
      checkedAt: cache?.checkedAt,
      action: action,
      error: error,
      skippedVersion: cache?.skipped,
      checking: checking,
    );
  }

  void _emitStatusFromCache(AppUpdateCache? cache, UpdatePrefs effectivePrefs) {
    _emit(_buildStatus(cache, effectivePrefs));
  }

  void _emit(UpdateStatus next) {
    _current = next;
    if (!_disposed && !_controller.isClosed) {
      _controller.add(next);
    }
  }

  void _scheduleNextCheck(UpdatePrefs effectivePrefs, AppUpdateCache? cache) {
    _scheduleTimer?.cancel();
    _scheduleTimer = null;
    if (_disposed) return;
    if (effectivePrefs.schedule != UpdateSchedule.daily && effectivePrefs.schedule != UpdateSchedule.weekly) {
      return;
    }
    final now = _clock().toUtc();
    var target = cache?.nextDue ?? computeNextDue(effectivePrefs.schedule, now);
    if (target == null) return;
    if (cache?.backoffUntil != null && cache!.backoffUntil!.isAfter(target)) {
      target = cache.backoffUntil!;
    }
    var delay = target.difference(now);
    if (delay.isNegative || delay < const Duration(seconds: 1)) {
      delay = const Duration(seconds: 60);
    }
    // Dart Timer caps gracefully; clamp to 24 h chunks so long weekly timers stay reliable.
    if (delay > const Duration(hours: 24)) {
      delay = const Duration(hours: 24);
    }
    _scheduleTimer = Timer(delay, () {
      if (_disposed) return;
      unawaited(checkNow(force: false));
    });
  }

  Future<void> _defaultDownload(
    Uri url, {
    required int maxBytes,
    required void Function(List<int> chunk) onChunk,
    void Function(int got, int total)? onProgress,
  }) async {
    final owned = _ownedHttp;
    if (owned != null) {
      return owned.download(url, maxBytes: maxBytes, onChunk: onChunk, onProgress: onProgress);
    }
    final temp = AllowlistedUpdateHttp(extraAllowedHosts: extraAllowedHosts);
    try {
      await temp.download(url, maxBytes: maxBytes, onChunk: onChunk, onProgress: onProgress);
    } finally {
      temp.close();
    }
  }

  static Future<void> _defaultSpawnDetached(
    String executable,
    List<String> arguments,
    Map<String, String> environment,
  ) async {
    await Process.start(
      executable,
      arguments,
      mode: ProcessStartMode.detached,
      workingDirectory: Platform.isWindows ? environment['MP_UPDATE_WORK'] : null,
      environment: environment,
      includeParentEnvironment: false,
    );
  }
}

/// Returns whether [assets] contains at least one downloadable artifact for
/// [operatingSystem] (defaults to [Platform.operatingSystem]).
///
/// Returns `true` when [assets] is empty (legacy feeds that omit `assets`) or
/// when [operatingSystem] is an unrecognized platform.
bool hasAssetsForCurrentPlatform(
  List<ReleaseAsset> assets, {
  String? operatingSystem,
}) {
  if (assets.isEmpty) return true;
  final os = (operatingSystem ?? Platform.operatingSystem).toLowerCase();

  switch (os) {
    case 'linux':
      const linuxExts = [
        '.appimage',
        '.tar.gz',
        '.tar.xz',
        '.tar.zst',
        '.deb',
        '.rpm',
        '.pkg.tar.zst',
      ];
      const nonLinuxMarkers = [
        'macos',
        'darwin',
        'windows',
        'win32',
        'win64',
      ];
      return assets.any((a) {
        final lower = a.name.toLowerCase();
        if (lower.endsWith('.sha256')) return false;
        if (nonLinuxMarkers.any(lower.contains)) return false;
        return linuxExts.any(lower.endsWith);
      });
    case 'windows':
      return assets.any((a) {
        final lower = a.name.toLowerCase();
        if (lower.endsWith('.sha256')) return false;
        return lower.endsWith('.exe') ||
            lower.endsWith('.msi') ||
            (lower.contains('windows') && lower.endsWith('.zip'));
      });
    case 'macos':
      return assets.any((a) {
        final lower = a.name.toLowerCase();
        if (lower.endsWith('.sha256')) return false;
        if (lower.endsWith('.dmg') || lower.endsWith('.pkg')) return true;
        final isMacTag = lower.contains('macos') || lower.contains('darwin');
        return isMacTag && (lower.endsWith('.zip') || lower.endsWith('.tar.gz'));
      });
    default:
      return true;
  }
}
