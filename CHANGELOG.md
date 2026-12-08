# Changelog

All notable changes to `maprisma-kit` (`maprisma_core_kit` and `maprisma_ui`) are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.4.3] - 2026-12-08

### Added
- **Loadable local models (`maprisma_core_kit`, `ai.dart`)**: `localServerModelLoadable(row)` tells whether a `/v1/models` (or llama.cpp `/models`) row can be loaded. A llama.cpp router (`--models-preset models.ini`) lists every preset section even without a GGUF file (`source: "preset"`, no `-m`/`--model`/`-hf`/`--hf-repo`/`-mu`/`--model-url` in `status.args`); such rows are not loadable and must not become `llama:<id>` helpers, so Automatic never picks a model that cannot load and fresh installs without models get no llama helpers. Rows without a `status` map (single-model llama-server, LM Studio, Ollama) stay loadable; `status.value` `loaded`/`loading`/`sleeping` is loadable and `incomplete`/`downloading`/`download_failed`/`failed` is not, whatever the args say; otherwise (`unloaded`) a model argument (also `-dr`/`--docker-repo`, `--model=<value>` and built-in `--…-default` shortcuts except `--spec-default`; never the value of `--alias`/`-a`, never an empty or flag-like value) or a non-preset source (`models_dir`, `cache`) makes it loadable. Also `loadableLocalServerModels(rows)`, `localServerModelsState(rows)` → `LocalServerModels.none` / `.notLoadable` / `.loadable` (for "llama.cpp is running — no models in <folder> yet"), and `llamaModelsDir()` reading `LLAMA_ARG_MODELS_DIR` from `$XDG_CONFIG_HOME/llama.cpp/server.env` (`readRegularBytes`, 64 KiB, simple shell quoting, `export`, ` #comment`, `~`/`$HOME` expansion outside single quotes; null if missing, blank or no home). Nothing downloads a model. Tests `loadable_models_test.dart`.

## [0.4.2] - 2026-12-08

### Fixed
- **`SettingsPage` semantics crash (`maprisma_ui`)**: the page's `ListView` now uses `addSemanticIndexes: false`. Its single tall child sat in an `IndexedSemantics` node that is no semantics boundary, and with Flutter 3.47 the semantics pass threw "Null check operator used on a null value" (`_updateSemanticsNodeGeometry`) when a new look cross-faded the theme while a drop-down was closing and a button was scrolled beyond viewport + cache extent (seen in Maprisma Settings › Corners). Regression test `settings_page_semantics_test.dart`.

## [0.4.1] - 2026-12-08

### Added
- `fileStatStamp` / `FileStatStamp` in `maprisma_core_kit` for lightweight single-syscall `statx` metadata stamps (`inode`, `device`, `size`, `mtime`).
- `resolveWindowStyleFromSettings` in `maprisma_core_kit` to resolve window style from already-parsed settings without re-reading `windows.json`.
- `WindowStyleWatcher.pause()`, `WindowStyleWatcher.resume()`, `WindowStyleWatcher.paused`, automatic `AppLifecycleState` pausing while hidden, and parent-directory `Directory.watch` with periodic fallback.
- `WindowPlaceKeeper.flush()` to explicitly sample and persist the floating window position while still mapped (keeping the last sampled place if already unmapped).
- Optional `LookPaths.readFile` hook for testing file-read behavior.

### Changed
- **Performance (`WindowStyleWatcher`)**: replaced unconditional 3 s `windows.json` read + `jsonDecode` with a cheap `statx` check (`mtime` + `size` + `inode`), watching the parent directory for atomic renames, pausing when hidden, and notifying listeners only when the resolved alpha changes.
- **Performance (`WindowPlaceKeeper`)**: query Hyprland's IPC request socket (`$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket.sock`, falling back to `hyprctl`) while keeping the 2 s default polling interval, parse clients JSON once per sample and once per `restore()` retry (down from 2–5 parses), cancel the periodic timer while hidden (keeping the last sampled place when Hyprland has already unmapped the window), and make `start()` idempotent so duplicate timers are never created.
- **Performance (`atomicSwapAppImage`)**: moved post-write `fsync` + `fchmod` + open-fd SHA-256 readback (and post-rename directory `fsync`) off the UI isolate via `Isolate.run`, and replaced per-64 KiB `Uint8List.fromList` copies with zero-copy views over the native read buffer.
- **Performance (`desktop_look.dart`)**: precompiled all `RegExp` patterns once at module scope instead of per call/iteration, and eliminated duplicate COSMIC (`is_dark`, `background`, `accent`) and KDE (`kdeglobals`) file reads per `desktopLook` call while preserving the 30 s caches.
- **Performance (`helpers_catalog.dart`)**: memoized `shippedHelpersCatalog` so the shipped JSON snapshot is parsed once, and precompiled the control-character filter `RegExp`.

## [0.4.0] - 2026-12-07

### Added
- Shared self-update engine and desktop compatibility advisories across `maprisma_core_kit` and `maprisma_ui`.
