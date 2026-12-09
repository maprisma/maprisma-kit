# Changelog

All notable changes to `maprisma-kit` (`maprisma_core_kit` and `maprisma_ui`) are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.5.1] - 2026-12-09

### Added
- **Process runner (`maprisma_core_kit`, `process.dart`)**: `ProcessRunner` interface, `BoundedProcessRunner` (own `Process.start` helper: argv only, stdout and stderr read separately and each bounded by `maxBytes`, optional `stdin` written then closed without blocking, `environment` + `includeParentEnvironment`, one deadline for the whole run, SIGKILL when a bound is hit, a child holding the pipes open never outlives the deadline) and `RunOutput {int? exitCode, stdout, stderr, timedOut, truncated, startError}` — never throws for a start failure, timeout or overflow. Not a wrapper over `runBounded` (which closes stdin and merges the streams); `runBounded` / `readBounded*` stay as they are.
- **Optional `processRunner:` on the kit's process hooks**: `GtkFonts` and `HyprRounding` (an injected runner is called with the bare program name, no `PATH` disk scan), `WindowPlaceKeeper` (uses the Hyprland socket only when neither `run` nor `processRunner` is given), `hyprlandSizeNotUsers`, `probeCompatPacmanPackages`, `probeSelfLdd` and `Updater`; `commandOutputRunnerFor(runner)` adapts a runner to `CommandOutputRunner` (keeps `okCodes`, `null` on timeout / overflow / start failure, so the pacman probe's `{0, 1}` and "unknown" stay).
- **Errors (`maprisma_core_kit`, `errors.dart`)**: `MaprismaError implements Exception, MaprismaErrorLike {code, message, cause, details}` for new code; `MaprismaErrorLike` (`code` + `userMessage`) for existing error types (e.g. `ServiceError extends StateError` keeps its type and fields); `describeError(error, {language = 'en', fmt})`: one sentence for people from a pure-Dart catalog in en/de/fr/es/it/pt/nl/pl (file errors by errno — not found, permission, disk full, read-only, exists —, program missing / could not start, connection, TLS, HTTP, `OSError`, `TimeoutException`, `FormatException`, `FetchError`'s own message, `MaprismaErrorLike.userMessage`), `fmt` formats the English template with an app's catalog instead; `MessageFormatter` typedef.
- **`ErrorLog` (`maprisma_core_kit`)**: private `$XDG_STATE_HOME/<appId>/errors.log` through `PrivateFolder` (folder set to `0700` with `restrictToOwner()`, file `0600`), time (UTC) + type + text + context + stack per entry, entries cut at 32 KB, rotation to `errors.log.1` at 256 KB (`renameat`), an entry arriving while one is being written is dropped, failures return `false` and never throw.
- **`PrivateFolder.append(name, bytes)`** (`O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK|O_NOCTTY` relative to the pinned folder; only a regular file of this account with one hard link; group/other bits removed) and **`PrivateFolder.rename(from, to)`** (`renameat` inside the folder).
- **`clock.dart`**: `typedef Clock = DateTime Function()` and `systemClock`; `VoiceInput.clock` (status cache age), `GtkFonts` / `HyprRounding` / `Updater` `clock:` now typed `Clock`, `showUpdateProgressDialog(clock:)` (download progress throttling). The update store's lock wait now measures with a `Stopwatch` (a wall-clock jump no longer shortens or stretches it); temp-name suffixes keep their own source.
- **`package:maprisma_core_kit/testing.dart`** (tests only, not in the main barrel, pure Dart): `FakeProcessRunner` (answers by exact argv, then program or its basename, records calls; unscripted = missing program), `FakeFetcher` (answers by URL: `Reply`, error or function; records requests), `FakeVoice` (the apps' byte-identical `test/voice_fake.dart` class: same API, so apps switch by import and keep their 5-line `settle(WidgetTester)`), `FixedClock`, `TempHome` (private home with the four XDG folders and an environment map). The kit's own voice tests use it.
- **`AsyncAction` / `AsyncActionBuilder` / `guarded` (`maprisma_ui`, `actions.dart`)**: double-click guard for async buttons: re-entry ignored, `busy` (`ValueListenable<bool>`) reset in `finally`, after `dispose()` nothing is notified and `onError` is not called (`mounted` for callers), `onError(Object error, String message)` with `describeError` in the action's `language` (or `fmt`); without `onError` errors are rethrown. `AsyncActionBuilder(action, builder: (context, busy, run) => …)` keeps each call site's own button; `guarded(fn)` for plain callbacks.
- **`installMaprismaErrorHandlers({required appId})` (`maprisma_ui`, `errors.dart`)**: `FlutterError.onError` logs to `ErrorLog` and hands on to the previous handler (presentation unchanged); `PlatformDispatcher.instance.onError` logs, in `kDebugMode` also `debugPrint`s error and stack, calls a previous handler and returns `true`. No `runZonedGuarded`. Returns `MaprismaErrorHandlers` (`log`, `uninstall()`); a second install replaces the first.
- **`F12Screenshots` + `ScreenshotNoteDialog` (`maprisma_ui`, `screenshot.dart`)** from the identical Chords / Mail / Price Watch copies: plain F12 only, `enabled` asked per key press, one shot at a time, PNG of the `RepaintBoundary` via the kit's `saveScreenshot`, note dialog (Done, Enter and Esc keep the text: `PopScope(canPop: false)`), snack bars on failure; its 7 texts in an 8-language catalog (`ScreenshotStrings`, Chords / Price Watch wording; Mail's fr/es/pt/nl texts differ slightly). "The window drew nothing." no longer carries StateError's "Bad state: " prefix.
- **Linux runner headers (`runner/`)**: `desktop_session.h` (byte-copy of the apps' identical copies) and `maprisma_window.h` (all `static inline`, C and C++): `maprisma_size_monitor`, `maprisma_resize_clamped(window, w, h, min_w, min_h)`, `maprisma_window_size` / `maprisma_window_geometry` with all 5 GDK tiled flags (Radio/Chords behaviour: a KDE/COSMIC half-screen snap is not saved as the user's size), `maprisma_set_header_colors(bg, fg, border)` and `maprisma_hex_arg` (FlValue helpers left out with `MAPRISMA_WINDOW_NO_FLUTTER`). Compile-checked with `-Wall -Werror` (C11 and C++14, with and without flutter_linux, using none / some / all helpers).
- **`tools/check-runner.py`**: finds every `linux/runner` folder under the given app repos and reports per header whether it is there and byte-identical to the kit's (exit 1 on a difference or a symlink, `--require` makes a missing header fail; skips `dist/`, `build/`, `ephemeral/` …). Tests in `tools/test_check_runner.py`.

### Deprecated
- The old callback hooks (still working): `GtkFonts(run:)`, `HyprRounding(run:)`, `WindowPlaceKeeper(run:)`, `hyprlandSizeNotUsers(clients:)`, `probeCompatPacmanPackages(run:)`, `probeSelfLdd(run:)`, `Updater(runCommand:)` — pass `processRunner:` instead. Apps whose tests still pass them get `deprecated_member_use` infos from `flutter analyze` after moving to 0.5.1.

## [0.5.0] - 2026-12-09

### Changed
- **Version ranges instead of commit pins.** Apps now depend on the kit with `git: {url, path, tag_pattern: v{{version}}}` + `version: ^0.5.0` (Dart pub picks the newest matching `vX.Y.Z` tag; `pubspec.lock` keeps the resolved commit, so builds stay reproducible). `ref: <40-char sha>` pins no longer work together with `maprisma_ui` 0.5.0 and must be replaced (`tools/bump-kit.py consumers 0.5.0 <repos> --write`).
- `maprisma_ui` depends on `maprisma_core_kit` the same way (`tag_pattern: v{{version}}`, `version: ^0.5.0`) instead of `path: ../maprisma_core_kit`, which conflicted with the apps' own tag_pattern dependency.
- SDK lower bound `^3.9.0` (needed for `tag_pattern`) in both packages; apps and their `*_core` packages that depend on the kit need it too.
- Kit root `pubspec.yaml` is a pub workspace (`resolution: workspace` in both packages) for local development: one root `pubspec.lock` instead of one per package, and `dart pub get` inside the kit needs Flutter's bundled `dart`.
- `tools/bump-kit.py` rewritten: `release X.Y.Z` (both package versions, `maprisma_ui`'s `maprisma_core_kit` range and a CHANGELOG stub in lockstep), `tag X.Y.Z` (annotated `vX.Y.Z`, never pushes), `consumers X.Y.Z <paths>` (tag_pattern + `^X.Y.Z`, `--exact` for `X.Y.Z`, raises SDK bounds below 3.9.0 and refuses unreadable ones, any order of `url`/`path`/`ref`, comments, quotes and CRLF files, only `dependencies:`/`dev_dependencies:`, refuses flow-style kit entries, plans all files before atomic writes, skips `dist/`, `.flutter-previews/`, `build/`, `.dart_tool/`); `tag` checks `maprisma_ui`'s `maprisma_core_kit` dependency exactly and refuses an unedited CHANGELOG stub. All commands are dry runs unless `--write`. Pre-push checks use a local mirror via git `insteadOf` (README). Tests in `tools/test_bump_kit.py`.

### Added
- `docs/phase3-plan.md`: the reviewed plan for kit phase 3 (Flutter side).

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
