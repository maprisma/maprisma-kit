import 'dart:io';

import 'package:path/path.dart' as p;

/// Which Linux desktop environment is running.
enum DesktopId { cosmic, kde, hyprland, gnome, other }

/// The user's home directory from [env] (defaults to [Platform.environment]).
String userHome([Map<String, String>? env]) {
  final e = env ?? Platform.environment;
  final home = e['HOME'] ?? '';
  if (home.isNotEmpty) return home;
  final profile = e['USERPROFILE'] ?? '';
  if (profile.isNotEmpty) return profile;
  final drive = e['HOMEDRIVE'] ?? '';
  final path = e['HOMEPATH'] ?? '';
  if (drive.isNotEmpty || path.isNotEmpty) return '$drive$path';
  return Platform.isWindows ? r'C:\' : '/';
}

bool _isWindowsEnv(Map<String, String>? env, Map<String, String> e) {
  if (env == null) return Platform.isWindows;
  if (e.containsKey('USERPROFILE') || e.containsKey('APPDATA') || e.containsKey('LOCALAPPDATA')) {
    return Platform.isWindows || !e.containsKey('HOME');
  }
  return false;
}

String _xdgDir(
  String key,
  String fallbackRelative, {
  required String windowsEnvKey,
  required List<String> windowsFallback,
  Map<String, String>? env,
}) {
  final e = env ?? Platform.environment;
  final windows = _isWindowsEnv(env, e);
  final value = e[key] ?? '';
  if (windows ? p.windows.isAbsolute(value) : value.startsWith('/')) return value;
  if (windows) {
    final winValue = e[windowsEnvKey] ?? '';
    if (p.windows.isAbsolute(winValue)) return winValue;
    return p.windows.joinAll([userHome(e), ...windowsFallback]);
  }
  return p.join(userHome(e), fallbackRelative);
}

/// `$XDG_CONFIG_HOME` if it is an absolute path, else `$HOME/.config` (or `%APPDATA%` on Windows).
String xdgConfigHome([Map<String, String>? env]) => _xdgDir(
      'XDG_CONFIG_HOME',
      '.config',
      windowsEnvKey: 'APPDATA',
      windowsFallback: const ['AppData', 'Roaming'],
      env: env,
    );

/// `$XDG_STATE_HOME` if it is an absolute path, else `$HOME/.local/state` (or `%LOCALAPPDATA%` on Windows).
String xdgStateHome([Map<String, String>? env]) => _xdgDir(
      'XDG_STATE_HOME',
      p.join('.local', 'state'),
      windowsEnvKey: 'LOCALAPPDATA',
      windowsFallback: const ['AppData', 'Local'],
      env: env,
    );

/// `$XDG_DATA_HOME` if it is an absolute path, else `$HOME/.local/share` (or `%LOCALAPPDATA%` on Windows).
String xdgDataHome([Map<String, String>? env]) => _xdgDir(
      'XDG_DATA_HOME',
      p.join('.local', 'share'),
      windowsEnvKey: 'LOCALAPPDATA',
      windowsFallback: const ['AppData', 'Local'],
      env: env,
    );

/// `$XDG_CACHE_HOME` if it is an absolute path, else `$HOME/.cache` (or `%LOCALAPPDATA%` on Windows).
String xdgCacheHome([Map<String, String>? env]) => _xdgDir(
      'XDG_CACHE_HOME',
      '.cache',
      windowsEnvKey: 'LOCALAPPDATA',
      windowsFallback: const ['AppData', 'Local'],
      env: env,
    );

/// Whether `HYPRLAND_INSTANCE_SIGNATURE` names a live Hyprland socket at
/// `$XDG_RUNTIME_DIR/hypr/<signature>/.socket.sock`.
///
/// The variable alone proves nothing: after a Hyprland session it can remain in
/// the systemd user environment while COSMIC or KDE is running.
bool hyprlandSocketLive(Map<String, String> env) {
  final signature = env['HYPRLAND_INSTANCE_SIGNATURE'] ?? '';
  final runtime = env['XDG_RUNTIME_DIR'] ?? '';
  if (signature.isEmpty || signature.contains('/') || signature.startsWith('.') || !runtime.startsWith('/')) {
    return false;
  }
  return FileSystemEntity.typeSync(p.join(runtime, 'hypr', signature, '.socket.sock')) !=
      FileSystemEntityType.notFound;
}

/// Detects the active desktop environment from [env] (defaults to
/// [Platform.environment]).
///
/// Precedence:
/// 1. [overrideEnvVar] (if provided) or `MAPRISMA_DESKTOP` when matching a [DesktopId] name.
/// 2. `XDG_CURRENT_DESKTOP` (trusted over session fallbacks when non-empty).
/// 3. `XDG_SESSION_DESKTOP`, then `DESKTOP_SESSION` (basename supported).
/// 4. A live Hyprland socket ([hyprlandSocketLive]).
/// 5. `KDE_FULL_SESSION == 'true'`.
/// 6. Otherwise [DesktopId.other].
DesktopId detectDesktop([Map<String, String>? env, String? overrideEnvVar]) {
  final e = env ?? Platform.environment;

  DesktopId? matchForced(String? raw) {
    final forced = raw?.trim().toLowerCase();
    if (forced == null || forced.isEmpty) return null;
    for (final d in DesktopId.values) {
      if (d.name == forced) return d;
    }
    return null;
  }

  if (overrideEnvVar != null) {
    final forced = matchForced(e[overrideEnvVar]);
    if (forced != null) return forced;
  }
  final globalForced = matchForced(e['MAPRISMA_DESKTOP']);
  if (globalForced != null) return globalForced;

  DesktopId? named(String? value) {
    final names = (value ?? '').toUpperCase().split(RegExp(r'[:/]'));
    if (names.contains('COSMIC')) return DesktopId.cosmic;
    if (names.contains('KDE') ||
        names.contains('PLASMA') ||
        names.contains('PLASMAWAYLAND') ||
        names.contains('PLASMAX11')) {
      return DesktopId.kde;
    }
    if (names.contains('HYPRLAND')) return DesktopId.hyprland;
    if (names.contains('GNOME')) return DesktopId.gnome;
    return null;
  }

  final current = e['XDG_CURRENT_DESKTOP'] ?? '';
  if (current.trim().isNotEmpty) return named(current) ?? DesktopId.other;

  final desktopSession = e['DESKTOP_SESSION'];
  final session = named(e['XDG_SESSION_DESKTOP']) ??
      named(desktopSession == null ? null : p.basename(desktopSession));
  if (session != null) return session;
  if (hyprlandSocketLive(e)) return DesktopId.hyprland;
  if (e['KDE_FULL_SESSION'] == 'true') return DesktopId.kde;
  return DesktopId.other;
}

/// Alias for [detectDesktop].
DesktopId desktopKind([Map<String, String>? env, String? overrideEnvVar]) =>
    detectDesktop(env, overrideEnvVar);
