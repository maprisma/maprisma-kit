/// Desktop palette, window corner rounding, dark-mode flag, and interface/monospace fonts.
///
/// Supports:
/// - **COSMIC** (`v2` and `v1` RON theme files + `CosmicTk` fonts)
/// - **Hyprland** (Maprisma Shell `$XDG_STATE_HOME/maprisma-shell/scheme.json`, `hyprctl` rounding, `gsettings` fonts)
/// - **KDE Plasma** (`$XDG_CONFIG_HOME/kdeglobals` colors & fonts, rounding 8)
/// - **Other desktops** (empty colors, `gsettings` fonts when available)
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../clock/clock.dart';
import '../files/paths.dart';
import '../files/private_files.dart' show readRegularBytes;
import '../process/bounded.dart';
import '../process/runner.dart';

/// Filesystem roots used by [desktopLook] and [readDesktopLook] (overridable in tests).
final class LookPaths {
  LookPaths({required this.config, this.root = '/', String? state, String? cosmicSystem, this.readFile})
    : state = state ?? p.join(p.dirname(config), '.local', 'state'),
      cosmicSystem = cosmicSystem ?? p.join(root, 'usr/share/cosmic');

  factory LookPaths.fromEnv([Map<String, String>? env]) =>
      LookPaths(config: xdgConfigHome(env), state: xdgStateHome(env));

  final String config;
  final String root;

  /// `$XDG_STATE_HOME` (Maprisma Shell writes its `scheme.json` here).
  final String state;

  /// COSMIC's system default directory (normally `/usr/share/cosmic`).
  final String cosmicSystem;

  /// Optional bounded file reader override (defaults to reading regular files from disk).
  final String? Function(String path, int maxBytes)? readFile;
}

/// Runs a desktop helper process (`hyprctl`, `gsettings`) and returns its stdout
/// when it exits 0 within [timeout], else `null`. New code passes a [ProcessRunner]
/// (`processRunner:`) instead.
typedef DesktopCommandRun = Future<String?> Function(List<String> args, Duration timeout);

/// Backwards-compatible typedef alias for [DesktopCommandRun].
typedef HyprctlRun = DesktopCommandRun;

/// Reads GTK's interface and monospace fonts via `gsettings`, cached for [every].
final class GtkFonts {
  GtkFonts({
    @Deprecated('Pass processRunner (a ProcessRunner) instead.') DesktopCommandRun? run,
    ProcessRunner? processRunner,
    Map<String, String>? environment,
    this.every = const Duration(seconds: 30),
    this.timeout = const Duration(seconds: 3),
    Clock? clock,
  }) : _run =
           run ??
           (processRunner == null
               ? _processRun(environment ?? Platform.environment, 'gsettings')
               : _runnerRun(processRunner, environment ?? Platform.environment, 'gsettings')),
       _clock = clock ?? systemClock;

  static final shared = GtkFonts();

  final DesktopCommandRun _run;
  final Clock _clock;
  final Duration every;
  final Duration timeout;
  DateTime? _asked;
  (String?, String?) _value = (null, null);
  Future<(String?, String?)>? _running;

  Future<(String?, String?)> read() {
    final running = _running;
    if (running != null) return running;
    final asked = _asked;
    if (asked != null && _clock().difference(asked).abs() < every) return Future.value(_value);
    _asked = _clock();
    return _running = () async {
      Future<String?> get(String key) async {
        try {
          final out = (await _run(['get', 'org.gnome.desktop.interface', key], timeout))?.trim() ?? '';
          return out.length > 2 && out.startsWith("'") && out.endsWith("'")
              ? pangoFamily(out.substring(1, out.length - 1))
              : null;
        } on Object {
          return null;
        }
      }

      try {
        return _value = (await get('font-name'), await get('monospace-font-name'));
      } finally {
        _running = null;
      }
    }();
  }
}

/// Reads Hyprland's window corner rounding (`hyprctl -j getoption decoration:rounding`), cached for [every].
final class HyprRounding {
  HyprRounding({
    @Deprecated('Pass processRunner (a ProcessRunner) instead.') DesktopCommandRun? run,
    ProcessRunner? processRunner,
    Map<String, String>? environment,
    this.every = const Duration(seconds: 30),
    this.timeout = const Duration(seconds: 2),
    Clock? clock,
  }) : _run =
           run ??
           (processRunner == null
               ? _processRun(environment ?? Platform.environment, 'hyprctl')
               : _runnerRun(processRunner, environment ?? Platform.environment, 'hyprctl')),
       _clock = clock ?? systemClock;

  static final shared = HyprRounding();

  final DesktopCommandRun _run;
  final Clock _clock;
  final Duration every;
  final Duration timeout;
  DateTime? _asked;
  int? _value;
  Future<int?>? _running;

  Future<int?> read() {
    final running = _running;
    if (running != null) return running;
    final asked = _asked;
    if (asked != null && _clock().difference(asked).abs() < every) return Future.value(_value);
    _asked = _clock();
    return _running = () async {
      try {
        final out = await _run(const ['-j', 'getoption', 'decoration:rounding'], timeout);
        final value = out == null ? null : parseHyprRounding(out);
        if (value != null) _value = value; // a failed ask keeps the last answer
        return _value;
      } on Object {
        return _value;
      } finally {
        _running = null;
      }
    }();
  }
}

final _pangoSizeRe = RegExp(r',?\s+\d+(\.\d+)?$');
final _firstNumberRe = RegExp(r'([0-9.]+)');
final _wordCharRe = RegExp(r'[\w]');
final _ronHexRe = RegExp(r'^"?#([0-9a-fA-F]{6})(?:[0-9a-fA-F]{2})?"?$');
final _ronRedRe = RegExp(r'red:\s*([0-9.eE+-]+)');
final _ronGreenRe = RegExp(r'green:\s*([0-9.eE+-]+)');
final _ronBlueRe = RegExp(r'blue:\s*([0-9.eE+-]+)');
final _hex6Re = RegExp(r'^[0-9a-fA-F]{6}$');

/// Strips the trailing size from a Pango font specification (`"Noto Sans  10"`, `"Hack, 10"`).
String pangoFamily(String font) => font.trim().replaceFirst(_pangoSizeRe, '').trim();

/// Parses `hyprctl -j getoption decoration:rounding` JSON into a 0–64 radius, or `null`.
int? parseHyprRounding(String text) {
  try {
    final data = jsonDecode(text);
    final v = data is Map ? data['int'] : null;
    return v is int ? v.clamp(0, 64) : null;
  } on FormatException {
    return null;
  }
}

/// An injected [ProcessRunner] is called directly with the bare program name (no disk scan of
/// `PATH`, so a fake runner works without any file); a missing program is its start error.
DesktopCommandRun _runnerRun(ProcessRunner runner, Map<String, String> environment, String program) =>
    (args, timeout) async {
      final out = await runner.run(
        [program, ...args],
        timeout: timeout,
        maxBytes: 64 * 1024,
        environment: environment,
        includeParentEnvironment: false,
      );
      return out.ok ? out.stdout : null;
    };

DesktopCommandRun _processRun(Map<String, String> environment, String program) => (args, timeout) async {
  String? exe;
  for (final dir in (environment['PATH'] ?? '').split(':')) {
    if (dir.isEmpty) continue;
    final candidate = p.join(dir, program);
    if (FileSystemEntity.typeSync(candidate) == FileSystemEntityType.file) {
      exe = candidate;
      break;
    }
  }
  if (exe == null) return null;
  return readBoundedText(
    [exe, ...args],
    maxBytes: 64 * 1024,
    timeout: timeout,
    environment: environment,
    includeParentEnvironment: false,
  );
};

/// Synchronously reads the desktop's palette, rounding, `is_dark`, and fonts.
///
/// Shape:
/// `{desktop, colors: {accent, background, foreground, muted, selection, red, yellow, orange, green}, rounding, is_dark, fonts: {ui, mono}}`
Map<String, dynamic> desktopLook({
  DesktopId? desktop,
  Map<String, String>? env,
  LookPaths? paths,
  int? hyprRounding,
  (String?, String?)? gtkFonts,
}) {
  final id = desktop ?? detectDesktop(env);
  final pth = paths ?? LookPaths.fromEnv(env);
  final cosmicDark = id == DesktopId.cosmic ? _cosmicDark(pth) : null;
  final kdeGlobals = id == DesktopId.kde ? (_readText(pth, p.join(pth.config, 'kdeglobals'), 1024 * 1024) ?? '') : null;
  final colors = switch (id) {
    DesktopId.cosmic => _cosmicColors(pth, dark: cosmicDark),
    DesktopId.kde => _kdeColorsFromText(kdeGlobals!),
    DesktopId.hyprland => _shellColors(pth),
    DesktopId.gnome || DesktopId.other => <String, String>{},
  };
  final bg = colors['background'];
  return {
    'desktop': id.name,
    'colors': colors,
    'rounding': switch (id) {
      DesktopId.cosmic => _cosmicRounding(pth, dark: cosmicDark),
      DesktopId.kde => 8,
      DesktopId.hyprland => hyprRounding?.clamp(0, 64),
      DesktopId.gnome || DesktopId.other => null,
    },
    'is_dark': bg == null ? null : _isDarkHex(bg),
    'fonts': _desktopFonts(id, pth, gtkFonts: gtkFonts, kdeGlobals: kdeGlobals),
  };
}

/// Asynchronously reads [desktopLook], additionally querying [hypr] on Hyprland
/// and [gtk] on Hyprland / generic desktops.
Future<Map<String, dynamic>> readDesktopLook({
  DesktopId? desktop,
  Map<String, String>? env,
  LookPaths? paths,
  HyprRounding? hypr,
  GtkFonts? gtk,
}) async {
  final id = desktop ?? detectDesktop(env);
  final rounding = id == DesktopId.hyprland ? await (hypr ?? HyprRounding.shared).read() : null;
  final fonts = id == DesktopId.hyprland || id == DesktopId.gnome || id == DesktopId.other
      ? await (gtk ?? GtkFonts.shared).read()
      : null;
  return desktopLook(desktop: id, env: env, paths: paths, hyprRounding: rounding, gtkFonts: fonts);
}

/// Synchronously reads `{ui, mono}` font families for [desktop] / [paths].
Map<String, String> desktopFonts({
  DesktopId? desktop,
  Map<String, String>? env,
  LookPaths? paths,
  (String?, String?)? gtkFonts,
}) {
  final id = desktop ?? detectDesktop(env);
  final pth = paths ?? LookPaths.fromEnv(env);
  return _desktopFonts(id, pth, gtkFonts: gtkFonts);
}

Map<String, String> _desktopFonts(
  DesktopId id,
  LookPaths pth, {
  (String?, String?)? gtkFonts,
  String? kdeGlobals,
}) {
  String? clean(String? v) {
    final t = v?.trim();
    return t == null || t.isEmpty || t.length > 100 ? null : t;
  }

  final (String? ui, String? mono) = switch (id) {
    DesktopId.cosmic => (
      _ronFamily(_cosmicConfig(pth, 'com.system76.CosmicTk', 'interface_font')),
      _ronFamily(_cosmicConfig(pth, 'com.system76.CosmicTk', 'monospace_font')),
    ),
    DesktopId.kde => () {
      final text = kdeGlobals ?? (_readText(pth, p.join(pth.config, 'kdeglobals'), 1024 * 1024) ?? '');
      return (
        kdeIniValue(text, 'General', 'font')?.split(',').first,
        kdeIniValue(text, 'General', 'fixed')?.split(',').first,
      );
    }(),
    _ => gtkFonts ?? (null, null),
  };
  return {'ui': ?clean(ui), 'mono': ?clean(mono)};
}

/// Asynchronously reads `{ui, mono}` font families, querying [gtk] when needed.
Future<Map<String, String>> readDesktopFonts({
  DesktopId? desktop,
  Map<String, String>? env,
  LookPaths? paths,
  GtkFonts? gtk,
}) async {
  final id = desktop ?? detectDesktop(env);
  final fonts = id == DesktopId.hyprland || id == DesktopId.gnome || id == DesktopId.other
      ? await (gtk ?? GtkFonts.shared).read()
      : null;
  return desktopFonts(desktop: id, env: env, paths: paths, gtkFonts: fonts);
}

String? _ronFamily(String? text) {
  final v = text == null ? null : ronField(text, 'family');
  return v?.replaceAll('"', '');
}

const _lightDefaults = {
  'background': '#fafafb',
  'foreground': '#323233',
  'muted': '#77767b',
  'selection': '#dedddf',
  'red': '#e01b24',
  'yellow': '#c88800',
  'orange': '#e66100',
  'green': '#26a269',
};

const _darkDefaults = {
  'background': '#222226',
  'foreground': '#ffffff',
  'muted': '#9a9996',
  'selection': '#3a3a3e',
  'red': '#ff7b63',
  'yellow': '#f8e45c',
  'orange': '#ffa348',
  'green': '#8ff0a4',
};

bool _isDarkHex(String hex) {
  final v = int.parse(hex.substring(1), radix: 16);
  final r = (v >> 16) & 255;
  final g = (v >> 8) & 255;
  final b = v & 255;
  return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255 < 0.5;
}

String? _readBounded(String path, int maxBytes) {
  if (Platform.isLinux) {
    // checked and read on one descriptor (O_NONBLOCK: a FIFO never blocks, no size race)
    final bytes = readRegularBytes(path, maxBytes: maxBytes, follow: true);
    return bytes == null ? null : utf8.decode(bytes, allowMalformed: true);
  }
  try {
    final f = File(path);
    if (FileSystemEntity.typeSync(path) != FileSystemEntityType.file || f.lengthSync() > maxBytes) return null;
    return utf8.decode(f.readAsBytesSync(), allowMalformed: true);
  } on FileSystemException {
    return null;
  }
}

String? _readText(LookPaths paths, String path, int maxBytes) =>
    (paths.readFile ?? _readBounded)(path, maxBytes);

// --- COSMIC ----------------------------------------------------------------

String? _cosmicConfig(LookPaths paths, String component, String key) {
  for (final base in [p.join(paths.config, 'cosmic'), paths.cosmicSystem]) {
    for (final version in const ['v2', 'v1']) {
      final text = _readText(paths, p.join(base, component, version, key), 256 * 1024);
      if (text != null) return text;
    }
  }
  return null;
}

bool _cosmicDark(LookPaths paths) =>
    (_cosmicConfig(paths, 'com.system76.CosmicTheme.Mode', 'is_dark') ?? 'true').trim() != 'false';

Map<String, String> _cosmicColors(LookPaths paths, {bool? dark}) {
  final isDark = dark ?? _cosmicDark(paths);
  final theme = isDark ? 'com.system76.CosmicTheme.Dark' : 'com.system76.CosmicTheme.Light';
  String? container(String key, String field) {
    final text = _cosmicConfig(paths, theme, key);
    return text == null ? null : ronColor(ronField(text, field));
  }

  final accentText = _cosmicConfig(paths, theme, 'accent');
  final accent = accentText == null ? null : (ronColor(ronField(accentText, 'base')) ?? ronColor(accentText));
  final bgText = _cosmicConfig(paths, theme, 'background');
  final background = bgText == null ? null : ronColor(ronField(bgText, 'base'));
  final foreground = bgText == null ? null : ronColor(ronField(bgText, 'on'));
  return {
    ...(isDark ? _darkDefaults : _lightDefaults),
    'accent': accent ?? '#63d0df',
    'background': ?background,
    'foreground': ?foreground,
    'green': ?container('success', 'base'),
    'yellow': ?container('warning', 'base'),
    'red': ?container('destructive', 'base'),
  };
}

int _cosmicRounding(LookPaths paths, {bool? dark}) {
  final isDark = dark ?? _cosmicDark(paths);
  final theme = isDark ? 'com.system76.CosmicTheme.Dark' : 'com.system76.CosmicTheme.Light';
  final radii = _cosmicConfig(paths, theme, 'corner_radii');
  final small = radii == null ? null : ronField(radii, 'radius_s');
  final first = small == null ? null : _firstNumberRe.firstMatch(small)?[1];
  final v = first == null ? null : double.tryParse(first);
  return v == null || !v.isFinite ? 8 : v.clamp(0, 64).round();
}

/// Extracts the value after `key:` at the first nesting level of a RON struct, or `null`.
String? ronField(String text, String key) {
  var depth = 0;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (c == '(' || c == '[') {
      depth++;
    } else if (c == ')' || c == ']') {
      depth--;
    } else if (depth == 1 && text.startsWith(key, i) && (i == 0 || !_wordCharRe.hasMatch(text[i - 1]))) {
      var j = i + key.length;
      while (j < text.length && text[j] == ' ') {
        j++;
      }
      if (j >= text.length || text[j] != ':') continue;
      j++;
      final start = j;
      var d = 0;
      for (; j < text.length; j++) {
        final cj = text[j];
        if (cj == '(' || cj == '[') d++;
        if (cj == ')' || cj == ']') {
          if (d == 0) break;
          d--;
        }
        if (cj == ',' && d == 0) break;
      }
      return text.substring(start, j).trim();
    }
  }
  return null;
}

/// Parses a RON color `(red: 0.1, green: ..., blue: ...)` (v1) or `"#RRGGBBAA"` (v2) as `#rrggbb`.
String? ronColor(String? value) {
  if (value == null) return null;
  final hexString = _ronHexRe.firstMatch(value.trim());
  if (hexString != null) return '#${hexString[1]!.toLowerCase()}';
  int? part(RegExp re) {
    final m = re.firstMatch(value);
    final v = m == null ? null : double.tryParse(m[1]!);
    return v == null ? null : (v.clamp(0, 1) * 255).round();
  }

  final r = part(_ronRedRe), g = part(_ronGreenRe), b = part(_ronBlueRe);
  if (r == null || g == null || b == null) return null;
  String hex(int v) => v.toRadixString(16).padLeft(2, '0');
  return '#${hex(r)}${hex(g)}${hex(b)}';
}

// --- Hyprland (Maprisma Shell) ---------------------------------------------

Map<String, String> _shellColors(LookPaths paths) {
  final text = _readText(paths, p.join(paths.state, 'maprisma-shell', 'scheme.json'), 256 * 1024);
  if (text == null) return {};
  Object? data;
  try {
    data = jsonDecode(text);
  } on FormatException {
    return {};
  }
  final colours = data is Map ? data['colours'] : null;
  if (colours is! Map) return {};
  String? c(String key) {
    final v = colours[key];
    return v is String && _hex6Re.hasMatch(v) ? '#${v.toLowerCase()}' : null;
  }

  final out = {
    'accent': c('primary'),
    'background': c('surface') ?? c('background'),
    'foreground': c('onSurface'),
    'muted': c('outline'),
    'selection': c('surfaceContainerHighest'),
    'red': c('error') ?? c('red'),
    'yellow': c('yellow'),
    'orange': c('peach'),
    'green': c('green'),
  };
  return {
    for (final e in out.entries)
      if (e.value != null) e.key: e.value!,
  };
}

// --- KDE Plasma ------------------------------------------------------------

/// Reads a `key=value` entry under `[group]` in a KDE INI file (such as `kdeglobals` or `kwinrc`).
String? kdeIniValue(String text, String group, String key) {
  String? current, found;
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.startsWith('[') && line.endsWith(']')) {
      current = line.substring(1, line.length - 1);
    } else if (current == group) {
      final eq = line.indexOf('=');
      if (eq > 0 && line.substring(0, eq).trim() == key) found = line.substring(eq + 1).trim();
    }
  }
  return found;
}

/// Parses a KDE `R,G,B` or `R,G,B,A` color string as `#rrggbb`.
String? kdeColor(String? value) {
  if (value == null) return null;
  final parts = value.split(',').map((v) => int.tryParse(v.trim())).toList();
  if ((parts.length != 3 && parts.length != 4) || parts.any((v) => v == null || v < 0 || v > 255)) return null;
  String hex(int v) => v.toRadixString(16).padLeft(2, '0');
  return '#${hex(parts[0]!)}${hex(parts[1]!)}${hex(parts[2]!)}';
}

Map<String, String> _kdeColorsFromText(String text) {
  String? c(String group, String key) => kdeColor(kdeIniValue(text, group, key));
  final bg = c('Colors:Window', 'BackgroundNormal');
  return {
    ...(bg == null || _isDarkHex(bg) ? _darkDefaults : _lightDefaults),
    'accent':
        c('General', 'AccentColor') ??
        c('Colors:View', 'DecorationFocus') ??
        c('Colors:Selection', 'BackgroundNormal') ??
        '#3daee9',
    'background': ?bg,
    'foreground': ?c('Colors:Window', 'ForegroundNormal'),
    'selection': ?c('Colors:Selection', 'BackgroundNormal'),
    'muted': ?c('Colors:Window', 'ForegroundInactive'),
    'red': ?c('Colors:View', 'ForegroundNegative'),
    'yellow': ?c('Colors:View', 'ForegroundNeutral'),
    'green': ?c('Colors:View', 'ForegroundPositive'),
  };
}
