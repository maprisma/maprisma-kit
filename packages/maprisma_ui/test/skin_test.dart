// The kit's applySkin with each app's tweaks against that app's own skin.dart
// (verbatim copies in skin_fixtures/): every skin, several base themes and
// radii, ThemeData compared field by field.
// ignore_for_file: deprecated_member_use_from_same_package

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/desktop.dart' show readWindowsFile, writeWindowsSetting;
import 'package:maprisma_core_kit/files.dart' show fileStatStamp;
import 'package:maprisma_ui/settings.dart' show MaprismaStyleExtension;
import 'package:maprisma_ui/skin.dart';

import 'skin_fixtures/chords/skin.dart' as chords;
import 'skin_fixtures/fixture_app_classes.dart';
import 'skin_fixtures/launcher/skin.dart' as launcher;
import 'skin_fixtures/mail/skin.dart' as mail;
import 'skin_fixtures/maprisma/skin.dart' as maprisma;
import 'skin_fixtures/my_apps/skin.dart' as my_apps;
import 'skin_fixtures/narrator/skin.dart' as narrator;
import 'skin_fixtures/playground/skin.dart' as playground;
import 'skin_fixtures/settings/skin.dart' as settings;
import 'skin_fixtures/theme/skin.dart' as theme;
import 'skin_fixtures/video_translator/skin.dart' as video_translator;

typedef SkinFn = ThemeData Function(ThemeData base, String? skin, {double? radius});

// ---------------------------------------------------------------------------
// The wrappers each app writes in place of its skin.dart (README "App Skins").
// ---------------------------------------------------------------------------

double _radius(ThemeData base, double? radius) => radius ?? base.extension<Corners>()?.radius ?? 12.0;

ThemeData mailSkin(ThemeData base, String? skin, {double? radius}) =>
    applySkin(base, skin, radius: _radius(base, radius));

ThemeData chordsSkin(ThemeData base, String? skin, {double? radius}) =>
    applySkin(base, skin, radius: _radius(base, radius), tweaks: const SkinTweaks(readableAccent: true));

ThemeData myAppsSkin(ThemeData base, String? skin, {double? radius}) {
  final prev = base.extension<LookWithMarks>();
  return applySkin(
    base,
    skin,
    radius: _radius(base, radius),
    tweaks: SkinTweaks(
      inputs: SkinInputs.focusOnly,
      snackBarFontSize: 14,
      tooltipWait: const Duration(milliseconds: 500),
      onLook: (c) => LookWithMarks(
        bg: c.background,
        fg: c.foreground,
        accent: c.accent,
        muted: c.muted,
        dim: c.dim,
        selection: c.selection,
        selectionFg: c.selectionForeground,
        red: prev?.red ?? c.error,
        green: prev?.green ?? const Color(0xff3a944a),
        yellow: prev?.yellow ?? const Color(0xffc88800),
      ),
    ),
  );
}

ThemeData settingsSkin(ThemeData base, String? skin, {double? radius}) => applySkin(
  base,
  skin,
  radius: _radius(base, radius),
  controlRadius: base.extension<Corners>()?.control,
  tweaks: const SkinTweaks(recipe: SkinRecipe.panel, errorContrast: true, styleBorder: true),
);

ThemeData themeSkin(ThemeData base, String? skin, {double? radius}) {
  final prev = base.extension<ThemeLook>();
  return applySkin(
    base,
    skin,
    radius: _radius(base, radius),
    controlRadius: base.extension<Corners>()?.control,
    tweaks: SkinTweaks(
      recipe: SkinRecipe.panel,
      inputs: SkinInputs.untouched,
      hoverFocus: true,
      snackBarOnSelection: true,
      onLook: (c) => ThemeLook(
        bg: c.background,
        fg: c.foreground,
        accent: c.accent,
        muted: c.muted,
        dim: c.dim,
        selection: c.selection,
        selectionFg: c.selectionForeground,
        red: prev?.red ?? c.error,
      ),
    ),
  );
}

ThemeData playgroundSkin(ThemeData base, String? skin, {double? radius}) =>
    applySkin(base, skin, radius: _radius(base, radius), tweaks: const SkinTweaks(recipe: SkinRecipe.compact));

ThemeData launcherSkin(ThemeData base, String? skin, {double? radius}) => applySkin(
  base,
  skin,
  radius: _radius(base, radius),
  tweaks: const SkinTweaks(recipe: SkinRecipe.compact, inputs: SkinInputs.fillAndFocus),
);

ThemeData narratorSkin(ThemeData base, String? skin, {double? radius}) =>
    applySkin(base, skin, radius: _radius(base, radius), tweaks: const SkinTweaks(recipe: SkinRecipe.narrator));

ThemeData videoTranslatorSkin(ThemeData base, String? skin, {double? radius}) => applySkin(
  base,
  skin,
  radius: _radius(base, radius),
  tweaks: const SkinTweaks(recipe: SkinRecipe.videoTranslator),
);

ThemeData maprismaSkin(ThemeData base, String? skin, {double? radius}) {
  final r = _radius(base, radius);
  return applySkin(
    base,
    skin,
    radius: r,
    tweaks: SkinTweaks(
      recipe: SkinRecipe.rebuild,
      extraExtensions: [Corners(r), base.extension<AppFonts>() ?? const AppFonts()],
      sliderThumbShape: KnobShape(square: r <= 0),
    ),
  );
}

class AppCase {
  const AppCase(this.name, this.kit, this.copy, this.copyStyle, this.copyColors, this.colors, this.copyLabel);
  final String name;
  final SkinFn kit;
  final SkinFn copy;
  final Object? Function(String?) copyStyle;
  final Map<String, String> Function(Object style) copyColors;
  final Map<String, String> Function(AppSkinStyle style) colors;
  final String Function(String skin, String Function(String) tr) copyLabel;
}

Map<String, String> _extended(AppSkinStyle s) => s.desktopColors();
Map<String, String> _panel(AppSkinStyle s) => s.desktopColors(selectionMix: 0.28);
Map<String, String> _short(AppSkinStyle s) => s.desktopColors(extended: false);

final apps = <AppCase>[
  AppCase('mail', mailSkin, mail.applySkinToTheme, mail.skinStyle,
      (s) => (s as mail.AppSkinStyle).toDesktopColors(), _extended, mail.skinLabel),
  AppCase('chords', chordsSkin, chords.applySkinToTheme, chords.skinStyle,
      (s) => (s as chords.AppSkinStyle).toDesktopColors(), _extended, chords.skinLabel),
  AppCase('my_apps', myAppsSkin, my_apps.applySkinToTheme, my_apps.skinStyle,
      (s) => (s as my_apps.AppSkinStyle).toDesktopColors(), _extended, my_apps.skinLabel),
  AppCase('settings', settingsSkin, settings.applySkinToTheme, settings.skinStyle,
      (s) => (s as settings.AppSkinStyle).toDesktopColors(), _panel, settings.skinLabel),
  AppCase('theme', themeSkin, theme.applySkinToTheme, theme.skinStyle,
      (s) => (s as theme.AppSkinStyle).toDesktopColors(), _panel, theme.skinLabel),
  AppCase('playground', playgroundSkin, playground.applySkinToTheme, playground.skinStyle,
      (s) => (s as playground.AppSkinStyle).toDesktopColors(), _short, playground.skinLabel),
  AppCase('launcher', launcherSkin, launcher.applySkinToTheme, launcher.skinStyle,
      (s) => (s as launcher.AppSkinStyle).toDesktopColors(), _short, launcher.skinLabel),
  AppCase('narrator', narratorSkin, narrator.applySkinToTheme, narrator.skinStyle,
      (s) => (s as narrator.AppSkinStyle).toDesktopColors(), _short, narrator.skinLabel),
  AppCase('video_translator', videoTranslatorSkin, video_translator.applySkinToTheme, video_translator.skinStyle,
      (s) => (s as video_translator.AppSkinStyle).toDesktopColors(), _short, video_translator.skinLabel),
  AppCase('maprisma', maprismaSkin, maprisma.applySkinToTheme, maprisma.skinStyle,
      (s) => (s as maprisma.AppSkinStyle).toDesktopColors(), _short,
      // Untranslated labels: Maprisma will call skinLabel(skin, (s) => s).
      (skin, tr) => tr(maprisma.skinLabel(skin))),
];

// ---------------------------------------------------------------------------
// Base themes: a dark one with every sub-theme the copies read from the base,
// a plain light one, and a square dark one.
// ---------------------------------------------------------------------------

List<ThemeExtension<dynamic>> _appExtensions(double radius) => [
  Corners(radius),
  const AppFonts(mono: 'Fira Mono'),
  const MaprismaStyleExtension(radius: 9, monoFontFamily: 'Fira Mono'),
  const LookWithMarks(
    bg: Color(0xff101010),
    fg: Color(0xffeeeeee),
    accent: Color(0xff3366ff),
    muted: Color(0xff888888),
    dim: Color(0xff777777),
    selection: Color(0xff223344),
    selectionFg: Color(0xffffffff),
    red: Color(0xffdd2222),
    green: Color(0xff22dd22),
    yellow: Color(0xffdddd22),
  ),
  const ThemeLook(
    bg: Color(0xff101010),
    fg: Color(0xffeeeeee),
    accent: Color(0xff3366ff),
    muted: Color(0xff888888),
    dim: Color(0xff777777),
    selection: Color(0xff223344),
    selectionFg: Color(0xffffffff),
    red: Color(0xffcc3333),
  ),
];

ThemeData _richBase(Brightness brightness, double cornerRadius) => ThemeData(
  useMaterial3: true,
  brightness: brightness,
  fontFamily: 'Inter',
  colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff3366ff), brightness: brightness, error: const Color(0xffff5555)),
  inputDecorationTheme: const InputDecorationTheme(filled: true, border: OutlineInputBorder(), isDense: true),
  dropdownMenuTheme: const DropdownMenuThemeData(
    inputDecorationTheme: InputDecorationTheme(filled: true, isDense: true),
    menuStyle: MenuStyle(elevation: WidgetStatePropertyAll(3)),
  ),
  menuTheme: const MenuThemeData(style: MenuStyle(padding: WidgetStatePropertyAll(EdgeInsets.all(4)))),
  tooltipTheme: const TooltipThemeData(textStyle: TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
  snackBarTheme: const SnackBarThemeData(contentTextStyle: TextStyle(fontSize: 15), behavior: SnackBarBehavior.floating),
  cardTheme: const CardThemeData(margin: EdgeInsets.all(2)),
  chipTheme: const ChipThemeData(padding: EdgeInsets.all(3)),
  dividerTheme: const DividerThemeData(space: 5),
  sliderTheme: const SliderThemeData(trackHeight: 3),
  extensions: _appExtensions(cornerRadius),
);

final bases = <String, ThemeData>{
  'dark rich': _richBase(Brightness.dark, 10),
  'light rich': _richBase(Brightness.light, 14),
  'dark square': _richBase(Brightness.dark, 0),
  'light plain': ThemeData(useMaterial3: true, brightness: Brightness.light),
  'dark plain': ThemeData(useMaterial3: true, brightness: Brightness.dark),
};

const radii = <double?>[null, 0, 6, 20];

// ---------------------------------------------------------------------------
// Comparison
// ---------------------------------------------------------------------------

const _copySkinTypes = {'AppSkinData', 'AppSkinExtension', 'AppSkinTheme'};

bool _isCopySkin(Object ext) => _copySkinTypes.contains(ext.runtimeType.toString());

Map<String, Object?> _skinFields(Object ext) {
  final dynamic e = ext;
  final dynamic s = e.style;
  return {
    'skin': e.skin,
    if (s != null) ...{
      'accent': s.accent,
      'borderTint': s.borderTint,
      'bgTint': s.bgTint,
      'windowBg': s.windowBg,
      'foreground': s.foreground,
      'borderWidth': s.borderWidth,
    },
  };
}

Object _extKey(Object ext) => ext is MaprismaStyleExtension
    ? 'MaprismaStyleExtension(${ext.radius}, ${ext.borderColor}, ${ext.borderWidth}, ${ext.monoFontFamily})'
    : ext;

bool _same(Object? a, Object? b) {
  if (a is Iterable && b is Iterable) return listEquals(a.toList(), b.toList());
  if (a is Map && b is Map) return mapEquals(a, b);
  return a == b;
}

/// Every ThemeData property that differs, by name (from its diagnostics).
List<String> themeFieldDiffs(ThemeData a, ThemeData b) {
  final pa = {for (final p in a.toDiagnosticsNode().getProperties()) p.name: p.value};
  final pb = {for (final p in b.toDiagnosticsNode().getProperties()) p.name: p.value};
  return [
    for (final name in {...pa.keys, ...pb.keys})
      if (!_same(pa[name], pb[name])) '$name:\n  kit:  ${pa[name]}\n  copy: ${pb[name]}',
  ];
}

void expectSameTheme(ThemeData kit, ThemeData copy, String reason) {
  // Skin extension: the kit's AppSkin against the copy's own class (none in
  // Narrator, Video Translator and Maprisma: there the kit's is an addition).
  final kitSkin = kit.extensions.values.whereType<AppSkin>().toList();
  final copySkin = copy.extensions.values.where(_isCopySkin).toList();
  if (copySkin.isNotEmpty) {
    expect(kitSkin, hasLength(1), reason: '$reason: AppSkin');
    expect(_skinFields(kitSkin.single), _skinFields(copySkin.single), reason: '$reason: AppSkin fields');
  }
  final kitRest = kit.extensions.values.where((e) => e is! AppSkin).map(_extKey).toSet();
  final copyRest = copy.extensions.values.where((e) => !_isCopySkin(e)).map(_extKey).toSet();
  expect(kitRest, copyRest, reason: '$reason: other extensions');

  final a = kit.copyWith(extensions: const []);
  final b = copy.copyWith(extensions: const []);
  final diffs = themeFieldDiffs(a, b);
  expect(diffs, isEmpty, reason: '$reason: ThemeData fields differ');
  expect(a == b, isTrue, reason: '$reason: ThemeData == (a field without diagnostics differs)');
}

void main() {
  test('comparison is meaningful: a copy equals itself built twice, differs for another skin', () {
    final base = bases['dark rich']!;
    for (final app in apps) {
      final one = app.copy(base, 'zen').copyWith(extensions: const []);
      final two = app.copy(base, 'zen').copyWith(extensions: const []);
      expect(one == two, isTrue, reason: '${app.name}: copy not deterministic under ==');
      expect(themeFieldDiffs(one, app.copy(base, 'cozy').copyWith(extensions: const [])), isNotEmpty);
    }
  });

  for (final app in apps) {
    group(app.name, () {
      test('palette, desktop colours and labels match the copy', () {
        for (final id in appSkins) {
          final style = skinStyle(id);
          final copyStyle = app.copyStyle(id);
          if (id == 'native') {
            expect(style, isNull);
            expect(copyStyle, isNull);
          } else {
            final dynamic c = copyStyle;
            expect(
              [style!.accent, style.borderTint, style.bgTint, style.windowBg, style.foreground, style.borderWidth],
              [c.accent, c.borderTint, c.bgTint, c.windowBg, c.foreground, c.borderWidth],
              reason: '${app.name} $id palette',
            );
            expect(app.colors(style), app.copyColors(copyStyle!), reason: '${app.name} $id desktop colours');
          }
          String tr(String s) => '«$s»';
          expect(skinLabel(id, tr), app.copyLabel(id, tr), reason: '${app.name} $id label');
        }
      });

      test('native and unknown skins return the base unchanged', () {
        for (final base in bases.values) {
          expect(identical(app.kit(base, 'native'), base), isTrue);
          expect(identical(app.kit(base, null), base), isTrue);
          expect(identical(app.kit(base, 'neon'), base), isTrue);
          expect(identical(app.copy(base, 'native'), base), isTrue);
        }
      });

      for (final entry in bases.entries) {
        for (final radius in radii) {
          test('every skin on ${entry.key}, radius $radius', () {
            for (final id in appSkins.skip(1)) {
              expectSameTheme(
                app.kit(entry.value, id, radius: radius),
                app.copy(entry.value, id, radius: radius),
                '${app.name} $id ${entry.key} r=$radius',
              );
            }
          });
        }
      }
    });
  }

  test('desktop colours: mail selection (lerp 0.24) and settings (alphaBlend 0.28)', () {
    final zen = skinStyle('zen')!;
    expect(zen.desktopColors().keys, ['accent', 'background', 'foreground', 'muted', 'selection']);
    expect(zen.desktopColors(extended: false).keys, ['accent', 'background', 'foreground']);
    expect(zen.desktopColors(selectionMix: 0.28)['selection'], isNot(zen.desktopColors()['selection']));
  });

  test('a skin applied twice keeps one AppSkin and the latest id', () {
    final once = applySkin(bases['dark rich']!, 'zen');
    final twice = applySkin(once, 'disco');
    expect(twice.extensions.values.whereType<AppSkin>().single.skin, 'disco');
  });

  test('radius defaults to the base MaprismaStyleExtension, else 12', () {
    final withStyle = ThemeData(extensions: const [MaprismaStyleExtension(radius: 5)]);
    expect((applySkin(withStyle, 'zen').cardTheme.shape! as RoundedRectangleBorder).borderRadius, BorderRadius.circular(5));
    expect((applySkin(ThemeData(), 'zen').cardTheme.shape! as RoundedRectangleBorder).borderRadius, BorderRadius.circular(12));
  });

  test('styleBorder works in every recipe and keeps the mono font', () {
    for (final recipe in SkinRecipe.values) {
      final t = applySkin(bases['dark rich']!, 'synthwave', radius: 7, tweaks: SkinTweaks(recipe: recipe, styleBorder: true));
      final style = t.extension<MaprismaStyleExtension>()!;
      expect(style.radius, 7, reason: '$recipe');
      expect(style.borderColor, skinStyle('synthwave')!.borderTint.withValues(alpha: 0.48));
      expect(style.borderWidth, 1.5);
      expect(style.monoFontFamily, 'Fira Mono');
    }
  });

  test('onLook gets the recipe colours in every recipe', () {
    for (final recipe in SkinRecipe.values) {
      LookColors? seen;
      final t = applySkin(
        ThemeData(),
        'terminal',
        tweaks: SkinTweaks(recipe: recipe, onLook: (c) => AppFonts(mono: '${(seen = c).accent}')),
      );
      expect(seen!.accent, skinStyle('terminal')!.accent);
      expect(seen!.background, skinStyle('terminal')!.windowBg);
      expect(t.extension<AppFonts>()!.mono, '${skinStyle('terminal')!.accent}');
    }
  });

  testWidgets('AppSkin.of, activeSkinStyle and the old names', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        theme: applySkin(ThemeData(), ' Disco '),
        home: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox();
          },
        ),
      ),
    );
    expect(AppSkin.of(ctx)!.skin, 'disco');
    expect(activeSkinStyle(ctx), skinStyle('disco'));
    expect(Theme.of(ctx).extension<AppSkinData>()!.style, skinStyle('disco'));
    expect(Theme.of(ctx).extension<AppSkinTheme>()!.skin, 'disco');
    expect(Theme.of(ctx).extension<AppSkinExtension>()!.skin, 'disco');
  });

  test('skinSwatchDot matches the copies', () {
    expect(skinSwatchDot('native'), isNull);
    for (final id in appSkins.skip(1)) {
      final kit = skinSwatchDot(id)! as Container;
      final copy = mail.skinSwatchDot(id)! as Container;
      expect(kit.decoration, copy.decoration);
      expect(kit.constraints, copy.constraints);
    }
  });

  test('AppSkin lerp and copyWith', () {
    const a = AppSkin(skin: 'zen');
    final b = AppSkin(skin: 'cozy', style: skinStyle('cozy'));
    expect(a.lerp(b, 0.3), b);
    expect(a.lerp(null, 0.3), a);
    expect(a.copyWith(style: skinStyle('zen')).style, skinStyle('zen'));
    expect(b.copyWith(skin: 'x').style, skinStyle('cozy'));
  });

  test('skinStyle returns null for follow', () {
    expect(skinStyle(followSkin), isNull);
    expect(skinStyle(' FOLLOW '), isNull);
  });

  group('GlobalSkinWatcher', () {
    late Directory tmp;
    late Map<String, String> env;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('ui-global-skin-');
      env = {'HOME': tmp.path, 'XDG_CONFIG_HOME': '${tmp.path}/config', 'XDG_STATE_HOME': '${tmp.path}/state'};
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('resolves initial global skin and updates on refreshAll', () async {
      final watcher = GlobalSkinWatcher(every: const Duration(hours: 1), env: env);
      addTearDown(watcher.dispose);
      expect(watcher.value, 'native');

      await writeGlobalSkin('synthwave', env);
      GlobalSkinWatcher.refreshAll();
      expect(watcher.value, 'synthwave');

      await writeWindowsSetting(skinKey, 'follow', env);
      watcher.refresh();
      expect(watcher.value, 'native');
    });

    test('refreshAll tolerates a listener disposing another watcher', () async {
      final w1 = GlobalSkinWatcher(every: const Duration(hours: 1), env: env);
      final w2 = GlobalSkinWatcher(every: const Duration(hours: 1), env: env);
      final w3 = GlobalSkinWatcher(every: const Duration(hours: 1), env: env);
      addTearDown(w1.dispose);
      addTearDown(w3.dispose);
      var disposed = false;
      w1.addListener(() {
        if (!disposed) {
          disposed = true;
          w2.dispose();
        }
      });

      await writeGlobalSkin('zen', env);
      expect(() => GlobalSkinWatcher.refreshAll(), returnsNormally);
      expect(disposed, isTrue);
      expect(w1.value, 'zen');
      expect(w3.value, 'zen');
    });

    test('skips re-reading unchanged windows.json and notifies only on skin change', () async {
      await writeGlobalSkin('cozy', env);
      var reads = 0;
      var notifications = 0;
      final watcher = GlobalSkinWatcher(
        every: const Duration(milliseconds: 25),
        env: env,
        watchDirectory: false,
        readSettings: (e) {
          reads++;
          return readWindowsFile(e);
        },
      );
      addTearDown(watcher.dispose);
      watcher.addListener(() => notifications++);

      expect(watcher.value, 'cozy');
      expect(reads, 1);

      await Future<void>.delayed(const Duration(milliseconds: 90));
      watcher.refresh();
      watcher.refresh();
      expect(reads, 1);
      expect(notifications, 0);

      await writeWindowsSetting('style', 'glassy', env);
      watcher.refresh();
      expect(reads, 2);
      expect(notifications, 0);

      await writeGlobalSkin('terminal', env);
      watcher.refresh();
      expect(reads, 3);
      expect(watcher.value, 'terminal');
      expect(notifications, 1);
    });

    test('pause() stops polling and resume() catches up', () async {
      await writeGlobalSkin('native', env);
      var stats = 0;
      var reads = 0;
      final watcher = GlobalSkinWatcher(
        every: const Duration(milliseconds: 20),
        env: env,
        watchDirectory: false,
        statFile: (path) {
          stats++;
          return fileStatStamp(path, noFollow: true);
        },
        readSettings: (e) {
          reads++;
          return readWindowsFile(e);
        },
      );
      addTearDown(watcher.dispose);

      watcher.pause();
      expect(watcher.paused, isTrue);
      final statsAtPause = stats;
      final readsAtPause = reads;

      await writeGlobalSkin('disco', env);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(stats, statsAtPause);
      expect(reads, readsAtPause);
      expect(watcher.value, 'native');

      watcher.resume();
      expect(watcher.paused, isFalse);
      expect(watcher.value, 'disco');
      expect(reads, readsAtPause + 1);
    });
  });
}
