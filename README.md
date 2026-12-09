# maprisma-kit

Shared Dart and Flutter libraries for the Maprisma Linux desktop app family.

## Packages

### `packages/maprisma_core_kit` (pure Dart — no Flutter dependency)

Safe for `<app>_core` backend/CLI packages and background isolates. Depends only on `path` and `crypto`; Linux libc syscalls (`O_NOFOLLOW`, `O_EXCL`, `0700`/`0600`, `statx`, `flock`, `openat`/`renameat`) use `dart:ffi` directly with Linux platform guards.

| Barrel | Contents |
| --- | --- |
| `package:maprisma_core_kit/files.dart` | XDG helpers (`xdgConfigHome`, `xdgStateHome`, `xdgDataHome`, `xdgCacheHome`, `desktopKind` / `detectDesktop`), `private_files.dart` (`PrivateFolder` with `writeNew` (returns the new file's `FileIdentity`), `identity`, `unlink`, `removeIfSame` on the pinned folder, `StagingFile`, `atomicPrivateWrite`, `writeNewPrivate`, `readRegularNoFollow`, `readRegularBytes`, `makePrivateFolder`, `createPrivateTempDirectory`, `withFileLock`, `fileIdentity`, `executableByUser`, `whichCommand`, `chmodPath`). |
| `package:maprisma_core_kit/net.dart` | `Reply`, `FetchError`, `Fetcher`, `IoFetcher` (HTTPS-only including redirects, redirect limit, timeout, `maxBytes` cap, configurable `userAgent` and message formatter), `Gate`, `EtagCache`, `Net`. |
| `package:maprisma_core_kit/process.dart` | `readBoundedBytes`, `readBoundedText`, `readBoundedOutput`, `runBounded` (argv-only, no shell, timeout and `maxBytes` enforcement, SIGKILL / process-group kill). |
| `package:maprisma_core_kit/desktop.dart` | `desktopLook` / `readDesktopLook` (COSMIC v1/v2 RON, Hyprland/Maprisma Shell `scheme.json`, KDE `kdeglobals`, `HyprRounding`, `GtkFonts`), `window_style_data.dart` (`windows.json` reader/writer/resolver), `window_size_store.dart` (`parseWindowSize`, `sizeToSave`, `WindowSizeKeeper`, `WindowPlaceKeeper`, `tiledByMaprismaTiling`). |
| `package:maprisma_core_kit/ai.dart` | `helpers_catalog.dart` (Maprisma AI helpers catalog + built-in fallback; since 0.3.4 a prompt never goes into process arguments, which other local users can read in `/proc`: every helper reads it on stdin (`catalogAskStdin(prompt, helper: h)`; agy as one stream-json user message, its answer via `catalogAskAnswer(h, stdout)`, see `catalogAskFormat`), `parseHelpersCatalog` drops entries with `{prompt}` or without `stdin: true`, `catalogAskArgv` throws `ArgumentError` for such a helper; shipped catalog version 4, so an older installed `helpers.json` with prompts in argv is not used; since 0.3.5 version 7: Copilot also gets `--deny-tool=read --disable-builtin-mcps`, so Maprisma 2.2.5's version 6 file without them is not used), `shared_ai.dart` (`maprisma-ai/settings.json` locked atomic store; helper order shared by every app: `isLocalServerHelperId` (only `llama:` / `lmstudio:`; since 0.3.3 never `ollama:`, which can forward to a cloud model), `isOllamaServerHelperId`, `sharedHelperTier`, `orderSharedHelperIds`, `automaticSharedOrder`, `resolveSharedHelper`: Automatic is llama-server / LM Studio first, then Ollama, AI agents last; a chosen helper that is not ready is never replaced), `voice_input.dart` (`maprisma-voice` client). |
| `package:maprisma_core_kit/screenshot.dart` | Parameterized F12 screenshot & companion `.txt` note saver backed by `PrivateFolder`. |
| `package:maprisma_core_kit/i18n.dart` | `MaprismaI18n`, `maprismaLanguages` (`en`, `de`, `fr`, `es`, `it`, `pt`, `nl`, `pl`), `normalizeLanguageCode`, `systemLanguage`, `formatTemplate`. |

### `packages/maprisma_ui` (Flutter desktop UI)

Depends on `flutter` and `maprisma_core_kit`. Widgets read corner radii and optional borders from `MaprismaStyleExtension` (`ThemeExtension`) with Material defaults so each app keeps its own theme/skin system.

| Barrel | Contents |
| --- | --- |
| `package:maprisma_ui/window_style.dart` | Re-exports `window_style_data.dart` + `WindowStyleWatcher` (`ValueNotifier<double>`) + `withWindowAlpha(ThemeData, double)`. |
| `package:maprisma_ui/window.dart` | `EscFallback` & `escStep` (rule 5a), `window_size.dart` (re-exports keepers + `AppLifecycleStateMapping`), `WindowChannel` (parameterized Linux runner `MethodChannel` wrapper) & `colorToHex`. |
| `package:maprisma_ui/settings.dart` | COSMIC-style `SettingsMetrics`, `pageTitleStyle`, `SettingsTitle`, `SettingsPage`, `SettingsSection`, `SettingsItem` (`SettingsRow`), `SettingsToggle`, `SettingsChoice`, `SettingsSlider`, `MaprismaStyleExtension`. |
| `package:maprisma_ui/controls.dart` | `SectionTitle`, `Hint`, `TabIntro`, `FoldCard`, `MaprismaStyleExtension`. |
| `package:maprisma_ui/voice.dart` | Re-exports `voice_input.dart` + `MicButton`, `insertDictatedText`, `AuraRing`, `AuraPalette`, `AuraRingPainter`, `oklchOf`, `oklchColor`. |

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

`consumers` takes app repos or single `pubspec.yaml` files. Name the consumer repos explicitly: scanning all of `/mnt/Data/Projects` also finds checkouts that must not be moved (for example the `maprisma-agy` collaboration worktree). It rewrites kit git dependencies under `dependencies:` / `dev_dependencies:` only (never `dependency_overrides:`), in any key order, keeps the file's line endings, raises SDK lower bounds below 3.9.0 to `^3.9.0`, and refuses (with the file name) flow-style kit entries and SDK constraints it cannot read (`any`, `>3.8.0`). It plans every file before writing any, writes atomically, and skips `dist/`, `.flutter-previews/`, `build/`, `.dart_tool/` and the kit itself. `--exact` writes `version: X.Y.Z`. `tag` refuses unless `maprisma_ui`'s `maprisma_core_kit` dependency is exactly the canonical url/path/tag_pattern + `^X.Y.Z` and the CHANGELOG section no longer holds the TODO stub. Tests: `python3 -m unittest discover -s tools -p 'test_*.py'`.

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

## License

MIT — see [LICENSE](LICENSE).
