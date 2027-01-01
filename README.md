# LM Mini Chat

Privacy-first mobile chat client for **LM Studio**. Connects to your LM Studio server — at home over LAN, or anywhere via LM Link / Tailscale — and gives you a clean, Atomic Chat-style chat experience on your phone. No account, no telemetry, no third-party cloud: the only server the app ever talks to is the one you point it at (plus the optional web-search provider you choose, if any).

- Platforms: Android, iOS
- Stack: Flutter (Dart) + LM Studio's OpenAI-compatible API (`/v1/chat/completions`, `/v1/models`)
- License: MIT

> **Scope note:** this app is a *client*. All inference runs in LM Studio on your machine. On-device inference is explicitly out of scope for now — see "Won't (for now)" below. The `InferenceEngine` interface leaves a clean seam for a future local engine.

## Features

- Streaming chat with stop-generation, reasoning (collapsible "Thinking" view), rich markdown bubbles (headings, tables, callouts, inline code, code blocks), and copy-to-clipboard for messages
- GenUI cards in chat: assistant replies can include fenced ```genui JSON blocks that render as native cards (stats, progress bars, lists, chips, callouts, key/value rows, tables, action buttons that prefill the composer). The system-prompt sheet has a one-tap "Add GenUI cards" button that inserts the schema for the model
- Model list pulled live from the server (`GET /v1/models`) — decision models (`d1-*`) and speculative drafters are hidden. Switch models from the model picker; load a model into memory with the download button and unload loaded models with the eject button where LM Studio's management API is available
- **DuckBot default prompt + saved prompt profiles**: new chats start with the clean built-in **DuckBot** system prompt. The system-prompt sheet can switch between saved profiles (create, edit, delete your own; DuckBot stays built-in) and still allows per-chat prompt edits
- **Image & video attachments**: attach up to 4 photos (photo library or camera) and one video to any message. Images are sent as OpenAI-compatible `image_url` parts (base64 data URLs). Videos are sampled into up to 8 evenly spaced native frames and sent as `image_url` parts with a short note — LM Studio and most OpenAI-compatible servers reject `video_url`, so this lets vision models actually watch the video; media is copied into app-private storage, previewed in the composer and your message bubble, and never uploaded anywhere except the server you configure. Saved attachments are re-resolved by filename when reopened if an app container move changed their absolute path, so older images keep reaching vision models. Sent attachments whose local file is missing now tell the model an image was attached but could not be sent, instead of silently dropping it. Model capability badges also read LM Studio's list-style capability names (`vision`, `tool_use`, `reasoning`). Raw local-model tool-call token markup (`<|start|>assistant to=mcp…`) is hidden while streaming, stripped if a reply is stopped mid-call or malformed, and cleaned from older saved replies when reopened. Native `+` button in the composer. Video limit: 500 MB / 10 minutes.
- **Edit & resend any user message** — pencil icon on your messages rewrites the question and regenerates from that point (later messages in the thread are replaced)
- **Web search tools** (Settings → Web search): Off, **SearXNG** (your own instance — enter its base URL and the app calls `{url}/search?format=json`), **Tavily** (API key) or **Brave Search** (API key). Results are injected as cited context before the model answers; the chosen provider is the only extra destination contacted
- **Regenerate reply** from the last assistant message (replaces the answer without duplicating your question; re-runs web search when enabled)
- **GenUI cards on by default** (Settings → Assistant tools): every chat gets the ```genui prompt so models can render interactive cards/dashboards; toggle off for plain Markdown
- **Time tool on by default** (Settings → Assistant tools): the device's current date/time is added to the system context so models answer "what time is it?" accurately; toggle off in Settings
- **First-run setup wizard + server auto-discovery**: fresh installs open a four-step wizard — welcome, find server, pick model, choose assistant. The find-server step scans this device (loopback/emulator) and the local Wi-Fi `/24` for LM Studio (`1234`) and Ollama (`11434`) endpoints, validates each with a read-only `GET /v1/models`, and lists reachable servers with model count and latency; manual URL entry (adds `http://` and `/v1` when missing) and an optional API key are right there. Settings → Server → **Discover server** runs the same scan, and **Setup wizard** replays onboarding any time. Existing installs skip the wizard automatically

- **Persistent memory (Hermes-inspired)** — two local stores, **Memory notes** (durable facts about projects/environment) and **User profile** (who you are), with Hermes-style character budgets (2200 / 1375 chars). They are injected into the system prompt for future chats, editable in Settings → Assistant tools → **Memory & user profile**, and off in incognito chats. The model can read/update them through the built-in `memory` tool (same approval prompt and Tool used card); `/remember`, `/user`, `/forget` and `/memory` work too
- **Local notebook & on-demand skills (My Marimo-inspired)** — plain Markdown daily notes (`notebook/notes/YYYY-MM-DD.md`), reminders (`notebook/REMINDERS.md`) and personal skills (`notebook/skills/<name>/SKILL.md`) stored on the phone. The model gets `jot_note`, `read_notes`, `list_notes`, `search_notes`, `load_skill`, `save_skill`, and `add_reminder` / `complete_reminder` / `snooze_reminder` / `remove_reminder` built-ins; `save_skill` lets Hermes-style workflows create or improve a reusable skill (existing skills are protected unless `overwrite=true`); only skill names and descriptions enter the prompt until `load_skill` loads the full instructions. Reminders support `@YYYY-MM-DD HH:MM` due times, appear in the system prompt, and trigger an in-app due alert while open. Edit everything in Settings → Assistant tools → **Notebook, reminders & skills** (or **Reminders**), which includes eight starter skills: daily-review, meeting-notes, morning-brief, weekly-review, research-brief, trip-planner, decision-log and study-plan. Off in incognito chats
- **Reflect & Save (My Marimo-inspired)** — tap the sparkle action on the last assistant reply to summarize the chat into today's daily note. The active model returns a compact JSON reflection when available; offline, slow, or malformed replies fall back to a deterministic local summary. A preview dialog lets you pick which proposed memory facts and user-profile cues to add before saving. Reflect is hidden in incognito chats
- **Standing goals (`/goal`)**: set a persistent goal for a conversation (`/goal ship the release notes`). After each clean reply a tiny local judge answers DONE or CONTINUE; on CONTINUE the model keeps working by itself for up to 6 auto turns. Pause, resume or clear it from the goal card above the composer or with `/goal pause|resume|clear`. Any real message, a new chat, or switching conversations resets the auto-turn count, so a confused model can never spin forever.
- **Context compaction (`/compact`)**: when a chat nears the history budget the model summarizes older turns into a durable summary that stays in the system prompt (newer messages always take precedence) instead of only dropping text. `/compact` runs it on demand, `/compact clear` removes it, and automatic compaction can be switched off in Settings → Assistant tools.
- **Subagent delegation (`delegate_task`)**: the model can hand a separable subtask to a fresh isolated generation that never sees this chat and has no tools, optionally on a different model id from the server; the report comes back as a normal tool result. Toggle under Settings → Assistant tools.
- **Scheduled routines**: Settings → Assistant tools → **Scheduled routines** runs repeating prompts while the app is open and saves each run to History as its own `Routine: <title>` conversation without switching the chat you are in.
- **Fallback servers**: if the active server fails before producing any text, the same model is retried on your other saved servers in order — never duplicating or interleaving a half-streamed reply. Toggle under Settings → Server.
- **Skill curator**: the Skills tab records how often and when each skill was loaded, and **Curator check** flags unused, stale or overlapping skills. It is advisory only — it never edits or deletes a skill.
- **Session loops (`/loop`)**: `/loop 5m <prompt>` runs a prompt on a fixed interval and `/loop <prompt>` is self-paced (1–15 min backoff until the reply ends with `LOOP_COMPLETE`); `/loop pause|resume|stop` controls the active loop, which shows a live loop card above the composer.
- **Mixture of Agents (`/moa`)**: save presets of 1–4 reference models plus an optional aggregator model; `/moa <prompt>` fans out once, or keep a preset active so every turn is synthesized from it. Manage presets from Settings → Assistant tools → **Mixture of Agents** or the MoA chip.
- **`@` context references**: type `@note:`, `@skill:`, `@url:` or `@chat:` in a message to pull in a local note, a saved skill, a fetched web page or a saved conversation for that request only (quoted values keep spaces, up to 8 references per message).
- **Visible task plan (`todo`)**: for multi-step work the model keeps a live checklist card above the composer (set / update / view / clear), so you can see what it plans and what it finished.
- **Skill self-management (`skill_manage`)**: the model can create, patch and delete local skills after a workflow works or after you correct it — write lessons, not logs.
- **Learning review (`/refine`)**: reviews the session for memory facts and skill updates, then proposes them in a banner you approve; optional nudges after tool-heavy work (Settings → Assistant tools → **Learning review nudges**).
- **Composer quick actions**: one-tap chips above the composer for MoA, Goal, Loop, `@note`, `@skill`, `@url`, `@chat` and Review. They stay out of the empty-state home screen so recent chats are never covered.
- **Local slash commands** — type `/help` in the composer: `/help`, `/new` (`/reset`), `/retry`, `/model [name]`, `/profile [name]` (alias `/personality`), `/usage` (approximate context size), `/memory`, `/remember <fact>`, `/forget <text>`, `/user <fact>`, `/goal`, `/compact`, `/loop` (alias `/heartbeat`), `/moa` and `/refine`. Commands run on-device and never touch the server or model
- **MCP server support — Connectors tab**: add hosted MCP servers over Streamable HTTP (GitHub, Hugging Face, Notion, Linear, Slack, Gmail, Jira/Confluence, Figma, Stripe, Sentry, Supabase, HubSpot, Asana, Canva, Box, or any custom URL) with an optional bearer token stored in the device keychain. The app initializes each server, discovers its tools, lists them in the chat composer context, and lets the model call them through a model-agnostic fenced ```mcp tool-call loop (tool rounds per reply are configurable in Settings → Assistant tools: 3, 10, 25 or Unlimited; default 10) so it works with local models that do not support server-side tool calling. When more than 24 connector tools are enabled, the prompt lists compact names and descriptions and the builtin `search_tools` bridge loads matching full schemas on demand, protecting the local context window. Official OAuth browser sign-in (MCP OAuth discovery, PKCE, dynamic client registration, refresh tokens) is supported for Notion, Linear, Jira/Confluence, Figma, Supabase and Hugging Face; GitHub, Slack, HubSpot, Asana, Box and Canva use a personal token or your own OAuth client ID (their servers do not support dynamic client registration).
- **Tool approval + visibility**: when a model asks to run an MCP tool, the app shows Allow once / Always allow / Deny before anything executes; per-tool enable/disable switches live in Connectors, and replies carry a collapsible “Tool used” card with the server, arguments, result and error. Approved tools are remembered per server/tool in secure storage
- **Chat organization + export**: pin chats, add a folder and tags, filter the History sheet by folder or tag, search the full history, regenerate from an earlier user message, and share/copy a chat as Markdown. The prompt library ships with coding, research and plant-check templates and supports adding your own
- **Document attachments**: pick PDF, DOCX or plain-text files and their extracted text is added to the next message (PDF via native PDFKit/read_pdf_text, DOCX via its XML text runs)
- **Model experience**: mark favorites and keep them first in the picker, see latency + model count from Test connection, see token estimates and message timestamps in the composer/reply footer, and jump back to the latest message
- **Privacy controls**: optional Face ID / fingerprint app lock, plus incognito chats that never write to history
- **Connectors & plugins from Settings**: Settings now has a dedicated **Connectors & plugins** section that opens the Connectors tab (with instant search and category filters) and the **Plugins · Hermes Market** catalog. Plugins are curated, pinned packages from the Hermes plugin catalog: installing one downloads its `plugin.json`, `mcp.json` and `SKILL.md` files from the reviewed GitHub commit, adds the on-demand skills to the notebook, and registers its remote connector with the normal per-tool approval flow. Removing a plugin deletes its record, installed skills, and connector. Only streamable-HTTP plugins are listed because the app doesn't run local stdio connectors. The catalog now carries **307 hosted MCP plugins** (all working streamable-HTTP entries from the Hermes plugin catalog, including AI SENSE, CCXT, Aave, Bitquery, QuantSet, TickerTiles, Trip.com, Wayfern, YouTube Transcripts, Datalyst, AthleteData, 990.tax and more), searchable by title, description, maintainer or category.
- **Connector config backup**: export and import connector endpoints/tool settings without exporting secrets
- **Built-in tools (shown as tool calls)**: the model can call `web_search` (when a search provider is configured), `fetch` (read a public URL), `current_time`, `calculator`, `search_chat_history`, `memory` (when persistent memory is on), `todo` (visible task plan), `delegate_task` (when subagent delegation is on), `search_tools` (connector schema lookup), plus `jot_note`, `read_notes`, `list_notes`, `search_notes`, `load_skill`, `save_skill`, `skill_manage`, `add_reminder`, `complete_reminder`, `snooze_reminder`, and `remove_reminder` (when Notebook & skills is on). They use the same approval prompt, per-tool switch, and collapsible “Tool used” card as MCP connectors. Web search is now model-invoked by default; turn off “Call web_search as a tool” in Settings → Web search to restore automatic pre-search
- **Resilient MCP tool-call parsing**: tool calls are recognized as fenced ```mcp/```json/```tool blocks (server/tool, name/arguments, top-level arguments), native `<|start|>assistant to=mcp|builtin|functions` tokens, named-tool forms, `<tool_call>`/`<|tool_call|>` tags, and `<atem:function_calls>` XML emitted by models like Muse Glimmer, with balanced-brace JSON parsing and XML parameter decoding; tool failures are fed back to the model so it can explain or recover, and repeated identical calls are stopped
- **Recent chats on the home screen**: the 5 most recent conversations are listed with one-tap reopen (plus the full History & search sheet)
- **Per-chat composer drafts**: unsent text follows each conversation while you switch chats or start a new one, and is cleared once a message is accepted
- **Reliable queued sends**: a message queued while a reply is streaming is put back in the queue if sending it is rejected (no active model or a save failure), so text is never silently dropped
- **Explainable server discovery**: loopback and LAN results are de-duplicated, and a local server no longer hides the LM Studio instance on your Wi-Fi network
- **Custom app icon**: a midnight aurora icon with a glowing chat bubble and sparkle (adaptive Android + iOS icon set)
- **Per-chat model memory**: reopening a conversation restores the model it was using when that model is still offered by the server
- **Rename a conversation** or **copy it as Markdown** from the History sheet
- Local chat history with full-text search, stored on the phone only
- Settings: setup wizard replay, local-network server discovery, validated endpoint URL, API key, generation defaults, web-search provider/keys, theme (system / light / dark), and test-connection feedback
- Endpoint + API key stored in the platform secure store (Android Keystore / iOS Keychain)
- Works with any OpenAI-compatible server (LM Studio incl. LM Link, LocalAI, self-hosted) — LM Studio is the primary target
- Colorful Material 3 UI: airy mint light mode and a midnight aurora dark mode with teal, violet and peach accents, gradient cards, bubbles, and a soft backdrop

## Architecture

```mermaid
flowchart TB
    subgraph UI["UI layer (Flutter)"]
        CHAT[Chat screen]
        MODELS[Models screen<br/>server model list]
        SETTINGS[Settings screen]
    end

    subgraph STATE["State layer (Riverpod)"]
        CHATCTRL[ChatController]
        MODELCTRL[ServerModelsController]
        SETTINGSCTRL[SettingsController]
    end

    subgraph SERVICES["Service layer"]
        ENGINE[InferenceEngine interface]
        REMOTE[RemoteEngine<br/>OpenAI-compatible HTTP/SSE]
        MODELSVC[ModelService<br/>/v1/models, test connection]
    end

    subgraph DATA["Data layer"]
        DB[(SQLite / drift<br/>local chat history)]
        SECURE[Secure storage<br/>endpoint + API key]
    end

    CHAT --> CHATCTRL
    MODELS --> MODELCTRL
    SETTINGS --> SETTINGSCTRL
    CHATCTRL --> ENGINE
    ENGINE --> REMOTE
    MODELCTRL --> MODELSVC
    REMOTE -.->|user-configured endpoint| EXT[LM Studio / LM Link / LocalAI]
    MODELSVC -.->|user-configured endpoint| EXT
    CHATCTRL --> DB
    SETTINGSCTRL --> SECURE
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full breakdown.

## Tech stack decision

**Chosen: Flutter client + OpenAI-compatible API (LM Studio).**

| Option | Pros | Cons |
|---|---|---|
| **Flutter client (chosen)** | One codebase for Android + iOS; the server does all heavy lifting, so the app stays tiny and fast on any phone; LM Studio's API is OpenAI-compatible, so one client also covers LocalAI and self-hosted servers; fastest path to a working app | Requires the LM Studio machine to be reachable (LAN, LM Link, or Tailscale); no offline inference |
| Fully native (Kotlin/Compose + Swift/SwiftUI) | Best per-platform polish; smallest binaries | Two codebases, two UIs, two bug surfaces; roughly doubles MVP time for zero inference benefit in a client app |
| Kotlin Multiplatform | Shared logic in Kotlin; native UIs | iOS UI still separate or Compose Multiplatform (less mature); smaller community pool than Flutter |
| React Native | Large ecosystem; fast UI iteration | JS bridge overhead on the token-streaming hot path; weaker background/networking story historically |
| On-device inference (llama.cpp / ONNX / TFLite / Core ML) | Works fully offline; no server needed | **Out of scope by product decision.** Model size, device fragmentation, thermals, and per-format conversion outweigh the benefit when a home LM Studio server already exists. Kept as future work behind the `InferenceEngine` seam. Desktop-side conversion tools for preparing models *for LM Studio* live in `tools/` |

## Feature priorities

**Must (MVP)**
- Streaming chat against a user-configured LM Studio endpoint, with stop-generation
- Server model list + switching from the phone
- Per-chat generation parameters (temperature, top-p, top-k, max tokens)
- Local chat history with search (on-phone only)
- Markdown + code rendering
- Test connection in Settings

**Should**
- Multiple saved endpoints (home LAN, LM Link, travel) with quick switching
- Token / speed stats per response (tok/s, TTFT) from server usage data
- Chat export (Markdown / JSON) via OS share sheet

**Could**
- Voice input (platform speech recognition)
- Prompt template library

**Won't (for now)**
- **On-device inference** — future work, behind the existing engine interface
- Accounts, sync, or any first-party cloud
- Telemetry / analytics of any kind
- In-app model conversion — conversion stays a desktop-side tool for preparing models for LM Studio; see `tools/`

## MVP roadmap

| Weeks | Milestone |
|---|---|
| 1 | Project skeleton, CI (GitHub Actions + Fastlane), endpoint settings + test connection |
| 2–3 | RemoteEngine: streaming chat completions over SSE; chat UI with markdown, code blocks, stop |
| 4 | Server model list + switching; optional server-side load request |
| 5 | System prompts + generation parameters per chat; drift chat DB with search |
| 6 | Multiple endpoints, export, polish |
| 7–8 | Device-matrix QA, store submission (Play / TestFlight → App Store) |

## Security & privacy principles

- **No telemetry.** No analytics, no crash reporting to third parties, no usage beacons. Ever.
- **Your server is the only server.** The app contacts only the endpoint you configure. Nothing is hardcoded; no first-party backend exists.
- **Keys in the keystore.** Endpoint API keys live in Android Keystore / iOS Keychain via secure storage — never in the database or plaintext prefs.
- **History stays on the phone.** Chats are stored locally in SQLite (drift) and never leave the device except as prompts you send to your own server.
- **Permission minimization.** Network access only; no contacts, location, or microphone unless a future opt-in feature needs it.

## Known MVP limitations

- Reasoning models: reasoning-content deltas are surfaced in a collapsible "Thinking" view above the reply (live while streaming, collapsed once content starts). Reasoning is stored with the message but is not sent back to the server in later turns.
- Semantic search needs an embedding model exposed by your server; without one the History search falls back to keyword matching.
- Voice dictation and read-aloud use the phone's platform speech and TTS services, so availability and voices vary by device.

## Development

```bash
flutter create --platforms=android,ios --org com.lmminichat .
flutter pub get
dart run build_runner build   # drift codegen
flutter run
```

Android release builds need **JDK 21** (the AGP 9.3 lint step crashes under JDK 17). Point `JAVA_HOME` at a JDK 21 install before building, and do not pass `--no-pub` to `flutter build apk --release`: Flutter skips regenerating the release plugin registrant when pub is disabled.

See [SETUP.md](SETUP.md) for details. Model conversion/quantization tools for preparing GGUFs for LM Studio are in [tools/](tools/).

### Updating a phone without losing chat history

Chats live in the app's Documents directory (`lm_mini_chat.sqlite`). Commands
that uninstall the app first delete that database.

- **iOS:** install in place — do **not** use `flutter install` (it uninstalls
  the old app first, wiping all chats):
  ```bash
  flutter build ios --release
  xcrun devicectl device install app --device <UDID> build/ios/iphoneos/Runner.app
  ```
- **Android:** `adb install -r build/app/outputs/flutter-apk/app-debug.apk`
  updates in place and keeps app data.

## License

MIT.
