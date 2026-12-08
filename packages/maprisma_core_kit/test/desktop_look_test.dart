import 'dart:io';

import 'package:maprisma_core_kit/desktop.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('COSMIC theme', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('kit-look-'));
    tearDown(() => home.deleteSync(recursive: true));

    LookPaths paths() => LookPaths(
      config: p.join(home.path, '.config'),
      state: p.join(home.path, '.local', 'state'),
      cosmicSystem: p.join(home.path, 'system'),
    );

    void write(String rel, String text) => File(p.join(home.path, rel))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);

    const dark = '.config/cosmic/com.system76.CosmicTheme.Dark';
    const radii = '(\n    radius_0: (0.0, 0.0, 0.0, 0.0),\n    radius_s: (14.0, 14.0, 14.0, 14.0),\n)';

    test('v2 user theme wins over empty v1 and system defaults', () {
      write('system/com.system76.CosmicTheme.Dark/v1/accent', '(base: (red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0))');
      Directory(p.join(home.path, '$dark/v1')).createSync(recursive: true);
      write('$dark/v2/accent', '(base: (red: 0.302, green: 0.839, blue: 0.784, alpha: 1.0))');
      write(
        '$dark/v2/background',
        '(base: (red: 0.102, green: 0.133, blue: 0.204, alpha: 1.0), on: (red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))',
      );
      write('$dark/v2/corner_radii', radii);
      write('.config/cosmic/com.system76.CosmicTheme.Mode/v1/is_dark', 'true');

      final look = desktopLook(desktop: DesktopId.cosmic, paths: paths());
      expect(look['desktop'], 'cosmic');
      expect((look['colors'] as Map)['accent'], '#4dd6c8');
      expect((look['colors'] as Map)['background'], '#1a2234');
      expect(look['rounding'], 14);
      expect(look['is_dark'], isTrue);
    });

    test('COSMIC 1.0 v2 hex strings and v1 fallback', () {
      write('$dark/v2/accent', '(\n    base: "#4DD6C8FF",\n)');
      write('$dark/v2/background', '(\n    base: "#1A2234FF",\n    on: "#CDD6EEFF",\n)');
      write('$dark/v2/success', '(\n    base: "#5EDB8CFF",\n)');
      write('.config/cosmic/com.system76.CosmicTheme.Mode/v1/is_dark', 'true');

      final colors = desktopLook(desktop: DesktopId.cosmic, paths: paths())['colors'] as Map;
      expect(colors['accent'], '#4dd6c8');
      expect(colors['background'], '#1a2234');
      expect(colors['foreground'], '#cdd6ee');
      expect(colors['green'], '#5edb8c');
      expect(ronColor('"#4DD6C880"'), '#4dd6c8');
      expect(ronColor('"#4DD6"'), isNull);
    });

    test('desktopLook reads each COSMIC config file at most once per call', () {
      write('.config/cosmic/com.system76.CosmicTheme.Mode/v2/is_dark', 'true');
      // Raw v1-style accent (no `base:` wrapper) exercises the fallback path without re-reading.
      write('$dark/v2/accent', '(red: 0.302, green: 0.839, blue: 0.784, alpha: 1.0)');
      write(
        '$dark/v2/background',
        '(my_base: "#000000FF", base: "#1A2234FF", on: "#CDD6EEFF")',
      );
      write('$dark/v2/corner_radii', radii);
      write('.config/cosmic/com.system76.CosmicTk/v2/interface_font', '(family: "Inter")');
      write('.config/cosmic/com.system76.CosmicTk/v2/monospace_font', '(family: "JetBrains Mono")');

      final reads = <String, int>{};
      final trackedPaths = LookPaths(
        config: p.join(home.path, '.config'),
        state: p.join(home.path, '.local', 'state'),
        cosmicSystem: p.join(home.path, 'system'),
        readFile: (path, maxBytes) {
          reads[path] = (reads[path] ?? 0) + 1;
          final f = File(path);
          return f.existsSync() ? f.readAsStringSync() : null;
        },
      );

      final look = desktopLook(desktop: DesktopId.cosmic, paths: trackedPaths);
      final colors = look['colors'] as Map;
      expect(colors['accent'], '#4dd6c8');
      expect(colors['background'], '#1a2234');
      expect(colors['foreground'], '#cdd6ee');
      expect(look['rounding'], 14);
      expect(look['fonts'], {'ui': 'Inter', 'mono': 'JetBrains Mono'});

      for (final entry in reads.entries) {
        expect(entry.value, 1, reason: 'COSMIC file read more than once: ${entry.key}');
      }
    });
  });

  group('Hyprland & KDE', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('kit-hypr-kde-'));
    tearDown(() => home.deleteSync(recursive: true));

    void write(String rel, String text) => File(p.join(home.path, rel))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);

    test('Hyprland reads Maprisma Shell scheme.json and caches HyprRounding & GtkFonts', () async {
      write('.local/state/maprisma-shell/scheme.json', '''{
        "colours": {
          "primary": "89b4fa",
          "surface": "1e1e2e",
          "onSurface": "cdd6f4",
          "outline": "6c7086",
          "error": "f38ba8",
          "green": "a6e3a1"
        }
      }''');

      var now = DateTime(2026, 1, 1);
      var hyprCalls = 0;
      var gtkCalls = 0;
      final hypr = HyprRounding(
        clock: () => now,
        run: (args, _) async {
          hyprCalls++;
          return '{"int": 10}';
        },
      );
      final gtk = GtkFonts(
        clock: () => now,
        run: (args, _) async {
          gtkCalls++;
          return switch (args.last) {
            'font-name' => "'Noto Sans  10'\n",
            'monospace-font-name' => "'Hack, 10.5'\n",
            _ => null,
          };
        },
      );

      final env = {'HOME': home.path, 'XDG_CURRENT_DESKTOP': 'Hyprland'};
      final look = await readDesktopLook(env: env, hypr: hypr, gtk: gtk);
      expect(look['desktop'], 'hyprland');
      expect((look['colors'] as Map)['accent'], '#89b4fa');
      expect(look['rounding'], 10);
      expect(look['is_dark'], isTrue);
      expect(look['fonts'], {'ui': 'Noto Sans', 'mono': 'Hack'});

      // Cached within 30s window.
      now = now.add(const Duration(seconds: 10));
      await readDesktopLook(env: env, hypr: hypr, gtk: gtk);
      expect(hyprCalls, 1);
      expect(gtkCalls, 2);
      expect(parseHyprRounding('{"int": 99}'), 64);
      expect(pangoFamily('JetBrains Mono Nerd Font 12'), 'JetBrains Mono Nerd Font');
    });

    test('KDE reads kdeglobals colors and fonts', () {
      write(
        '.config/kdeglobals',
        '[General]\nAccentColor=61,174,233\nfont=Noto Sans,10,-1,5\nfixed=Hack,10,-1,5\n'
            '[Colors:Window]\nBackgroundNormal=250,250,251\nForegroundNormal=35,38,41\n',
      );
      final env = {'HOME': home.path, 'XDG_CURRENT_DESKTOP': 'KDE'};
      final look = desktopLook(env: env);
      expect(look['desktop'], 'kde');
      expect((look['colors'] as Map)['accent'], '#3daee9');
      expect(look['is_dark'], isFalse);
      expect(look['rounding'], 8);
      expect(look['fonts'], {'ui': 'Noto Sans', 'mono': 'Hack'});

      var kdeReads = 0;
      final tracked = LookPaths(
        config: p.join(home.path, '.config'),
        state: p.join(home.path, '.local', 'state'),
        readFile: (path, _) {
          kdeReads++;
          final f = File(path);
          return f.existsSync() ? f.readAsStringSync() : null;
        },
      );
      desktopLook(desktop: DesktopId.kde, paths: tracked);
      expect(kdeReads, 1);
    });
  });
}
