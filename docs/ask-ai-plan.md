# Ask AI Deduplication Plan (`maprisma-kit` v0.8.0)

> [!NOTE]
> Grounded in a line-by-line inventory of all 8 consumer repos (`chords`, `launcher`, `mail`, `narrator`, `price-watch`, `radio`, `settings`, `theme`) plus `maprisma-kit` v0.7.0.

## 1. Diagnosis: What Is Actually Duplicated vs. App-Specific

### Already shared in `maprisma_core_kit` ([ai.dart](file:///mnt/Data/Projects/maprisma-kit/packages/maprisma_core_kit/lib/ai.dart))
- `helpers_catalog.dart` / `helpers_shipped.g.dart` — shipped CLI agent catalog
- `shared_ai.dart` — `$XDG_CONFIG_HOME/maprisma-ai/settings.json` reader/writer
- `voice_input.dart` — plain-Dart `maprisma-voice` client

### Duplicated & drifted (~12,500 lines across 8 repos)

| Family | Repo | Core runner | Settings wrapper | Overlap / Drift |
|---|---|---:|---:|---|
| **Family 1** (`AskRunner`) | `maprisma-mail` (PRIVATE) | [ask_ai.dart](file:///mnt/Data/Projects/maprisma-mail/packages/maprisma_mail_core/lib/src/ai/ask_ai.dart) (1,113 L) | — | **95–98% identical** to `price-watch` & `theme`; strict `destination` / forwarding warning (`local: false`) |
| **Family 1** | `maprisma-theme` | [ask_ai.dart](file:///mnt/Data/Projects/maprisma-theme/packages/maprisma_theme_core/lib/src/ask_ai.dart) (1,091 L) | [shared_ai.dart](file:///mnt/Data/Projects/maprisma-theme/packages/maprisma_theme_core/lib/src/shared_ai.dart) (108 L) | **98% identical** to `mail` (`+18/-40` lines) |
| **Family 1** | `maprisma-price-watch` | [ask_ai.dart](file:///mnt/Data/Projects/maprisma-price-watch/packages/maprisma_price_watch_core/lib/src/ai/ask_ai.dart) (1,079 L) | — | **95% identical** to `mail` (`+34/-68` lines) — cleanest **pilot** |
| **Family 1** | `maprisma-settings` | [ask_ai.dart](file:///mnt/Data/Projects/maprisma-settings/packages/maprisma_manager_core/lib/src/ai/ask_ai.dart) (1,434 L) | [shared_helper.dart](file:///mnt/Data/Projects/maprisma-settings/packages/maprisma_manager_core/lib/src/ai/shared_helper.dart) (163 L) | **81% identical** to trio; evolved `DirectLocalServer` (`llama-server` / LM Studio / Ollama / agents unified order) |
| **Family 1** | `maprisma-chords` | [ask_ai.dart](file:///mnt/Data/Projects/maprisma-chords/packages/maprisma_chords_core/lib/src/ai/ask_ai.dart) (1,305 L) | [ai_settings.dart](file:///mnt/Data/Projects/maprisma-chords/packages/maprisma_chords_core/lib/src/ai/ai_settings.dart) (111 L) | **60% identical**; evolved `AskSession` (cancel), typed errors (`HelperUnavailable`, `HelperNotLocal`, `HelperChanged`), Ollama cloud-model filter |
| **Family 1** | `maprisma-launcher` | [ask_ai.dart](file:///mnt/Data/Projects/maprisma-launcher/packages/maprisma_launcher_core/lib/src/ask_ai.dart) (1,055 L) | — | Older unhardened runner (~500 L, lacks bwrap jail, `prlimit`, netlink `sock_diag`) mixed with ~550 L of Launcher prompts |
| **Family 2** (`System*AskRunner`) | `maprisma-narrator` | [ask_ai.dart](file:///mnt/Data/Projects/maprisma-narrator/settings/lib/ask_ai.dart) (2,097 L) | [ai_settings.dart](file:///mnt/Data/Projects/maprisma-narrator/settings/lib/ai_settings.dart) (318 L) | **~1,312 lines shared** with `radio` (CLI helper specs, hardened argv, `_AskToken`, local LLM server probing/chat) + ~785 L Narrator prompts/actions |
| **Family 2** | `maprisma-radio` | [ask_ai.dart](file:///mnt/Data/Projects/maprisma-radio/packages/maprisma_radio_core/lib/src/ask_ai.dart) (2,273 L) | [ai_settings.dart](file:///mnt/Data/Projects/maprisma-radio/packages/maprisma_radio_core/lib/src/ai_settings.dart) (320 L) | Same ~1,312 L runner + `radioHelperSealed` / `radioHelperTakesSchema` + ~960 L Radio prompts/actions |

### Explicitly **Out of Scope** (stay app-local)
- **Ask AI Flutter UI pages** (`ask_page.dart`, `ask_ai_view.dart`, `ask_ai_page.dart`, `ai_page.dart`): pairwise similarity is only **10–25%** — every app has domain-specific cards, reviews, and previews. Do **not** merge them into one generic page.
- **Domain prompts, JSON schemas, response parsers, and rule tables**: `ask_ai_rules.dart` (Launcher vs. Settings is only 5% similar), `mail_rules.dart`, `programme_rules.dart`, `theme/rules.dart`, `ask_routes.dart`, `buildNarratorAiPrompt`, `buildRadioAiPrompt`, Launcher's prompt builders.
- **`maprisma` main app** ([feature_ask_ai.dart](file:///mnt/Data/Projects/maprisma/packages/maprisma_core/lib/src/feature_ask_ai.dart), [local_llm.dart](file:///mnt/Data/Projects/maprisma/packages/maprisma_core/lib/src/local_llm.dart)): `maprisma_core` has no `maprisma_core_kit` dependency and runs a separate multi-adapter engine; leave untouched in v0.8.0.

---

## 2. Target Architecture in `maprisma_core_kit` v0.8.0

Split the shared engine into 5 small, focused, pure-Dart modules under `packages/maprisma_core_kit/lib/src/ai/` (exported from `package:maprisma_core_kit/ai.dart`) plus test fakes in `package:maprisma_core_kit/testing.dart`:

```mermaid
flowchart TD
    A["ask_runner.dart<br/>AskRunner, AskSession, AskError hierarchy,<br/>bwrap jail, prlimit, setsid, direct HTTP chat"] --> B["ask_helpers.dart<br/>Helper registry, ownHelpers + catalogEnv,<br/>withWebTools, AiSettings, resolveHelper"]
    A --> C["local_servers.dart<br/>DirectLocalServer, Ollama cloud filter,<br/>pi/Hermes loopback config, localJson, unload"]
    C --> D["netlink_sock_diag.dart<br/>Linux sock_diag FFI: portIsTrusted, portOpen"]
    B --> E["Existing kit ai.dart<br/>helpers_catalog, shared_ai"]
    A --> F["Existing kit process.dart & files.dart<br/>ProcessRunner, PrivateFolder, chmodPath"]
```

### Module breakdown

1. **`netlink_sock_diag.dart`** (~110 lines)
   - Single audited Linux `AF_NETLINK` / `SOCK_DIAG_BY_FAMILY` FFI implementation (`portIsTrusted(int port, {int? uid})`, `portOpen(String host, int port)`).
   - Replaces 5 verbatim `dart:ffi` copies (`mail`, `price-watch`, `theme`, `settings`, `chords`) and adds trust verification to `launcher`, `narrator`, and `radio`.

2. **`local_servers.dart`** (~350 lines)
   - Unifies `settings`'s `DirectLocalServer` (`llama-server` / LM Studio), `chords`'s Ollama cloud-model filter (`ollamaCloudName`, `ollamaRemoteEntry`, `ollamaShowIsLocal`), `pi`/`hermes` loopback config parsing, and `narrator`/`radio`'s `DetectedLocalLlmServer` probing.
   - Single `localJson(...)` helper (strictly loopback + `portIsTrusted`, bounded response size, no redirects) and optional unload-after-ask for Ollama.
   - Single canonical `automaticHelperOrder`: `llama:` / `lmstudio:` → `ollama:` → CLI agents.

3. **`ask_helpers.dart`** (~280 lines)
   - Canonical `Helper` record + `ownHelpers` (Claude Code, Codex, pi, Hermes, Antigravity) + `helpersFrom(HelpersCatalog)` + `catalogEnv` + `withWebTools` / `canSearchWeb` + `helperEnv` + `realBinary`.
   - `helperStates(...)` returning unified readiness, `local`, `model_server`, `sealed`, `takes_schema`, `destination`, and `verified` metadata.
   - `AskPolicy` options so per-app contracts stay exact:
     - **Mail**: `neverClaimLocal: true` (keeps `local: false` + explicit `destination` & forwarding warning).
     - **Chords**: `localOnly` enforcement (throws `HelperNotLocal` on Ollama `:cloud` / remote models) + `HelperChanged` detection.
     - **Radio / Narrator**: `sealed` / `takesSchema` metadata and local model-name validation (`isValidLocalChatModel`).
   - Shared 3-state `AiSettings` (`ai_enabled`: `null` auto / `true` / `false`, `ai_helper`, `ai_token_hint`) + `resolveHelper(...)` (an explicit chosen helper that is unavailable is **always an error**, never silently replaced by another helper).

4. **`ask_runner.dart`** (~450 lines)
   - Typed `AskError` hierarchy (from Chords, compatible with `MaprismaErrorLike` so `describeError` works out of the box):
     - `AskError`
     - `HelperUnavailable extends AskError`
     - `HelperNotLocal extends HelperUnavailable`
     - `HelperChanged extends AskError`
   - `AskSession` cancellable handle (replaces both Chords' `AskSession` and Narrator/Radio's `_AskToken`).
   - Hardened CLI execution: `setsid` own process group, private `0700` work dir with `folderSize` (64 MiB) & `removeWork`, `prlimit --fsize` (256 MiB), bubblewrap jail (`jailArgv` with `jailTmpfs` 64 MiB for Codex), bounded stdout (256 KiB), timeout (240 s), and optional `jsonSchema` / web-tools argv toggle.
   - Direct local HTTP chat runner (OpenAI-compatible `/v1/chat/completions` for `llama-server`/LM Studio + Ollama `/api/chat`) so **Narrator** and **Radio** use the same runner and cancellation plumbing.
   - 8-language kit strings for all user-facing runner messages (`AskStrings`, keyed by language code, with optional `MessageFormatter` override — matching `UpdateStrings` and `describeError`).

5. **`testing.dart` additions** (~100 lines)
   - `FakeAskRunner` (scripted answers/errors/delays, records calls, supports cancellation) and `FakeLocalServerProbe` — lets apps drop duplicated `Fake*AskRunner` classes where appropriate.

---

## 3. Phased Rollout Plan

Each phase follows the repo rules: scoped tests + mutation checks on new code, review with Claude/agy until **CLEAN**, zero visible behaviour regressions.

| Phase | Target | Scope | Expected Line Delta |
|---|---|---|---:|
| **Phase 0** | `maprisma-kit` (`v0.8.0`) | Add the 5 modules + 8-language `AskStrings` + `FakeAskRunner`; unit tests (faked `ProcessRunner`, loopback `HttpServer`, mocked netlink — never real CLI agents); mutation-check; review CLEAN; tag & push `v0.8.0`. | **+1,300 L** in kit |
| **Phase 1 (Pilot)** | `maprisma-price-watch` | Bump kit to `^0.8.0`; replace `ask_ai.dart` (1,079 L) with a thin adapter (~40 L); verify all Price Watch Ask AI tests + live Hyprland smoke check; review CLEAN. | **−1,040 L** |
| **Phase 2 (Wave 1)** | `maprisma-theme`, `maprisma-mail` (PRIVATE), `maprisma-settings` | Replace the 3 closest Family-1 clones + `theme/shared_ai.dart` & `settings/shared_helper.dart`. Verify Mail's strict `destination`/privacy tests and Settings' `DirectLocalServer` ordering tests. Review CLEAN. | **−3,600 L** |
| **Phase 3 (Wave 2)** | `maprisma-chords`, `maprisma-launcher` | Chords drops its 1,305 L `ask_ai.dart` + `ai_settings.dart` (keeping its cloud-model & typed-error tests against the kit). Launcher extracts its ~550 L of prompts into `ask_prompts.dart` and drops its older ~500 L runner (**upgrading Launcher to bwrap + `prlimit` + netlink `sock_diag`**). Review CLEAN. | **−1,850 L** |
| **Phase 4 (Wave 3)** | `maprisma-narrator`, `maprisma-radio` | Keep domain prompts, action models, and response parsers (~780 L in Narrator, ~960 L in Radio); replace the ~1,312 L duplicated CLI/local-LLM runners and ~320 L `ai_settings.dart` files with thin adapters over `maprisma_core_kit`. Review CLEAN. | **−3,100 L** |
| **Total** | **1 kit + 8 apps** | **Net ~8,300 lines of duplicated security-critical code eliminated** across the 8 apps. | **−8,290 L net** |

---

## 4. Risks & Verification Gates

> [!IMPORTANT]
> Because `ask_ai.dart` is a security boundary (sandboxing external CLI agents and checking local LLM port ownership), every wave must verify these invariants:

1. **Mail privacy invariant**: `maprisma-mail` must keep `local: false` for all helpers and always surface `destination` + forwarding warning before sending mail text.
2. **Chords local-only invariant**: Ollama `:cloud` / `remote_host` models must keep raising `HelperNotLocal` when local-only is active; mid-session helper swaps must raise `HelperChanged`.
3. **No silent helper fallback**: when `maprisma-ai/settings.json` or an app's `ai_helper` names an explicit helper that isn't ready, `resolveHelper()` must return an unavailable error — never silently switch to another agent.
4. **Launcher hardening check**: confirm Codex runs cleanly inside bubblewrap and `claude`/`pi`/`hermes` work with the stricter `helperEnv` allowlist (no accidental missing env vars for Launcher's web-discovery flow).
5. **Narrator & Radio parity**: preserve `radioHelperSealed`, `radioHelperTakesSchema`, `isValidLocalChatModel`, and live cancellation (`AskSession`) behaviour with existing widget & runner tests.
6. **Desktop matrix**: pure-Dart unit/integration tests use fake `ProcessRunner` + isolated `XDG_CONFIG_HOME` + local loopback `HttpServer`; no real CLI agents or GNOME stand-ins; quick live smoke check on Hyprland (and KDE/COSMIC before cutting public releases).

## 5. Recommended Starting Point

1. Save a copy of this plan to [docs/ask-ai-plan.md](file:///mnt/Data/Projects/maprisma-kit/docs/ask-ai-plan.md) if you want it tracked in the kit repo.
2. Start **Phase 0** (`maprisma-kit` v0.8.0) on a branch, followed immediately by **Phase 1** (`maprisma-price-watch` pilot via `pubspec_overrides.yaml`) before tagging `v0.8.0` — the same pilot pattern that worked cleanly for `v0.6.0`.
