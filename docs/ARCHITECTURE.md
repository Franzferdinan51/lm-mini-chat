# Architecture

## Overview

LM Mini Chat is a single Flutter codebase that acts as a **client for LM Studio** (or any OpenAI-compatible server). All inference runs on the server; the phone renders chat, manages conversations, and stores history locally. There is no native inference code.

Design rules:

- UI never talks to the network or the database directly — controllers mediate everything.
- Inference sits behind one interface (`InferenceEngine`). Today it has exactly one implementation, `RemoteEngine`; a future on-device engine can slot in behind the same seam without touching chat code.
- No network call exists that the user did not configure. The only destination is the endpoint in Settings.

## Layers

### UI layer (Flutter widgets)

- `ChatScreen` — message list, composer, streaming bubble, stop button, system-prompt field, history sheet, search.
- `ModelsScreen` — the server's model list, active-model selection, optional "ask server to load" action.
- `SettingsScreen` — endpoint URL, API key, generation defaults, theme, test connection.
- Widgets render controller state and forward intents; they hold no business logic.

### State layer (Riverpod)

- `ChatController` — owns the active conversation, streaming state, cancellation; persists messages as they complete (partials saved on stop/error).
- `ServerModelsController` — fetches the server model list, holds the active model id (persisted in secure storage), falls back to the first listed model if the stored one disappears.
- `SettingsController` — endpoint, API key, generation params, theme; secrets go to secure storage, never to the DB.
- The engine provider rebuilds only when endpoint or API key changes, so an in-flight stream is never torn down by unrelated settings edits.

### Service layer

- `InferenceEngine` (abstract) — `loadModel`, `generate` (token stream), `unload`, plus `ChatMessage` / `ChatRequest` / `GenerationParams` types.
- `RemoteEngine` — OpenAI-compatible HTTP client with SSE streaming. The reference implementation.
- `ModelService` — `GET /v1/models` (list + test-connection ping), guarded optional `POST /v1/models/load`.

### Data layer

- **Chat DB** — SQLite via drift. Tables: `conversations`, `messages`. Search via SQL `LIKE` today; FTS5 is a noted upgrade. History never leaves the device except as prompts sent to the user's own server.
- **Secure storage** — endpoint URL, API key, and active model id via flutter_secure_storage (Android Keystore / iOS Keychain).
- No model files exist on the device. Nothing to download, verify, or manage locally.

## RemoteEngine

- Speaks the OpenAI chat-completions API: `POST {baseUrl}/chat/completions` with `stream: true`, parsed as server-sent events (`data:` lines, `[DONE]` sentinel, in-band error objects surfaced as exceptions).
- Targets LM Studio first — LAN address, LM Link, or a Tailscale address the user enters. Also works with LocalAI and other compatible servers. Example base URL: `http://localhost:1234/v1` (desktop testing) or a LAN/VPN address.
- Optional bearer token from secure storage. Plain HTTP is acceptable for LAN endpoints (with a one-time warning in Settings); HTTPS preferred beyond the LAN.
- Model selection is just the `model` field of each request, re-asserted on every send — switching models is instant and costs nothing on the device. Where the server supports it, the Models screen can also ask it to load a model ahead of time (`POST /v1/models/load`, LM Studio); failure is non-fatal because the server JIT-loads on the first message.

## Data flow: one streamed message

```mermaid
sequenceDiagram
    participant U as User
    participant UI as ChatScreen
    participant C as ChatController
    participant DB as Chat DB (drift)
    participant R as RemoteEngine (SSE)
    participant S as LM Studio server

    U->>UI: Send message
    UI->>C: send(text)
    C->>DB: insert user message
    C->>DB: load conversation history + system prompt
    C->>R: generate(history, params, activeModel)
    R->>S: POST /v1/chat/completions (stream: true)
    loop per SSE chunk
        S-->>R: data: {delta content}
        R-->>C: token
        C-->>UI: append to streaming bubble
    end
    S-->>R: data: [DONE]
    R-->>C: stream complete
    C->>DB: insert assistant message
    UI->>U: Final rendered markdown
```

Notes:

- The assistant message is written to the DB on completion; on stop or error, the partial text is saved and flagged as interrupted. A crash mid-stream loses at most the in-flight response, never prior history.
- Stop button cancels the HTTP request, which closes the SSE connection; the server stops generating.

## Storage & privacy

- Chat history is local SQLite. OS cloud backup of the database is a user choice, not a silent default to enable.
- The app holds no model weights, no accounts, and no analytics identifiers.
- The attack surface is deliberately small: one configured HTTPS/HTTP endpoint, one local DB, one secure-storage namespace.

## Future seam: on-device inference

Out of scope by product decision. If it ever lands, it implements `InferenceEngine` (a `LocalEngine`), the Models screen gains a local/server source toggle, and nothing in chat changes. The desktop-side tools in `tools/` exist to prepare and quantize GGUF models **for LM Studio**, not for the phone.
