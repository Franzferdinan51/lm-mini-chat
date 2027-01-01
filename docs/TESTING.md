# Testing Plan

## Targets

The app is a thin client — inference performance is the server's. Budgets cover the app itself, verified on the mid-range tier of the device matrix (not the flagship):

| Metric | Budget |
|---|---|
| Cold start to interactive chat | < 3 s |
| App memory during streaming | < 200 MB |
| Time to first rendered token after server first byte | < 100 ms (UI-side) |
| Model list fetch + render (LAN) | < 1 s |
| Battery drain, 1 h of active chatting | < 5 % |

## Unit tests (Dart, `flutter test`)

- Generation-parameter validation and clamping.
- Prompt assembly: history truncation, system-prompt placement.
- **SSE parser** (the critical unit): chunk boundaries split mid-line, `[DONE]` sentinel, in-band error payloads, malformed lines, UTF-8 split across chunks.
- Model-list parsing: `/v1/models` response shapes, missing/extra fields, empty list.
- DB layer: drift queries against in-memory SQLite — message ordering, search, conversation CRUD, migration tests per schema version.
- Chat controller against a fake engine emitting scripted token sequences (streaming, stop mid-stream, error mid-stream, partial-save behavior).

## Test suite structure

The `test/` directory holds 622 unit and widget tests:

- `test/services/` — `inference_engine_test.dart`, `model_service_test.dart`, `remote_engine_test.dart`, `prompt_library_test.dart`, `system_profiles_test.dart`, `mcp_tools_test.dart`
- `test/data/` — `chat_db_test.dart`, including schema migration tests (v1 → v3)
- `test/state/` — `providers_test.dart` (model list refresh/filtering, loaded instances, unload)
- `test/features/` — `chat_controller_test.dart` (controller) and widget tests for the chat, models, and settings screens
- `test/theme/` — `app_theme_test.dart` (light/dark themes, AppBackdrop gradient)
- `test/widgets/` — `genui_block_test.dart` (GenUI card renderer), `rich_message_test.dart` (GenUI fence splitting + markdown/GenUI rendering), `memory_sheet_test.dart` (persistent memory editor), `reflection_dialog_test.dart` (reflection preview and selection)
- `test/services/` also covers tool-call parser shapes, saved prompt profiles, persistent memory (add/patch/remove, budgets, prompt injection, reload), local notebook reminders and reflection parsing, Hermes Market plugin installs (pinned manifest/skill downloads, rollback on failure, stdio rejection, uninstall), and server discovery (loopback + LAN sweep, auth-required servers, private `/24` sweep, URL normalization)
- `test/features/` also covers the Plugins screen (search, install confirmation, connector registration, removal) and Settings links into Connectors and the Hermes Market plugin catalog. `test/services/plugin_market_test.dart` checks catalog pins, unique ids, skill paths and coverage.
- `test/features/onboarding_test.dart` covers the four-step setup wizard, manual URL entry, multi-result selection, skip, replay close, and a short landscape viewport; `settings_discovery_test.dart` covers the Settings discovery sheet and wizard replay
- `test/state/` — `mcp_provider_test.dart`, `onboarding_flag_test.dart` (fresh-install flag, mid-wizard restart, existing-install migration, completion and load-race persistence)
- `test/utils/` — `time_format_test.dart`
- Hermes-inspired agent features: `test/services/loop_service_test.dart` (loop cadence, LOOP_COMPLETE detection, reply digests), `test/services/moa_service_test.dart` (Mixture of Agents presets and synthesis), `test/services/context_reference_service_test.dart` (`@note:`/`@skill:`/`@url:`/`@chat:` parsing and resolution), `test/features/chat/agent_batch1_test.dart` and `agent_batch2_test.dart` (standing goals, compaction, `delegate_task`, routine runs, fallback only before first content, skill curator, `todo` plan tool, learning review), `test/widgets/agent_batch1_widgets_test.dart`, `agent_cards_test.dart` (goal/loop/plan cards, quick actions, routine sheet, curator dialog)
- `test/widget_test.dart` — app-shell widget test

```bash
flutter test
flutter analyze
```

## Widget tests

- Chat screen: streaming bubble appends tokens, stop button cancels, markdown/code rendering.
- Models screen: list states (loading / loaded / server unreachable / empty), active-model selection, load-request failure messaging.
- Settings: endpoint form validation, test-connection result states.
- Golden tests for light/dark themes on the main screens.

## Integration tests (`integration_test/`)

Run against a **real LM Studio** on the LAN (a pinned version, per SETUP.md), plus a stub server for error paths:

- **Chat flow**: send → streamed reply renders incrementally → message persisted → history survives app restart.
- **Model switching**: list models → switch active model → next request carries the new `model` id → optional load-request path (supported and unsupported server responses).
- **Error paths**: server off, wrong port, auth failure (bad API key), server killed mid-stream — each surfaces a plain-language error and preserves the partial reply.
- **Persistence**: force-quit mid-stream → history intact, partial message flagged interrupted.
- **Endpoint change**: edit endpoint mid-session → engine rebuilds, no leaked streams to the old server.

## Profiling

Per release candidate, on the mid-range devices:

- **Streaming smoothness**: long reply (2k tokens) over LAN and over a throttled (WAN-like) profile; frame drops during markdown re-render are the metric that matters.
- **Memory**: Android Studio Profiler / Xcode Instruments over a 50-turn conversation; watch history-list growth, not KV cache (that's the server's problem now).
- **Cold start**: 10 launches after force-stop, median reported; regression gate at 3 s.
- **Network behavior**: airplane-mode toggle mid-stream, Wi-Fi → cellular handover, server sleep/wake.

## Device matrix

| Tier | Device class | OS | Purpose |
|---|---|---|---|
| Low | Snapdragon 695, 6 GB RAM (Pixel 6a-class / Galaxy A-series) | Android 13–15 | Primary budget target; all perf gates |
| Mid | A14 Bionic (iPhone 12) | iOS 17–18 | iOS budget target |
| High | Recent flagship (Snapdragon 8-series, A17+) | latest | Regression ceiling |
| Emulator | Pixel API 34 image, iOS Simulator | — | CI smoke tests only, no perf sign-off |

## CI / CD

**GitHub Actions**

- On PR: `flutter analyze`, unit + widget tests, Android debug build, iOS build (no code signing) on a macOS runner.
- Nightly: integration tests against a containerized OpenAI-compatible stub server; the real-LM-Studio pass is a manual release gate (it needs a desktop machine).

**Fastlane**

- `beta` lane: build AAB → Play Console internal track; build IPA → TestFlight.
- `release` lane: production tracks, changelogs from git log, screenshots checked in under `fastlane/metadata`.
- Versioning: build number = CI run number; marketing version manual in `pubspec.yaml`.

## Manual QA checklist (per release)

- Fresh install → enter endpoint → test connection → chat.
- Switch models mid-conversation; confirm the server actually serves the new model.
- Rotate, background/foreground during streaming.
- Kill the server mid-stream → error is clear, partial reply saved.
- LM Link path: connect from outside the home network.
- Accessibility pass: TalkBack / VoiceOver over chat and model list; dynamic type at largest size.
