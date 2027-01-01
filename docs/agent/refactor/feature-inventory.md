# ocoreai refactor baseline — feature inventory

This is a source inventory, not a claim that every surface has passed a live test. The baseline parent
was `5985e2f3`; the channel-shift toast fix and its regression tests are in commit `b43ad935`.
The HTTP list comes from `V1EndpointCatalog.routes`, whose set is checked against the router by
`V1EndpointCatalogTests`.

## GUI surfaces

- SwiftUI application with a sidebar and nine tabs: `dashboard`, `chat`, `projects`, `models`,
  `sessions`, `skills`, `system`, `settings`, `status` (`AppTab`).
- Chat: streaming messages, markdown/reasoning rendering, composer, model and reasoning controls,
  interrupt, new chat, recent chats, approvals and channel-shift toast.
- Project and session management: project containers, session selection, session history and search.
- Model management: model inventory, loading/download state, sampling parameters and KV-cache reports.
- Skills, system, settings and status surfaces; perception/multimodal controls and third-party notices.

## HTTP surface — 38 catalog routes

| Area | Routes |
|---|---|
| Health, observability and discovery | `GET /health`, `GET /ready`, `GET /v1/stats`, `GET /v1/perception`, `GET /metrics`, `GET /v1/capabilities`, `GET /v1/tools`, `GET /openapi.json` |
| Model inventory and configuration | `GET /v1/models`, `GET /v1/models/:model`, `GET /v1/models/:model/sampling`, `PATCH /v1/models/:model/sampling`, `DELETE /v1/models/:model/sampling`, `DELETE /v1/models/sampling`, `GET /v1/models/:model/kv-cache`, `POST /v1/models/download`, `POST /v1/models/train`, `POST /v1/models/evaluate` |
| Inference and token operations | `POST /v1`, `POST /v1/chat/completions`, `POST /v1/completions`, `POST /v1/messages`, `POST /v1/responses`, `POST /v1/steer`, `POST /v1/count-tokens`, `POST /v1/messages/count_tokens`, `POST /v1/embeddings`, `POST /v1/decisions` |
| Audio and multimodal | `POST /v1/audio/transcriptions`, `POST /v1/multimodal/capture`, `POST /v1/multimodal/speak`, `POST /v1/multimodal/status` |
| Agent, skills and durable sessions | `POST /mcp`, `GET /skills`, `GET /sessions`, `DELETE /sessions/:id`, `GET /sessions/:id/memory`, `GET /sessions/search` |

## Other entry points and agent surfaces

- Default invocation starts the GUI. `ocoreai serve` starts the windowless engine and HTTP bridge.
- `ocoreai connect <harness>` launches an installed external harness against the bridge; dry-run and
  argument forwarding are part of that classifier/launcher surface.
- `ocoreai acp` speaks Agent Client Protocol over stdio. The advertised operations include initialize,
  session new/prompt/cancel/list/load, config options and permission requests.
- Informational invocations include `--version`, `--help` and `--openapi`/`--print-openapi`.
- MCP is exposed as JSON-RPC at `POST /mcp`; external MCP servers also have their own bridge/client
  implementation under `Sources/ocoreai/MCP/`.

## Persistence and multimodal surfaces

- SQLite/WAL storage for sessions, messages, summaries, projects and audit data; FTS5 session search.
- Session compression/memory events, project workspace files and transcript editing.
- YAML configuration with recovery snapshots and environment overrides; UI settings in `UserDefaults`.
- Model download/store paths and model sampling configuration.
- Camera, microphone and screen capture; local speech recognition and speech synthesis; image, video,
  document/OCR and perception sensor surfaces under `Sources/ocoreai/Multimodal/`, `Video/` and `Tools/`.

These are inventory rows for regression comparison. Hardware permission, device availability, model
weights and live protocol behavior are separate acceptance questions.

## Saved visual references

`historical-ocoreai-window-2026-12-18.png` and
`historical-welcome-firstscreen-2026-12-05.png` are historical captures only. They are not a current
HEAD before/after pair and must not be presented as evidence of a visual refactor.
