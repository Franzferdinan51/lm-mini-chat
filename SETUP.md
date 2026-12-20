# LM Mini Chat — Setup

Privacy-first chat app (Android + iOS) that is a pure client for the user's
own LM Studio server — or any OpenAI-compatible endpoint (LM Studio via
LM Link, LocalAI). Chat history lives only on the phone; prompts go only to
the server the user configures. No telemetry, no cloud account, no analytics.

## 1. Hydrate the platform folders

This repo ships only the Dart code and config. Generate the native shells once:

```bash
cd lm-mini-chat
flutter create --platforms=android,ios --org com.lmminichat .
```

This creates `android/` and `ios/` with application id / bundle id
`com.lmminichat.app`. It will not overwrite the existing `lib/` code.

## 2. Install dependencies & generate code

```bash
flutter pub get
dart run build_runner build --delete-conflicting-outputs   # drift codegen
```

Re-run the build_runner command whenever `lib/data/chat_db.dart` changes.

## 3. Run

```bash
flutter run
flutter run --release            # perf testing on a real device
```

The app talks to the endpoint configured in Settings, defaulting to the
placeholder `http://localhost:1234/v1`. Point it at your LM Studio server
(LM Link URL, or your computer's LAN address on a physical phone — entered by
you in Settings; nothing is hard-coded). Use the **Test connection** button
on the Settings screen to verify reachability, then pick a model in the
Models tab.

## 4. Architecture in one paragraph

- `lib/services/inference_engine.dart` — the `InferenceEngine` abstraction:
  `loadModel`, streaming `generate`, `unload`.
- `lib/services/remote_engine.dart` — the engine: an OpenAI-compatible
  `/v1/chat/completions` client with SSE streaming.
- `lib/services/model_service.dart` — server model browser: lists
  `GET /v1/models`, tracks the user's active model, and can ask the server
  to load a model via `POST /v1/models/load` where the server supports it.
  There are no model downloads and no local model files — models live on
  the server.
- `lib/data/chat_db.dart` — drift (SQLite) store for conversations/messages,
  kept entirely on the phone.
- `lib/features/` — Chat, Models, Settings screens (Riverpod).

## 5. On-device inference: out of scope

Running models on the phone itself is **future work, not part of this
project**. The app is deliberately a thin client: all inference happens on
the user's LM Studio / LocalAI server. If on-device support is ever added,
it should slot in as a second `InferenceEngine` implementation behind the
existing abstraction, with no UI changes.

## 6. Tests

```bash
flutter test
flutter analyze
```
