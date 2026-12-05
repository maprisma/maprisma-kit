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

Pin the **full 40-character commit SHA** of a release tag in your app's `pubspec.yaml` (see [`template/pubspec.yaml.example`](template/pubspec.yaml.example)).

> **Why a full commit SHA instead of a tag name?**
> `maprisma_ui` depends on `maprisma_core_kit` via a relative `path: ../maprisma_core_kit`. When Dart `pub` resolves a `git:` dependency with an internal relative `path:`, it rewrites that transitive dependency to the resolved 40-character commit SHA. If `<app>_core` also depends directly on `maprisma_core_kit` via `git:`, using the same 40-character commit SHA ensures Dart `pub` unifies both references cleanly (a symbolic tag like `v0.1.0` or `HEAD` would conflict with the resolved SHA).

```yaml
dependencies:
  maprisma_core_kit:
    git:
      url: https://github.com/maprisma/maprisma-kit.git
      ref: <40-char-commit-sha> # v0.1.0
      path: packages/maprisma_core_kit
  maprisma_ui:
    git:
      url: https://github.com/maprisma/maprisma-kit.git
      ref: <40-char-commit-sha> # v0.1.0
      path: packages/maprisma_ui
```

### Local development workflow

When iterating on `maprisma-kit` alongside a consumer app, add a gitignored `pubspec_overrides.yaml` in the consumer package (see [`template/pubspec_overrides.yaml.example`](template/pubspec_overrides.yaml.example)):

```yaml
dependency_overrides:
  maprisma_core_kit:
    path: /mnt/Data/Projects/maprisma-kit/packages/maprisma_core_kit
  maprisma_ui:
    path: /mnt/Data/Projects/maprisma-kit/packages/maprisma_ui
```

To bump the pinned `ref:` across multiple Maprisma app repos after tagging a release (automatically resolves a tag to its 40-char commit SHA):

```bash
python3 tools/bump-kit.py v0.1.0 /mnt/Data/Projects/maprisma-my-apps /mnt/Data/Projects/maprisma-mail
```

## Running checks

```bash
export PATH="/mnt/Data/flutter/bin:$PATH"
(cd packages/maprisma_core_kit && dart pub get && dart analyze && dart test)
(cd packages/maprisma_ui && flutter pub get && flutter analyze && flutter test)
```

## License

MIT — see [LICENSE](LICENSE).
