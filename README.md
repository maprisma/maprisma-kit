# maprisma-kit

Shared Dart and Flutter libraries for the Maprisma Linux desktop app family.

## Packages

### `packages/maprisma_core_kit` (pure Dart — no Flutter dependency)

Safe for `<app>_core` backend/CLI packages and background isolates. Depends only on `path` and `crypto`; Linux libc syscalls (`O_NOFOLLOW`, `O_EXCL`, `0700`/`0600`, `statx`, `flock`, `openat`/`renameat`) use `dart:ffi` directly with Linux platform guards.

| Barrel | Contents |
| --- | --- |
| `package:maprisma_core_kit/files.dart` | XDG helpers (`xdgConfigHome`, `xdgStateHome`, `xdgDataHome`, `xdgCacheHome`, `desktopKind` / `detectDesktop`), `private_files.dart` (`PrivateFolder` with `writeNew` (returns the new file's `FileIdentity`), `identity`, `unlink`, `removeIfSame` on the pinned folder, `StagingFile`, `atomicPrivateWrite`, `writeNewPrivate`, `readRegularNoFollow`, `readRegularBytes`, `makePrivateFolder`, `createPrivateTempDirectory`, `withFileLock`, `fileIdentity`, `executableByUser`, `whichCommand`, `chmodPath`). |
| `package:maprisma_core_kit/net.dart` | `Reply`, `FetchError`, `Fetcher`, `IoFetcher` (HTTPS-only including redirects, redirect limit, timeout, `maxBytes` cap, configurable `userAgent` and message formatter), `Gate`, `EtagCache`, `Net`. |
| `package:maprisma_core_kit/process.dart` | `ProcessRunner` (interface) / `BoundedProcessRunner` / `RunOutput` (since 0.5.1: argv only, stdout and stderr kept apart and bounded separately, optional `stdin`, `includeParentEnvironment`, one deadline; never throws: `exitCode` is `null` with `timedOut` / `truncated` / `startError`), and the older `readBoundedBytes`, `readBoundedText`, `readBoundedOutput`, `runBounded` (argv-only, no shell, timeout and `maxBytes` enforcement, SIGKILL / process-group kill). |
| `package:maprisma_core_kit/errors.dart` | `MaprismaError` (`code`, `message`, `cause`, `details`), `MaprismaErrorLike` (`code` + `userMessage`, for apps' own error types such as `ServiceError`), `describeError(e, {language, fmt})` (one sentence for people in the 8 languages; file, process, network, timeout, format and `FetchError` errors), `ErrorLog` (private `errors.log`, see below). |
| `package:maprisma_core_kit/clock.dart` | `Clock` (`DateTime Function()`) and `systemClock`, injectable where wall time is the subject (`VoiceInput.clock`, `GtkFonts`/`HyprRounding`/`Updater` `clock:`, `showUpdateProgressDialog(clock:)`). |
| `package:maprisma_core_kit/testing.dart` | Tests only, not in the main barrel: `FakeProcessRunner` (scripted by argv or program, records calls), `FakeFetcher` (scripted by URL, records requests), `FakeVoice` (the apps' `voice_fake.dart` class: a fake `maprisma-voice` on a temporary PATH; keep the 5-line `settle(WidgetTester)` helper locally), `FixedClock`, `TempHome`. |
| `package:maprisma_core_kit/desktop.dart` | `desktopLook` / `readDesktopLook` (COSMIC v1/v2 RON, Hyprland/Maprisma Shell `scheme.json`, KDE `kdeglobals`, `HyprRounding`, `GtkFonts`), `window_style_data.dart` (`windows.json` reader/writer/resolver), `window_size_store.dart` (`parseWindowSize`, `sizeToSave`, `WindowSizeKeeper`, `WindowPlaceKeeper`, `tiledByMaprismaTiling`). |
| `package:maprisma_core_kit/ai.dart` | `helpers_catalog.dart` (Maprisma AI helpers catalog + built-in fallback; since 0.3.4 a prompt never goes into process arguments, which other local users can read in `/proc`: every helper reads it on stdin (`catalogAskStdin(prompt, helper: h)`; agy as one stream-json user message, its answer via `catalogAskAnswer(h, stdout)`, see `catalogAskFormat`), `parseHelpersCatalog` drops entries with `{prompt}` or without `stdin: true`, `catalogAskArgv` throws `ArgumentError` for such a helper; shipped catalog version 4, so an older installed `helpers.json` with prompts in argv is not used; since 0.3.5 version 7: Copilot also gets `--deny-tool=read --disable-builtin-mcps`, so Maprisma 2.2.5's version 6 file without them is not used), `shared_ai.dart` (`maprisma-ai/settings.json` locked atomic store; helper order shared by every app: `isLocalServerHelperId` (only `llama:` / `lmstudio:`; since 0.3.3 never `ollama:`, which can forward to a cloud model), `isOllamaServerHelperId`, `sharedHelperTier`, `orderSharedHelperIds`, `automaticSharedOrder`, `resolveSharedHelper`: Automatic is llama-server / LM Studio first, then Ollama, AI agents last; a chosen helper that is not ready is never replaced), `voice_input.dart` (`maprisma-voice` client). |
| `package:maprisma_core_kit/screenshot.dart` | Parameterized F12 screenshot & companion `.txt` note saver backed by `PrivateFolder`. |
| `package:maprisma_core_kit/skin.dart` | App Skin ids (0.7.0): `skinKey`, `appSkins`, `normalizeSkin`, `skinLabel(skin, tr)`. |
| `package:maprisma_core_kit/i18n.dart` | `MaprismaI18n`, `maprismaLanguages` (`en`, `de`, `fr`, `es`, `it`, `pt`, `nl`, `pl`), `normalizeLanguageCode`, `systemLanguage`, `formatTemplate`. |

### `packages/maprisma_ui` (Flutter desktop UI)

Requires Flutter 3.47 or newer, Dart 3.13 or newer, `material_ui` and `maprisma_core_kit`. Starting with 0.9.0, use `package:material_ui/material_ui.dart` for Material widgets, theme types and `GlobalMaterialLocalizations` throughout the consuming app and its tests. Widgets read corner radii and optional borders from `MaprismaStyleExtension` (`ThemeExtension`) with Material defaults so each app keeps its own theme/skin system.

| Barrel | Contents |
| --- | --- |
| `package:maprisma_ui/window_style.dart` | Re-exports `window_style_data.dart` + `WindowStyleWatcher` (`ValueNotifier<double>`) + `withWindowAlpha(ThemeData, double)`. |
| `package:maprisma_ui/window.dart` | `EscFallback` & `escStep` (rule 5a), `window_size.dart` (re-exports keepers + `AppLifecycleStateMapping`), `WindowChannelApi` + `WindowChannel` (parameterized Linux runner `MethodChannel` wrapper) & `colorToHex`, `AppWindowEvents` (runner-to-Dart calls), `WindowSizeController`, `WindowPlaceController`, `LookRefresher`, `TitlebarSync` (0.6.0). |
| `package:maprisma_ui/update.dart` | The core kit's `update.dart` + clock, `UpdateHeaderButton` & co., `UpdaterStarter` (0.6.0). |
| `package:maprisma_ui/testing.dart` | Tests only: `FakeWindowChannel` (in-memory `WindowChannelApi`). |
| `package:maprisma_ui/settings.dart` | COSMIC-style `SettingsMetrics`, `pageTitleStyle`, `SettingsTitle`, `SettingsPage`, `SettingsSection`, `SettingsItem` (`SettingsRow`), `SettingsToggle`, `SettingsChoice`, `SettingsSlider`, `MaprismaStyleExtension`. |
| `package:maprisma_ui/skin.dart` | App Skins (0.7.0): the core kit's ids + `AppSkinStyle`, `skinStyle`, `AppSkin` (`of`, deprecated aliases `AppSkinData` / `AppSkinTheme` / `AppSkinExtension`), `activeSkinStyle`, `skinSwatchDot`, `applySkin`, `SkinTweaks`, `SkinRecipe`, `SkinInputs`, `LookColors`. |
| `package:maprisma_ui/controls.dart` | `SectionTitle`, `Hint`, `TabIntro`, `FoldCard`, `MaprismaStyleExtension`. |
| `package:maprisma_ui/voice.dart` | Re-exports `voice_input.dart` + `MicButton`, `insertDictatedText`, `AuraRing`, `AuraPalette`, `AuraRingPainter`, `oklchOf`, `oklchColor`. |
| `package:maprisma_ui/actions.dart` | `AsyncAction` (double-click guard: re-entry ignored, `busy` reset in `finally`, disposal-safe, `onError(error, message)` with `describeError`), `AsyncActionBuilder` (each call site keeps its own button), `guarded(fn)` for plain callbacks. |
| `package:maprisma_ui/errors.dart` | `installMaprismaErrorHandlers(appId:)` and the core kit's `errors.dart`. |
| `package:maprisma_ui/screenshot.dart` | `F12Screenshots`, `ScreenshotNoteDialog` (Esc keeps the note), `ScreenshotStrings` (8 languages). |

## Process runner, errors and fakes (0.5.1)

```dart
const runner = BoundedProcessRunner();            // default 10 s, 1 MiB per stream
final out = await runner.run(['pacman', '-Q', 'cosmic-comp'], timeout: const Duration(seconds: 2));
if (out.exitCode == null) { /* not started, timed out or cut off: unknown */ }
```

The kit's process hooks take an optional `processRunner:` (the old callback parameters still work and are deprecated): `GtkFonts` / `HyprRounding` (the runner is called with the bare program name, no `PATH` disk scan), `WindowPlaceKeeper` (with an injected `run` or `processRunner` it never talks to the live Hyprland socket), `hyprlandSizeNotUsers`, `probeCompatPacmanPackages` / `probeSelfLdd` / `Updater` (`commandOutputRunnerFor(runner)` adapts a runner to `CommandOutputRunner`). In tests:

```dart
import 'package:maprisma_core_kit/testing.dart';

final fake = FakeProcessRunner()..prints('hyprctl', '{"int": 12}');
expect(await HyprRounding(processRunner: fake, environment: const {}).read(), 12);
```

`describeError(error, language: 'de')` gives one translated sentence (`fmt:` formats the English template with an app's own catalog instead). An app's error type joins in by implementing `MaprismaErrorLike` (`String get code`, `String? get userMessage`) without changing its type.

### Double-click guard

```dart
final _start = AsyncAction(onError: (e, message) => toast(message), language: () => currentLanguage);
// dispose() it with the State
AsyncActionBuilder(
  action: _start,
  builder: (context, busy, run) => FilledButton(onPressed: busy ? null : () => run(_startSession), child: Text(tr('Start'))),
)
```

### Error handlers and log

```dart
WidgetsFlutterBinding.ensureInitialized();
installMaprismaErrorHandlers(appId: 'maprisma-chords');
```

`FlutterError.onError` logs and then hands the error to the handler that was there (Flutter's presentation stays as it was); `PlatformDispatcher.instance.onError` logs uncaught async errors, in debug mode also prints them with the stack, and returns `true`. No `runZonedGuarded`. The log is `$XDG_STATE_HOME/<appId>/errors.log`: folder `0700` (an existing folder is set to `0700`), file `0600`, written with `PrivateFolder.append` (never through a symlink, only an own file with one link), rotated to `errors.log.1` at 256 KB, entries cut at 32 KB, an error while logging is dropped. Error texts may hold paths or URLs: the file stays private and is never uploaded.

### F12 screenshots

```dart
late final _shots = F12Screenshots(
  windowShot: windowShot, navigator: _navigator, messenger: _messenger,
  appName: 'Maprisma Chords', filePrefix: 'maprisma-chords',
  folder: () => widget.screenshots, enabled: () => settings['screenshot_key'] != false,
  language: () => currentLanguage,
);
// initState: _shots.attach();   dispose: _shots.detach();
```

Same picture, dialog and snack bars as the Chords / Mail / Price Watch copies (the texts come from the kit's catalog, the Chords / Price Watch wording); "The window drew nothing." no longer shows a "Bad state:" prefix.

## Window events and controllers (0.6.0)

`AppWindowEvents(window)` owns the window channel's one handler (`window` is any `WindowChannelApi`: `WindowChannel('maprisma-<app>/window')`, or `FakeWindowChannel` in tests). The runners' methods:

| Runner sends | Dart side | Answer |
| --- | --- | --- |
| `open` (list of words) | `open` stream (`List<String>`) | `null` |
| `shown`, `hidden`, `closing`, `dragLeave` | streams of the same name | `null` |
| `focus` / `blur` | `focus` / `blur` streams, `focusChanges` (`true` / `false`) | `null` |
| `dragMotion` (`[x, y]`), `drop` (`{type, data}`) | `dragMotion` (`Offset`), `drop` (`WindowDrop`) | `null` |
| `busy` | `onBusy` (`FutureOr<bool>`) | its value, `false` when unset |
| `close-request` | awaits `onCloseRequest` | unset: `window.close()` |
| `quit-request` | awaits `onQuitRequest` | then always `quit-now` (also unset / on error) |
| anything else (mail `check`, radio `control`, …) | `onOther(MethodCall)` | its value; unset: `MissingPluginException` |

Stream events are delivered synchronously (as the apps' old callbacks). `dispose()` removes the handler unless a newer `AppWindowEvents` on the same channel object took it over.

The window shell is a set of small controllers; an app uses those it needs. Settings go through callbacks (`read(key)`, `write(key, value)`, sync or async) and the keys are parameters:

```dart
final window = WindowChannel('maprisma-price-watch/window');
// main(): the saved size before the first frame
unawaited(WindowSizeController.restore(window, settings['window_size']));

late final events = AppWindowEvents(window, onCloseRequest: () async {
  await size.flush();          // a resize right before closing is saved first
  await window.close();
});
late final size = WindowSizeController(window: window, read: store.get, write: store.set,
    tilingAppId: 'com.maprisma.PriceWatch')..start();               // key 'window_size'
late final place = WindowPlaceController(read: store.get, write: store.set)..start(); // Hyprland, 'window_position'
late final titlebar = TitlebarSync(window: window, theme: (platform) => theme(platform, 12)); // colors: true for header colours
late final looks = LookRefresher(read: readLook, initial: look, every: const Duration(seconds: 5),
    onChanged: (_) { setState(() {}); titlebar.sync(); })..start();  // looks.windowStyle: App windows alpha
late final updates = UpdaterStarter(given: widget.updater, create: makeUpdater, startUpdater: widget.startUpdater)..start();
```

`WindowSizeController` and `WindowPlaceController` take `environment:` / `processRunner:` / `processId:` for their default desktop checks, so tests use a private home (a `kwinrc` with Maprisma Tiling on or off) and a faked `hyprctl` instead of the real desktop. Each controller registers its own `WidgetsBindingObserver` in `start()` (metrics, lifecycle, platform brightness) and removes it in `dispose()`. `LookRefresher` reads on its timer, on a light/dark change and on `resumed` (not within 2 s of the last read); with `every` it also owns the `WindowStyleWatcher`. `UpdaterStarter` starts only an own updater, only with `startUpdater: true` and never under `FLUTTER_TEST`.

## App Skins (0.7.0)

The skin colours are the same in every app, but the apps lay them onto the theme in six ways. `applySkin` keeps each way (`SkinRecipe`) and the per-app differences (`SkinTweaks`), so an app replaces its `skin.dart` with a wrapper and looks exactly as before. Delete `skin.dart`, import `package:maprisma_ui/skin.dart`, keep the app's `applySkinToTheme` name as the wrapper:

```dart
// Mail, Price Watch
ThemeData applySkinToTheme(ThemeData base, String? skin, {double? radius}) =>
    applySkin(base, skin, radius: radius ?? base.extension<Corners>()?.radius ?? 12);
```

| App | `controlRadius:` | `tweaks:` | `desktopColors(...)` |
| --- | --- | --- | --- |
| Mail, Price Watch | – | `SkinTweaks()` | `()` merged |
| Chords | – | `SkinTweaks(readableAccent: true)` | `()` merged |
| My Apps | – | `SkinTweaks(inputs: SkinInputs.focusOnly, snackBarFontSize: 14, tooltipWait: Duration(milliseconds: 500), onLook: (c) => Look(bg: c.background, fg: c.foreground, accent: c.accent, muted: c.muted, dim: c.dim, selection: c.selection, selectionFg: c.selectionForeground, red: prev?.red ?? c.error, green: prev?.green ?? Color(0xff3a944a), yellow: prev?.yellow ?? Color(0xffc88800)))` with `prev = base.extension<Look>()` | `()` merged |
| Settings | `base.extension<Corners>()?.control` | `SkinTweaks(recipe: SkinRecipe.panel, errorContrast: true, styleBorder: true)` | `(selectionMix: 0.28)` merged |
| Theme | `base.extension<Corners>()?.control` | `SkinTweaks(recipe: SkinRecipe.panel, inputs: SkinInputs.untouched, hoverFocus: true, snackBarOnSelection: true, onLook: (c) => Look(…, red: prev?.red ?? c.error))` | `(selectionMix: 0.28)` merged |
| Playground | – | `SkinTweaks(recipe: SkinRecipe.compact)` | `(extended: false)` replacing |
| Launcher | – | `SkinTweaks(recipe: SkinRecipe.compact, inputs: SkinInputs.fillAndFocus)` | `(extended: false)` replacing |
| Narrator (settings) | – | `SkinTweaks(recipe: SkinRecipe.narrator)` | `(extended: false)` |
| Video Translator | – | `SkinTweaks(recipe: SkinRecipe.videoTranslator)` | `(extended: false)` |
| Maprisma, agy | – | `SkinTweaks(recipe: SkinRecipe.rebuild, extraExtensions: [Corners(r), base.extension<AppFonts>() ?? const AppFonts()], sliderThumbShape: KnobShape(square: r <= 0))` with `r` the radius passed | `(extended: false)`; labels `skinLabel(skin, (s) => s)` |

`toDesktopColors()` is gone on purpose: each app picks its `desktopColors(...)` call from the table. The exact wrappers are in `packages/maprisma_ui/test/skin_test.dart`, tested against verbatim copies of every app's old `skin.dart` (`test/skin_fixtures/`), which stay as regression references until the recipes are merged (a merge is a visible change and replaces the fixtures it affects).

## Linux runner headers (0.5.1)

`runner/desktop_session.h` (`maprisma_on_hyprland()`, byte-identical to the apps' copies) and `runner/maprisma_window.h` (all `static inline`, so a runner using only some of them still builds with `-Wall -Werror`; C and C++):

| Helper | Replaces the app's |
| --- | --- |
| `maprisma_size_monitor(window)` | `size_monitor` |
| `maprisma_resize_clamped(window, w, h, min_w, min_h)` | `resize_clamped` (min size now a parameter: 420x320 most apps, 600x540 Radio) |
| `maprisma_window_size(window, &w, &h)` / `maprisma_window_geometry(window)` (FlValue map `{width, height, free}`) | `window_geometry`; all 5 GDK tiled flags count, so a KDE/COSMIC half-screen snap is no longer saved as the user's size (Radio/Chords behaviour, a fix for the 8 one-flag apps) |
| `maprisma_set_header_colors(bg, fg, border)` / `maprisma_hex_arg(map, key)` | the 3-argument `set_header_colors` / `hex_arg` (Settings, Theme, Radio, Chords; Narrator and Video Translator keep theirs) |

Copy both files into `linux/runner/` (define `MAPRISMA_WINDOW_NO_FLUTTER` before the include to leave out the `FlValue` helpers). `tools/check-runner.py <app repos…>` lists every `linux/runner` folder and whether each header is there and byte-identical (`--require maprisma_window.h` makes a missing one fail; exit 1 on any difference or symlink).

## Consuming in a Maprisma app

Since 0.5.0 apps depend on a **version range** of a release tag (see [`template/pubspec.yaml.example`](template/pubspec.yaml.example)). The app and every `<app>_core` package that depends on the kit need `environment: sdk: ^3.9.0` (or newer) for `tag_pattern`.

```yaml
environment:
  sdk: ^3.9.0

dependencies:
  maprisma_core_kit:
    git:
      url: https://github.com/maprisma/maprisma-kit.git
      path: packages/maprisma_core_kit
      tag_pattern: v{{version}}
    version: ^0.5.0
  maprisma_ui:
    git:
      url: https://github.com/maprisma/maprisma-kit.git
      path: packages/maprisma_ui
      tag_pattern: v{{version}}
    version: ^0.5.0
```

`pub get` picks the newest `vX.Y.Z` tag inside the range and records the resolved commit in `pubspec.lock`, so builds stay reproducible; `flutter pub upgrade maprisma_core_kit maprisma_ui` moves to a newer compatible tag. `maprisma_ui` itself depends on `maprisma_core_kit` the same way, so app and `_core` package unify on one kit version.

> **Do not pin `ref: <sha>` any more.** A `ref:` dependency cannot be unified with `maprisma_ui`'s `tag_pattern` dependency on `maprisma_core_kit` and fails version solving. For an exact version use `version: 0.5.0` (without `^`) together with `tag_pattern`.

### Local development workflow

When iterating on `maprisma-kit` alongside a consumer app, add a gitignored `pubspec_overrides.yaml` in the consumer package (see [`template/pubspec_overrides.yaml.example`](template/pubspec_overrides.yaml.example)):

```yaml
dependency_overrides:
  maprisma_core_kit:
    path: /mnt/Data/Projects/maprisma-kit/packages/maprisma_core_kit
  maprisma_ui:
    path: /mnt/Data/Projects/maprisma-kit/packages/maprisma_ui
```

### Releasing a kit version

`tools/bump-kit.py` does every step as a dry run unless `--write` is given:

```bash
python3 tools/bump-kit.py release 0.5.1 --write   # both package versions, maprisma_ui's maprisma_core_kit range, CHANGELOG stub
# edit CHANGELOG.md, run the checks, commit
python3 tools/bump-kit.py tag 0.5.1 --write       # annotated tag v0.5.1 on HEAD (never pushes)
git push origin main v0.5.1
python3 tools/bump-kit.py consumers 0.5.1 /mnt/Data/Projects/maprisma-price-watch            # list what would change
python3 tools/bump-kit.py consumers 0.5.1 /mnt/Data/Projects/maprisma-price-watch --write    # tag_pattern + ^0.5.1, SDK >= 3.9
```

`consumers` takes app repos or single `pubspec.yaml` files. Name the consumer repos explicitly: scanning all of `/mnt/Data/Projects` also finds checkouts that must not be moved (for example extra worktrees). It rewrites kit git dependencies under `dependencies:` / `dev_dependencies:` only (never `dependency_overrides:`), in any key order, keeps the file's line endings, raises SDK lower bounds below 3.9.0 to `^3.9.0`, and refuses (with the file name) flow-style kit entries and SDK constraints it cannot read (`any`, `>3.8.0`). It plans every file before writing any, writes atomically, and skips `dist/`, `.flutter-previews/`, `build/`, `.dart_tool/` and the kit itself. `--exact` writes `version: X.Y.Z`. `tag` refuses unless `maprisma_ui`'s `maprisma_core_kit` dependency is exactly the canonical url/path/tag_pattern + `^X.Y.Z` and the CHANGELOG section no longer holds the TODO stub. Tests: `python3 -m unittest discover -s tools -p 'test_*.py'`.

### Checking before a push

`tag_pattern` resolves against the remote's tags, so a new kit version can be tried in an app before anything is pushed by keeping the github url and pointing git at a local mirror (a different url in the app would not unify with `maprisma_ui`'s own github dependency on `maprisma_core_kit`):

```bash
git clone --bare -b <branch> /mnt/Data/Projects/maprisma-kit /tmp/check/maprisma-kit.git
git -C /tmp/check/maprisma-kit.git tag -a v0.5.1 -m "check" <branch>
export PUB_CACHE=/tmp/check/pub-cache   # keep the fake tag out of the real pub cache
export GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0=url.file:///tmp/check/maprisma-kit.git.insteadOf
export GIT_CONFIG_VALUE_0=https://github.com/maprisma/maprisma-kit.git
# in a scratch copy of the app: bump-kit.py consumers 0.5.1 . --write, then flutter pub get / analyze / test / build
```

## Running checks

The kit root is a pub workspace (`resolution: workspace` in both packages): one `pub get` at the root resolves both packages together (one root `pubspec.lock`; `maprisma_ui` uses the local `maprisma_core_kit`). Use Flutter's bundled `dart`, a standalone Dart SDK cannot resolve the Flutter package.

```bash
export PATH="/mnt/Data/flutter/bin:$PATH"
flutter pub get && flutter analyze
(cd packages/maprisma_core_kit && dart test)
(cd packages/maprisma_ui && flutter test)
python3 -m unittest discover -s tools -p 'test_*.py'
```

Run tests without a display (`unset DISPLAY WAYLAND_DISPLAY`).

On Windows use Flutter's bundled Dart, a user-private temporary folder on NTFS,
and a checkout with symlink support. The tests compile disposable Dart helpers
for voice and child processes. They use Windows PowerShell to check ACL inheritance,
`fsutil` for temporary hard links and OpenSSL for loopback HTTPS. Git for Windows
can supply OpenSSL without a PATH change. Windows runs the shared assertions and
reports explicit skips for Linux installation, desktop, CLI isolation and POSIX
permission or FIFO checks. Run those checks on Linux before integration.

## License

MIT — see [LICENSE](LICENSE).
