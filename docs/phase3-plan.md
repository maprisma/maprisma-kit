# Kit plan phase 3 — Flutter part (plan for review, round 2)

Repos: Dart kit /mnt/Data/Projects/maprisma-kit (packages/maprisma_core_kit, packages/maprisma_ui, tools/bump-kit.py), Flutter 3.47.9 / Dart 3.13.7.
Consumers (14): maprisma (flutter_app, window_manager; private origin + public remote), settings, theme, launcher, playground, my-apps, mail (PRIVATE), radio, chords, price-watch, ai-monitor, dev-monitor (PRIVATE), narrator (settings/), video-translator (app/).
Rules: keep KDE, COSMIC and Hyprland (Omarchy) working; apps look and behave exactly as now unless a bug is fixed; all new user-visible text in 8 languages; tests per change, mutation-checked; agy review until CLEAN per kit tag and per consumer wave.

Kit versions are split by risk (round-1 finding 17): v0.5.0 = A only; v0.5.1 = B+C+D+G; v0.6.0 = E+F after a pilot.

## Step A — kit v0.5.0: version ranges instead of SHAs
1. maprisma_ui depends on maprisma_core_kit via `git: {url, path: packages/maprisma_core_kit, tag_pattern: v{{version}}}, version: ^0.5.0` (a sibling `path:` dep conflicts with consumers' tag_pattern deps — verified).
2. Kit root `pubspec.yaml` with `workspace:` + `resolution: workspace` in both packages for local development. Side effects accepted and documented: one root pubspec.lock (per-package lockfiles go), `dart pub get` in the kit needs Flutter's bundled dart.
3. SDK lower bound `^3.9.0` in both kit packages and in every consumer app / `*_core` package that depends on the kit.
4. tools/bump-kit.py:
   - sets both package `version:` fields AND maprisma_ui's `maprisma_core_kit` `version: ^X.Y.Z` in lockstep; CHANGELOG stub; annotated tag (no push); dry run by default;
   - rewrites consumers to `tag_pattern: v{{version}}` + `version: ^X.Y.Z`; exact pinning (`--exact`) emits `version: X.Y.Z` (never `ref: <sha>`, which fails to resolve once maprisma_ui uses tag_pattern — verified);
   - parses the git block order-independently (maprisma's pubspec has `path:` before `ref:`); skips `dist/`, `.flutter-previews/`, `build/`, `.dart_tool/`.
5. Update template/pubspec.yaml.example, README and the `maprisma` skill's pinning instructions.
6. Verify tag_pattern against a local `file://` mirror before tagging; then tag + push v0.5.0 and move price-watch first (pub get, analyze, tests, build), then the rest. pubspec.lock keeps the resolved SHA, so builds stay reproducible.

## Step B — maprisma_core_kit (v0.5.1): errors, process, clock, test library
- `errors.dart`: `class MaprismaError implements Exception {code, message, cause, details}` for NEW code; existing `ServiceError extends StateError` (4 copies, field `reason`) stays as is — it may `implements MaprismaErrorLike` (an interface with `code` + `userMessage`) so `describeError` understands it without changing its type or fields. `describeError(Object e, {required MessageFormatter fmt})` covers FileSystemException, OSError/ProcessException, FetchError, TimeoutException, FormatException, MaprismaErrorLike; its texts come from the kit's 8-language catalog (like UpdateStrings). Replaces the 11 `_why(Object|FileSystemException)` copies over time (not the 3 unrelated `_why`s). No mandatory Result type.
- `process.dart`: `abstract interface class ProcessRunner { Future<RunOutput> run(List<String> argv, {Duration? timeout, int? maxBytes, String? stdin, Map<String,String>? environment, bool includeParentEnvironment = true}); }` with `RunOutput {exitCode, stdout, stderr}` kept separate. Default `BoundedProcessRunner` = new Process.start helper with separately bounded stdout/stderr, optional stdin, includeParentEnvironment — NOT a wrapper over runBounded (which closes stdin and merges streams). The kit's three hooks gain an optional `processRunner` (old params stay, deprecated); WindowPlaceKeeper uses the socket only when `run == null && processRunner == null`.
- `clock.dart`: `typedef Clock = DateTime Function()`; used only where wall-clock time is the subject (voice_input cache TTL, update_widgets). Lock-wait timeouts move to Stopwatch; unique temp suffixes keep their own source (no Clock).
- `testing.dart` (separate import, not in the main barrel): FakeFetcher, FakeProcessRunner (scripted by argv, records calls), FakeVoiceBinary (the 138-line PATH fake copied 5×), FixedClock, TempHome.

## Step C — maprisma_ui (v0.5.1): actions (double-click guard)
- `AsyncAction`: busy `ValueListenable<bool>`; `run(fn)` ignores re-entry, resets in `finally`, reports errors via `describeError` to an `onError` callback; tracks disposal (no notify/callback after dispose) and offers `mounted`-style check for callers.
- No single button widget: `AsyncActionBuilder(action, builder: (context, busy, run) => …)` so each call site keeps its own FilledButton / tonal / TextButton / TextButton.icon look; `guarded(fn)` for plain callbacks.
- First users = the 5 known bugs: dev-monitor protocol session Start/Log (lib/protocol_page.dart:481, double click → two sessions), dev-monitor Finish (lib/app.dart:570, no guard/catch, no mounted check before reload), launcher icon reset (lib/icon_page.dart:174), launcher ask_page hide/install-review (lib/ask_page.dart:97, 1154), settings shortcuts `_mutate` (busy stuck on non-ServiceError; shortcuts_page.dart:266). Other busy flags only where touched anyway.

## Step D — maprisma_ui (v0.5.1): error handlers + log + F12
- `installMaprismaErrorHandlers({required String appId})`: sets FlutterError.onError (keeps presenting in debug) and PlatformDispatcher.instance.onError (returns true); NO runZonedGuarded (avoids the zone-mismatch with apps' pre-runApp setup). Called right after ensureInitialized in each main.dart; nothing else in main moves.
- Error log: `$XDG_STATE_HOME/<appId>/errors.log` written through the kit's PrivateFolder (0700 dir, 0600 file, O_NOFOLLOW, owner check, xdgStateHome fallback), size-bounded (rotate at 256 KB, one .1 file), re-entrancy guard (an error while logging is dropped). Content: time, error type, message and stack — messages may contain paths/URLs, so the file is private and never uploaded or shown elsewhere.
- `F12Screenshots` + `ScreenshotNoteDialog` from the identical chords/mail/price-watch copies (Esc keeps the text via PopScope(canPop:false) — their current behaviour); the 7 strings come from an 8-language kit catalog. Other apps adopt only if identical on screen; narrator/VT keep theirs (Esc discards) until step F decides.

## Step G — Linux runners (v0.5.1): shared headers + check
- Kit `runner/desktop_session.h` (already byte-identical in 10 apps) and `runner/maprisma_window.h` with all helpers `static inline` (unused ones don't trip -Wall -Werror): size_monitor, resize_clamped(min_w, min_h), window_geometry using all 5 GDK tiled flags (radio/chords behaviour; fixes saving half-screen tiled sizes as user size in the 8 one-flag apps — a deliberate bug fix, check on KDE + COSMIC), set_header_colors (3-arg form, only for the 4 apps that call it).
- narrator/VT keep their own runner (different set_header_colors keeping see_through).
- Apps copy the headers; `tools/check-runner.py` in the kit verifies byte-identical copies.

## Step E — window events + window shell (v0.6.0, after a pilot)
- `AppWindowEvents` on WindowChannel: fire-and-forget streams (open, shown, hidden, focus, blur, closing, dragMotion/dragLeave/drop) PLUS request callbacks that return values / await (`onBusy → bool`, `onCloseRequest → Future<void>` with close() fallback when unset, `onQuitRequest`) PLUS `onOther(MethodCall)` for app-specific methods (mail `check`, radio `control`, …). Never swallows unknown methods.
- Window shell as small composable controllers instead of one mixin: `WindowSizeController` (size keeper + metrics + flush), `WindowPlaceController` (Hyprland place keeper + lifecycle), `LookRefresher` (relook timer with cooling + WindowStyleWatcher), `TitlebarSync` (bool or full colours), `UpdaterStarter` (explicit `startUpdater` flag, default false in tests). Each app picks what it uses; settings access through callbacks (sync Settings, async backend.call, AppUiPrefs all fit); key names passed in (theme uses 'size').
- Pilot price-watch via pubspec_overrides, then chords, mail, radio (structurally matching). Others later and only where it fits. `FakeWindowChannel` in `maprisma_ui/testing.dart`.
- Excluded: launcher (raw channel + dock), maprisma (window_manager), dev-monitor (no WindowChannel/keepers).

## Step F — narrator + video-translator (with v0.6.0)
Adapter work, not file deletion: their DesktopLook/DesktopLookWatcher typed API, `replaceFileAtomically`, and their own runner protocol (screen, resize Map, resized, accentChanged) stay or get thin adapters over the kit (kit desktopLook map, atomicPrivateWrite, WindowPlaceKeeper). Only swap what is behaviour-identical; Esc behaviour of their note dialog unchanged. This is phase 2 step 4 for these two.

## Out of scope / later
- ask_ai.dart: copied into 8 repos (chords, launcher, mail, narrator, price-watch, radio, settings, theme; 1,055–2,273 lines, drifted) — own plan after this.
- Skin code (phase 2 step 2), multi-window + Impeller (watch only).

## Rollout
1. v0.5.0 (A): kit branch, tests, agy CLEAN, file:// mirror check, tag + push, consumers bump in one wave (pubspec + sdk only; pub get, analyze 0 issues, affected tests, build). No app release yet.
2. v0.5.1 (B+C+D+G): kit branch, tests, agy CLEAN, tag + push; consumer wave: fakes (test-only), the 5 double-click fixes, error handlers + log, F12 (3 identical apps), runner headers. agy per wave until CLEAN. Then one release per app, install, KDE live check; runner header change (tiling flags) also checked on COSMIC; Hyprland check of price-watch + one header-colour app (radio or chords) before the public releases (needs Uwe in a Hyprland session — releases of the runner-header apps wait for it).
3. v0.6.0 (E+F): pilot price-watch, then chords/mail/radio, narrator/VT; release only after KDE + COSMIC + Hyprland live checks.

## Round-2 amendments (these override the steps above where they differ)
1. describeError: `describeError(Object e, {String language = 'en', MessageFormatter? fmt})` — texts from a pure-Dart 8-language catalog inside maprisma_core_kit (like UpdateStrings, keyed by language code); `fmt` only optional override. AsyncAction.onError receives `(Object error, String message)`, so settings can keep its own `failure(ServiceError)` wording and dev-monitor (English only) passes nothing.
2. RunOutput: `{int? exitCode, String stdout, String stderr, bool timedOut, bool truncated, Object? startError}`; never throws for start failure/timeout/overflow (returns with exitCode null + flag); callers that accept codes {0,1} (compat pacman probe) keep treating null as unknown. With an injected processRunner, GtkFonts/HyprRounding skip their own PATH disk scan and call the runner directly. hyprlandSizeNotUsers is the 4th hook and gets the same optional runner.
3. Error log: Step B adds `PrivateFolder.append(name, bytes)` (O_WRONLY|O_CREAT|O_APPEND|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK + owner/regular/link-count check) and `PrivateFolder.rename(from, to)` (renameat inside the folder); the log folder calls restrictToOwner(). PlatformDispatcher.onError logs AND, in debug mode (kDebugMode), also prints the error and stack to stderr via debugPrint before returning true.
4. WindowChannel: add a non-final interface `WindowChannelApi` that WindowChannel implements; AppWindowEvents and the controllers accept WindowChannelApi; FakeWindowChannel (maprisma_ui/testing.dart) is a pure in-memory implementation depending only on flutter/services (no flutter_test in lib/).
5. AppWindowEvents quit-request: always replies `quit-now` after `await onQuitRequest?.call()`, also when unset (mail runner waits 30 s otherwise). `onOther` is `FutureOr<Object?> Function(MethodCall)`; unset → MissingPluginException as today.
6. Test fakes: kit's testing.dart ships only pure-Dart FakeVoice (no WidgetTester); each app keeps its 5-line local `settle(WidgetTester)` helper. ServiceError: only settings/theme/launcher copies implement MaprismaErrorLike; maprisma_core (no kit dependency) stays unchanged.
