/// Pure, injectable install-mode detection and primary update-action resolution.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../files/paths.dart' show userHome;
import '../files/private_files.dart' show FileIdentity, fileIdentity, fileOwnerUid, whichCommand;
import 'models.dart';
import 'network.dart' show isPinnedGitHubReleaseAssetUri, maxUpdateBinaryBytes;
import 'version.dart' show isDevVersionString;

/// Injectable filesystem/environment probes for [detectInstallMode].
final class InstallProbeEnv {
  InstallProbeEnv({
    Map<String, String>? environment,
    String? exePath,
    this.euid,
    FileIdentity? Function(String path, {bool noFollow})? readIdentity,
    String? Function(String path)? canonicalPath,
    bool Function(String path)? exists,
    String? Function(String cmd)? which,
  }) : environment = environment ?? Platform.environment,
       exePath = exePath ?? _defaultExePath(),
       readIdentity = readIdentity ?? _defaultReadIdentity,
       canonicalPath = canonicalPath ?? _defaultCanonicalPath,
       exists = exists ?? _defaultExists,
       which = which ?? whichCommand;

  final Map<String, String> environment;
  final String exePath;
  final int? euid;
  final FileIdentity? Function(String path, {bool noFollow}) readIdentity;
  final String? Function(String path) canonicalPath;
  final bool Function(String path) exists;
  final String? Function(String cmd) which;

  int get effectiveUid => euid ?? fileOwnerUid;

  static String _defaultExePath() {
    try {
      return Link('/proc/self/exe').resolveSymbolicLinksSync();
    } on Object {
      return Platform.resolvedExecutable;
    }
  }

  static FileIdentity? _defaultReadIdentity(String path, {bool noFollow = true}) =>
      fileIdentity(path, noFollow: noFollow);

  static String? _defaultCanonicalPath(String path) {
    try {
      return File(path).resolveSymbolicLinksSync();
    } on Object {
      return null;
    }
  }

  static bool _defaultExists(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound;
}

String _trimDir(String dir) {
  var out = dir;
  while (out.length > 1 && out.endsWith('/')) {
    out = out.substring(0, out.length - 1);
  }
  return out;
}

bool _isPathUnderDir(String path, String dir) {
  final cleanDir = _trimDir(dir);
  if (cleanDir.isEmpty || cleanDir == '/') return false;
  return path == cleanDir || path.startsWith('$cleanDir/');
}

bool _isExeUnderAppDir(String exe, InstallProbeEnv probe) {
  final appDir = probe.environment['APPDIR'] ?? '';
  if (appDir.isEmpty) return false;
  if (_isPathUnderDir(exe, appDir)) return true;
  final canonicalAppDir = probe.canonicalPath(appDir);
  if (canonicalAppDir != null && _isPathUnderDir(exe, canonicalAppDir)) return true;
  return false;
}

/// Checks whether [appImagePath] satisfies every security precondition for atomic in-place
/// AppImage replacement:
/// - absolute and canonical (`realpath == appImagePath`)
/// - regular file owned by `euid`, single hard link, not a symlink
/// - parent directory owned by `euid`, not group/world-writable, not sticky, not `/tmp`
/// - `exePath` is under `$APPDIR` or equals [appImagePath].
bool isSafeAppImageTarget(
  String appImagePath, {
  required InstallProbeEnv probe,
}) {
  if (appImagePath.isEmpty || !appImagePath.startsWith('/') || appImagePath.contains('\x00')) {
    return false;
  }
  final canonical = probe.canonicalPath(appImagePath);
  if (canonical == null || canonical != appImagePath) return false;

  final uid = probe.effectiveUid;
  final fileInfo = probe.readIdentity(appImagePath, noFollow: true);
  if (fileInfo == null ||
      fileInfo.mode & 0xf000 != 0x8000 ||
      fileInfo.uid != uid ||
      fileInfo.links != 1) {
    return false;
  }

  final parent = p.dirname(appImagePath);
  final canonicalParent = probe.canonicalPath(parent);
  if (canonicalParent == null || canonicalParent == '/tmp' || parent == '/tmp') {
    return false;
  }
  final dirInfo = probe.readIdentity(parent, noFollow: true);
  if (dirInfo == null ||
      dirInfo.mode & 0xf000 != 0x4000 ||
      dirInfo.uid != uid ||
      dirInfo.mode & 0x12 != 0 ||
      dirInfo.mode & 0x200 != 0) {
    return false;
  }

  final exe = probe.exePath;
  if (exe.isNotEmpty) {
    final runningFromAppImage = _isExeUnderAppDir(exe, probe) || exe == appImagePath;
    if (!runningFromAppImage) return false;
  }
  return true;
}

bool _isAppImageActiveForApp(UpdateApp app, String appImagePath, InstallProbeEnv probe) {
  final exe = probe.exePath;
  if (exe.isEmpty) return false;
  if (_isExeUnderAppDir(exe, probe)) return true;
  if (exe == appImagePath) {
    final base = p.basename(appImagePath);
    if (base.toLowerCase().startsWith(app.assetPrefix.toLowerCase())) {
      return true;
    }
  }
  return false;
}

/// Detects how [app] is installed on this system.
///
/// Detection order (matches the security specification):
/// 1. **Dev**: `MAPRISMA_DEV=1`, `-dev`/`+dirty` version, exe under `build/` or `target/`,
///    or `.git` / `pubspec.yaml` / `Cargo.toml` in an ancestor directory above the exe.
/// 2. **AppImage**: `$APPIMAGE` is active for this process (`exe` under `$APPDIR`, or `exe == $APPIMAGE`
///    and basename starts with `app.assetPrefix`) and passes all safety preconditions; an inherited
///    `$APPIMAGE` from a parent AppImage is ignored so packaged installs fall through cleanly.
/// 3. **System**: exe under `/usr` or `/opt`, or exe / active `$APPIMAGE` not owned by `euid`.
/// 4. **User tarball**: user-owned install under `~/.local/`.
/// 5. **Unknown**: anything else.
InstallMode detectInstallMode(UpdateApp app, {InstallProbeEnv? probe}) {
  final envProbe = probe ?? InstallProbeEnv();
  final env = envProbe.environment;
  final exe = envProbe.exePath;
  final uid = envProbe.effectiveUid;
  final home = userHome(env);

  // 1. Development build checks (never allow self-swap to clobber a dev checkout).
  if (env['MAPRISMA_DEV'] == '1') return InstallMode.dev;
  if (isDevVersionString(app.version)) return InstallMode.dev;
  if (_isBuildArtifactPath(exe)) return InstallMode.dev;
  if (_hasRepoMarkerAbove(exe, home: home, exists: envProbe.exists)) return InstallMode.dev;

  // 2. AppImage check (only when $APPIMAGE actually belongs to this running process).
  final appImage = env['APPIMAGE'] ?? '';
  if (appImage.isNotEmpty && _isAppImageActiveForApp(app, appImage, envProbe)) {
    if (isSafeAppImageTarget(appImage, probe: envProbe)) {
      return InstallMode.appImage;
    }
    // Unsafe $APPIMAGE (e.g. root-owned, symlink, /tmp, world-writable dir):
    // if owned by another user (e.g. root), classify as system; else unknown.
    final info = envProbe.readIdentity(appImage, noFollow: true);
    if (info != null && info.uid != uid) {
      return InstallMode.system;
    }
    return InstallMode.unknown;
  }

  // 3. System package check (`/usr`, `/opt`, or not owned by euid).
  if (exe.startsWith('/usr/') || exe.startsWith('/opt/')) {
    return InstallMode.system;
  }
  if (exe.isNotEmpty) {
    final exeInfo = envProbe.readIdentity(exe, noFollow: false);
    if (exeInfo != null && exeInfo.uid != uid) {
      return InstallMode.system;
    }
  }

  // 4. User tarball / local install (`~/.local/...` owned by euid).
  final localPrefix = p.join(home, '.local');
  if (exe.isNotEmpty && (exe == localPrefix || exe.startsWith('$localPrefix/'))) {
    return InstallMode.userTarball;
  }

  return InstallMode.unknown;
}

bool _isBuildArtifactPath(String exePath) {
  if (exePath.isEmpty) return false;
  final segments = p.split(exePath);
  return segments.contains('build') || segments.contains('target');
}

bool _hasRepoMarkerAbove(
  String exePath, {
  required String home,
  required bool Function(String path) exists,
}) {
  if (exePath.isEmpty || !exePath.startsWith('/')) return false;
  final normalizedHome = _trimDir(home);
  var dir = _trimDir(p.dirname(exePath));
  for (var depth = 0; depth < 10; depth++) {
    if (dir.isEmpty || dir == '/' || dir == normalizedHome || dir == '/tmp' || dir == '/run') {
      break;
    }
    if (exists(p.join(dir, '.git')) ||
        exists(p.join(dir, 'pubspec.yaml')) ||
        exists(p.join(dir, 'Cargo.toml'))) {
      return true;
    }
    final parent = _trimDir(p.dirname(dir));
    if (parent == dir) break;
    dir = parent;
  }
  return false;
}

/// Checks whether [release] has a matching GitHub-pinned AppImage asset for [app],
/// or whether assets have not been fetched yet (in which case GitHub API can be queried on demand).
bool canSelfUpdateAppImage(
  UpdateApp app,
  ReleaseInfo release, {
  Set<String>? extraAllowedHosts,
}) {
  final repo = app.repo;
  if (repo == null || !isValidUpdateRepo(repo)) return false;
  if (release.assets.isEmpty) {
    // releases.php may omit assets on older server builds; GitHub API is fetched on click.
    return true;
  }
  final expectedName = app.expectedAppImageName(release.version);
  final expectedShaName = app.expectedSha256Name(expectedName);
  ReleaseAsset? appImageAsset;
  ReleaseAsset? sidecarAsset;
  for (final a in release.assets) {
    if (a.name == expectedName) appImageAsset = a;
    if (a.name == expectedShaName) sidecarAsset = a;
  }
  if (appImageAsset == null) return false;
  if (appImageAsset.size > maxUpdateBinaryBytes) return false;
  if (!isPinnedGitHubReleaseAssetUri(
    appImageAsset.url,
    repo: repo,
    version: release.version,
    assetName: expectedName,
  )) {
    return false;
  }

  if (sidecarAsset != null) {
    return isPinnedGitHubReleaseAssetUri(
      sidecarAsset.url,
      repo: repo,
      version: release.version,
      assetName: expectedShaName,
    );
  }

  // Sidecar not listed in feed — updateNow will verify via GitHub release API.
  return true;
}

/// Resolves the primary user-facing [UpdateAction] for the current update status.
UpdateAction resolveUpdateAction({
  required UpdateApp app,
  required InstallMode mode,
  required ReleaseInfo? latest,
  String? skippedVersion,
  UpdateAttempt? lastAttempt,
  bool hasCustomUpdate = false,
  String? Function(String cmd)? which,
  Set<String>? extraAllowedHosts,
}) {
  if (latest == null) return UpdateAction.none;
  if (skippedVersion != null && skippedVersion == latest.version) return UpdateAction.none;

  // Loop guard: after 2+ failed attempts (or not-applied) for the same version, degrade to manual.
  if (lastAttempt != null && lastAttempt.version == latest.version) {
    if (lastAttempt.result == 'failed:not-applied' || (lastAttempt.failed && lastAttempt.count >= 2)) {
      return UpdateAction.openReleasePage;
    }
  }

  // Custom backend (e.g. maprisma-settings' own self-update helper).
  if (hasCustomUpdate && mode != InstallMode.dev) {
    return UpdateAction.updateNow;
  }

  final findCmd = which ?? whichCommand;
  final hasSettingsCli = findCmd('maprisma-settings-core') != null;

  return switch (mode) {
    InstallMode.dev => UpdateAction.openReleasePage,
    InstallMode.appImage =>
      canSelfUpdateAppImage(app, latest, extraAllowedHosts: extraAllowedHosts)
          ? UpdateAction.updateNow
          : UpdateAction.openReleasePage,
    InstallMode.userTarball => hasSettingsCli ? UpdateAction.viaSettings : UpdateAction.openReleasePage,
    InstallMode.system =>
      (hasSettingsCli && app.catalogId != 'settings' && app.id != 'settings')
          ? UpdateAction.viaSettings
          : UpdateAction.pacmanHint,
    InstallMode.unknown => UpdateAction.openReleasePage,
  };
}
