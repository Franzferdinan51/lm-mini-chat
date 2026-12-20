# Risk Register

Scale: likelihood / impact = Low, Medium, High. Review at each milestone.

The client-only scope removes the classic on-device risks (model size on the phone, SoC fragmentation, thermal throttling from local inference, GGUF runtime churn). What remains is mostly about the server relationship.

| # | Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|---|
| 1 | **Server unreachable.** The LM Studio machine is asleep, off the LAN, or LM Link/Tailscale is down — the app can't chat at all. | High | Medium | Test-connection in Settings with plain-language status; clear in-chat error state with retry; multiple saved endpoints (Should) so home/travel paths are one tap apart; history and settings fully usable offline. |
| 2 | **LM Studio API drift.** LM Studio's OpenAI-compatible surface evolves; a server update could change model-list or load-endpoint behavior. | Medium | Medium | Depend only on the stable core (`/v1/models`, `/v1/chat/completions` streaming); the `/v1/models/load` call is optional and failure-tolerant; pin tested server versions in SETUP.md; interop test against a real LM Studio in the release checklist. |
| 3 | **Plain-HTTP exposure on LAN.** Users may run LM Studio without auth on a home network; prompts traverse the LAN in clear text. | Medium | Medium | One-time warning when an `http://` endpoint is saved; document LM Link / Tailscale (encrypted) as the recommended remote path; API key support for servers that use one; keys in platform secure storage only. |
| 4 | **Endpoint misuse.** A user can point the app at any URL; a malicious shared config could target LAN services. | Low | Medium | Endpoints are only ever user-entered, never bundled or fetched from remote config; the client only issues model-list GETs and chat-completions POSTs to the configured base path. |
| 5 | **Streaming over WAN feels slow.** LM Link / internet paths add latency; long time-to-first-token reads as a hang. | Medium | Low | Streaming renders token-by-token (perceived latency is TTFT); visible connecting/streaming states; stop button always available; tok/s stats (Should) set expectations honestly. |
| 6 | **Chat history loss.** History lives only on the phone; device loss or DB corruption loses it. | Low | Medium | Manual export (Markdown/JSON, Should) is the backup path; DB migrations tested in CI; on corruption at startup, offer export-or-reset rather than a silent wipe. |
| 7 | **App-store review friction.** A thin client for a user-configured server is a well-understood category, but reviewers may ask what the app does without a server. | Low | Medium | Store listing explains the LM Studio requirement up front; review notes include a demo endpoint story; the app ships with a functional offline surface (history, settings) so it never opens to a dead screen. |
| 8 | **Model licensing (server side).** Models are the server owner's responsibility, but the companion `tools/` pipeline could be used to convert/redistribute weights carelessly. | Low | Low | `tools/` README documents provenance/license checks; example catalog entries carry license fields; the app itself distributes no weights. |

## Explicitly out of scope (former risks, retired by the client-only decision)

- On-device model size / RAM ceilings, device fragmentation for inference, thermal throttling, GGUF/llama.cpp version churn, app-store rules on downloaded executable content. These return only if on-device inference is ever scheduled, at which point this register gets a new section.

## Review cadence

- Re-score at each roadmap milestone (see README).
- Risk 2 gets a standing check before every release: re-run the LM Studio interop pass on the current server version.
