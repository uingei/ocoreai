# ocoreai. An Agent Made for Open Models. Natively Local.

**A local AI agent app for Apple silicon.** You open the app, pick an open-weights model, and it does the work: codes in your repos, answers with the model your Mac runs, keeps sessions you can search. Camera, microphone and screen work only through toggles you turn on. One Swift binary that owns its engines (MLX Metal + CoreAI, upstream-derived) — no Docker and no separate inference server. Local-model inference and session storage stay on your Mac; optional network features are described below.

[![swift 6.2](https://img.shields.io/badge/Swift-6.2-orange.svg)](https://www.swift.org)
[![macOS 14+ / iOS 17+](https://img.shields.io/badge/macOS%2014%20%7C%20iOS%2017-blue.svg)](https://www.apple.com)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![release](https://img.shields.io/github/v/release/uingei/ocoreai)](https://github.com/uingei/ocoreai/releases)
[![CI](https://github.com/uingei/ocoreai/actions/workflows/ci.yml/badge.svg)](https://github.com/uingei/ocoreai/actions/workflows/ci.yml)
[![Package dry-run](https://github.com/uingei/ocoreai/actions/workflows/package.yml/badge.svg)](https://github.com/uingei/ocoreai/actions/workflows/package.yml)

---

## What it is, in one screen

**The product is the agent app**: double-click, pick a model, get real work done — the engine ships inside
it, so nothing else has to be installed. Four surfaces on one engine, ordered by who they are for:

1. **The app** (primary): chat and tasks on local open models; sessions that persist and are searchable; a
   Models page that offers what fits your Mac; camera, microphone and screen as per-channel toggles that
   stay off until you turn them on.
2. **Your editor** (ACP): an ACP-speaking editor drives this same agent over stdio; reopened sessions
   carry the full stored exchange, tool calls included.
3. **Your harness** (wire): OpenAI- and Anthropic-compatible HTTP so Codex, Claude Code and friends run on
   this engine — `ocoreai connect claude-code` wires one up without writing any config file.
4. **Your scripts**: `ocoreai serve` headless, and `GET /openapi.json` for the machine-readable route index.

The difference is narrow on purpose: the assembled whole (agent + engines + perception) in one native Swift
app, with every capability claim measured against the checkpoint that ships it — the same wire answers
`not_observed` where nothing was measured, and the app prints no verdict the engine did not earn. What is
not true yet is listed under Known boundaries below, not hidden up here.

## Quick start

**macOS 14+ · iOS 17+ · Apple Silicon · Swift 6.2 · Pure SwiftPM**

**Measured vs declared:** executed on macOS 26. The full test suite, live `/v1/*` probes and the
45-task scoreboard all run here, and `make release` asserts its artifact is CoreAI-free at
minos 14.0. macOS 14/15: never executed on hardware. iOS 17+: compile-validated only
(`generic/platform=iOS` in CI), no iOS runtime has been executed by this project, so the
platform line above is the declared floor from `Package.swift`, not a measurement.

**Install (double-click path):** download the newest `ocoreai-<ver>.dmg` from
[Releases](https://github.com/uingei/ocoreai/releases), open it, drag `ocoreai` into `Applications`,
launch. Models download on first run from the built-in recommended list on the app's Models page,
nothing is fetched before you choose. (The source build below: minutes, no setup. The developer path.)

**Install (terminal path):** `brew tap uingei/ocoreai && brew install ocoreai`
— one command, no DMG download. Removal: `brew uninstall ocoreai`.

**Install (curl path):** `curl -fsSL https://raw.githubusercontent.com/uingei/ocoreai/main/scripts/install.sh | sh`
— fetches the newest release DMG and copies the app into `/Applications`
(`OCOREAI_INSTALL_DIR=<dir>` to place it elsewhere). Removal: `scripts/uninstall.sh`.

> First launch: DMGs are ad-hoc signed and **not notarised**. If Gatekeeper refuses one, right-click
> `ocoreai` in `Applications` → **Open** → **Open**. Once, then it starts normally.

**Something wrong, or a promise the machine did not keep?** [Open an issue](https://github.com/uingei/ocoreai/issues):
the forms ask for the command and the raw response, so a report arrives reproducible. One of them
exists specifically for "a surface claimed more than the engine measured".

**Build from source (headless engine + HTTP bridge):**

```bash
git clone https://github.com/uingei/ocoreai.git && cd ocoreai
swift build -c release     # or: make app
swift run ocoreai serve    # headless: engine + HTTP bridge, no window
# or: bash scripts/build-dmg.sh   # build the DMG locally
```

```bash
curl -s http://127.0.0.1:8080/health
# {"engineSummary":{"activeSessions":0,"gpuCacheGB":0,"loadedModels":0,"modelIds":[],"specializedModels":0},
#  "status":"ok","timestamp":1793206720}
```
Those are the bytes `swift run ocoreai serve` returned to that `curl` on 10-29 with no model loaded
(only the timestamp moves), not an illustration: a surface a reader copies is a promise, so
`engineSummary` counts what the engine holds rather than what it could load.

Direct SwiftPM build, no `.xcodeproj` (the test gate runs through the SPM `ocoreai.xcworkspace` → `xcodebuild` → `xctest`).
**Headless HTTP entry: `ocoreai serve`** (`swift run ocoreai serve`, or the built binary directly). Boots the engine + bridge on `127.0.0.1:8080` with no GUI/WindowServer session. Shutdown: `SIGTERM` or closing stdin drains the engine (≤30s) then exits clean; `SIGINT` keeps default terminal behavior. Bare `ocoreai` launches the GUI as before. Server listens on `127.0.0.1:8080`. Config at `~/.ocoreai/config.yaml`.
An App Store build installed from the DMG starts the GUI only (Fast Path); the HTTP bridge is an
explicit opt-in. Run `OCOREAI_ENABLE_HTTP=1 /Applications/ocoreai.app/Contents/MacOS/ocoreai`
(measured: a bridge log line, `/health` 200, and a completed `/v1/chat/completions` turn).

> ⚠️ **Local by default, not a remote security boundary**. The HTTP API binds to `127.0.0.1` by default; `OCOREAI_HOST` can change the bind address. A non-loopback bind is refused unless `OCOREAI_API_KEYS` is set, but the API is still plain HTTP with **no TLS** — an API key does not encrypt traffic. Keep it on loopback, or put it behind a trusted TLS-terminating proxy and firewall; do not expose it directly to an untrusted network. Auth is off unless `OCOREAI_API_KEYS` is set. Token-bucket rate limiting is on by default: global **200 req/s** (burst 300), per-model 30/s (burst 45), per-IP 20/s (burst 30). Set once at `App.swift:720`, enforced by `Middleware/RateLimitMiddleware.swift`.
<!-- claim:global_rate_set=1 :: grep -c 'globalRate: 200' Sources/ocoreai/App.swift -->
<!-- anchor:. Sources/ocoreai/App.swift:720 globalRate: 200 -->

> 🛠️ **Dev release**. This is a development build. Production use requires additional hardening (see Security section below).

---

## Lifecycle

- **Update**: Settings → About → "Check for Updates…" compares the running
  build against the latest GitHub release and opens the release page. The
  user decides, never a silent download.
- **Uninstall**: `scripts/uninstall.sh` (dry run by default) prints the full
  footprint in tiers. Regeneratable caches/logs, user data (sessions/config),
  model weights, the app itself, and removes only the tiers you select with
  `--data / --userdata / --models / --app / --all`. Weights are 100s of GB:
  they are never touched unless you ask. No keychain entries exist by design
  (env-first tokens, mirroring mlx-swift-lm/coreai-models).

## What's in here

One process: inference (MLX Metal + CoreAI, upstream-derived) + agent loop (tool calling, skills, session memory via SQLite/FTS5) + HTTP gateway (OpenAI/Anthropic-compatible endpoints, table below) + native multimodal I/O (camera/screen/audio/OCR/STT/TTS, all Apple-native) + MCP bridge (stdio).

Capability detail lives where it's kept current: `CHANGELOG.md` (per-feature, with commit refs) and the upstream repos it tracks. [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm), [coreai-models](https://github.com/apple/coreai-models), [codex](https://github.com/openai/codex).

Known boundaries (as of this commit, not aspirations):

- **Perception and TTS are off by default.** Camera, microphone and screen capture each require their app toggle and the corresponding OS authorization; screen capture is macOS-only.
- **Speech permissions are distinct.** `POST /v1/audio/transcriptions` accepts supplied audio and requires Speech Recognition authorization, not microphone access. Live microphone capture/recognition additionally requires microphone permission. TTS requires the speaker toggle and an installed voice; it does not require microphone permission.
- **i18n**: en + zh-Hans shipped (full tables); ja/ko/fr/es defined in `OCALocale` but not in `availableLocales` (no table yet).
- **CI**: six legs, `governance` (ubuntu-latest), `text-gates` (ubuntu-latest: code-pattern audit, resolved lockfile sync, docs type existence, gate citation liveness, Makefile parse, CI annotation publisher self-test. Text buys no arm64 seat), `build-and-test` (matrix `macos-26` + `xcode-27`), `release` (macos-26 DMG), `build-appstore` (macos-26), `build-ios` (macos-26). A second workflow, `package.yml`, rehearses that DMG nightly on a clean macos-26 runner under `permissions: contents: read`. The same `scripts/build-dmg.sh` route (`swift build -c release --traits appStore`), mounted and served by `scripts/probes/41-artifact-dmg-serves.sh`, and holds no credential that could publish. **macOS-26 is the delivery gate.** This file states which legs exist, not whether they are green: a SHA-pinned "last green" claim rots on the next push and cannot be re-checked from a clone. The sentence this one replaces said both legs pass, while `README.zh.md` called `xcode-27` red in one bullet and green in another. Live status = the badge above and the run for this SHA; per-item verdicts = `CHANGELOG.md`.
- **Status rows that were ✅ by code audit do not guarantee runtime behavior**. Treat as "implemented in source", verified where a test exists.

**Direction**. An agent for open models, natively local, built for creativity, work, and code; a complete agentic system designed for coding and knowledge work. **Coding** is the deepest slice: a Coding/Computer Agent that reliably completes multi-step engineering tasks on-device (**Execute** → **Verify** → **Recover**). Creativity (Apple-native perception/multimodal) and knowledge work (research, reading, writing) are first-class product surfaces, not afterthoughts. Inference stays upstream (MLX / CoreAI); ocoreai is the reliable execution layer above it. Follow upstream, don't compete.

**References**. [Apple Developer Documentation](https://developer.apple.com/documentation/), [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) (inference, SPM pin), [coreai-models](https://github.com/apple/coreai-models) (CoreAI path reference), [codex](https://github.com/openai/codex) (agent semantics), [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines). Plus [vLLM](https://github.com/vllm-project/vllm) / [vLLM-Metal](https://github.com/vllm-project/vllm-metal) / [SGLang](https://github.com/sgl-project/sglang) as serving-system reference, [omlx](https://github.com/jundot/omlx) as production-grade reference, [OpenClaw](https://github.com/openclaw/openclaw) and [Hermes Agent](https://github.com/NousResearch/hermes-agent) as agent-platform reference.

---

## API endpoints

| Method | Endpoint | Purpose |
|------|------|------|
| `POST` | `/v1/chat/completions` | OpenAI chat (streaming + non-streaming, tool calls) |
| `POST` | `/v1/completions` | OpenAI legacy completions endpoint (prompt in) |
| `POST` | `/v1` | Auto-route: dispatches by body key (`prompt`→completions, else chat) |
| `POST` | `/v1/messages` | Anthropic messages + tool use + thinking |
| `POST` | `/v1/responses` | OpenAI Responses API (streaming + non-streaming; caller-executed function tools; stateful/background options refused) |
| `POST` | `/v1/messages/count_tokens` | Anthropic pre-flight: sizes the request `/v1/messages` will send (a floor) |
| `POST` | `/v1/count-tokens` | Token count of the text you send (`prompt` / `input` / `messages`) |
| `POST` | `/v1/embeddings` | Local embeddings (LFM2.5-Embedding-350M, 1024-dim) |
| `POST` | `/v1/decisions` | Jev decisions; choice / score / yes-no as label probabilities, no generation; validates the body to the contract, then answers 501 naming the missing logits read wherever this build cannot score (it never invents a probability) |
| `GET`  | `/v1/tools` | Agent tool surface, paste-ready OpenAI `tools[]` shape |
| `GET`  | `/v1/capabilities` | Device capability matrix (measured, not merely compiled) + tokenizer backend (`real`/`heuristic`) + endpoint index |
| `POST` | `/v1/steer` | Interject into a live turn (or queue for the next) |
| `GET`  | `/v1/models` | Model registry |
| `GET`  | `/v1/models/:model` | Retrieve one model row |
| `GET`  | `/v1/models/:model/sampling` | Get sampling config |
| `PATCH` | `/v1/models/:model/sampling` | Hot-swap sampling config |
| `DELETE` | `/v1/models/:model/sampling` | Reset single model sampling |
| `DELETE` | `/v1/models/sampling` | Reset all sampling |
| `GET`  | `/v1/models/:model/kv-cache` | KV cache report for a loaded model; planned topology, capacity disposition, and the measured prefix-reuse / tool-prose / reuse-refusal accounting |
| `POST` | `/v1/models/download` | Download from ModelScope / HuggingFace |
| `POST` | `/v1/audio/transcriptions` | On-device speech-to-text (multipart `file`, or JSON `audio` base64 / `file://` URL; `verbose_json` refused by name, not silently ignored) |
| `POST` | `/v1/models/train` | LLM training |
| `POST` | `/v1/models/evaluate` | LLM evaluation |
| `GET`  | `/v1/stats` | Ops statistics (requests/tokens/duration/TTFB) |
| `GET`  | `/v1/perception` | Persistent-perception gauge: per channel, user vote vs live engine flag vs actual frame flow (flags + ages, never frame content) |
| `POST` | `/v1/multimodal/capture` | Capture camera / microphone / screen (`success:true` only with bytes) |
| `POST` | `/v1/multimodal/speak` | TTS output (needs speaker enabled + an installed voice) |
| `POST` | `/v1/multimodal/status` | Toggles + measured permissions, device/voice counts, screen delivery evidence, per-channel verdicts |
| `GET`  | `/sessions` | List sessions |
| `GET`  | `/sessions/:id/memory` | Get session memory events |
| `DELETE` | `/sessions/:id` | Delete session |
| `GET`  | `/sessions/search` | Full-text search sessions |
| `GET`  | `/skills` | List registered skills |
| `POST` | `/mcp` | MCP JSON-RPC endpoint |
| `GET`  | `/health` | Liveness check |
| `GET`  | `/ready` | Readiness probe (`ready`/`busy`) |
| `GET`  | `/metrics` | Prometheus metrics (text format) |
| `GET`  | `/openapi.json` | OpenAPI 3.1 contract, generated from the endpoint index (see `openapi.json`) |

> Public (no auth): `/health`, `/ready`, `/v1/models`, `/v1/tools`, `/v1/capabilities`, `/v1/stats`, `/metrics`, `/openapi.json`. The discovery surface, matching `AuthRoutePolicy.publicPaths`. Admin key (`OCOREAI_ADMIN_KEYS`) required for all `PATCH`/`DELETE`.

> Everything else needs an API key once `OCOREAI_API_KEYS` is set. **including `GET /v1/perception`**, which is keyed because it is absent from `AuthRoutePolicy.publicPaths`. That set is the one home for this list. Keep the doc re-greppable against it.

> **Measured, never inferred.** `GET /v1/models` carries per-model disclosure keys, `vlm`, `max_model_len`, `capabilities`, `videoInput`/`videoEvidence`, `toolCallDelivery`/`toolCallEvidence` (`parsed` | `prose_only` | `not_observed`),
> `reasoningEffort` (`honored` | `template_ignores` | `not_observed`. A word your request sends that the
> checkpoint measurably never reads is refused 400 with the remedy, never answered 200 as if it had landed), and `GET /v1/capabilities` publishes the same measurements aggregated, plus `tokenizerBackend` (`real`/`heuristic`) and the endpoint index. Nothing is inferred from an architecture name or a linked framework: an unmeasured capability is an explicit `not_observed`/`unknown`, never a silent absence, and unloading a model resets its claims. Model ids contain `/`, and `/v1/models/:model/…` accepts them verbatim (`org/name`) as well as percent-encoded (`org%2Fname`).

### The measured gallery

The table below is a copy of one `GET /v1/models` against a server that had **measured** these
checkpoints. Every verdict word is defined in the paragraph above, and an empty cell means
not-yet-observed, never unsupported. Until the first measured refresh the block carries a placeholder and `models.json` is absent.
Both committed copies are regenerated, never hand-edited:
`bash scripts/gen-model-gallery.sh http://127.0.0.1:8080` writes the README block and its
machine-readable twin `models.json`, and `ModelGallerySyncTests` goes red if the two drift,
if a verdict leaves the wire vocabulary, or if the pair is ever half-written.

<!-- gallery:start -->
No measured rows committed yet — run the command above against a measured server.
<!-- gallery:end -->

---

## Call it from your code

Both snippets are the shapes a gated probe asserts against exact values,
`scripts/probes/56-openai-sdk-consumer.sh` boots a server and drives the canonical OpenAI SDK
over them (the way vLLM proves its own wire: the promise is a proven claim, not a client we
maintain). With `OCOREAI_API_KEYS` set, send the key as `Authorization: Bearer <key>` (curl)
or `api_key` (SDK); unset means no auth.

```bash
curl -s http://127.0.0.1:8080/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"<an id from GET /v1/models>","messages":[{"role":"user","content":"Hello"}]}'
```

```python
from openai import OpenAI  # pip install 'openai>=2.25.0,<3' — the same pin the probe gates with

client = OpenAI(base_url="http://127.0.0.1:8080/v1", api_key="unset-means-nothing")
reply = client.chat.completions.create(
    model="<an id from GET /v1/models>",
    messages=[{"role": "user", "content": "Hello"}],
)
print(reply.choices[0].message.content)
```

`GET /openapi.json` is an OpenAPI 3.1 route index generated from the endpoint catalog. It describes paths, methods, auth and summaries, with generic request/response object shapes and the shared error envelope; it does **not** yet define field-by-field schemas for every endpoint. Tool argument schemas are available from `GET /v1/tools`, and live backend measurements from `GET /v1/capabilities`.

---

## Drive it from another agent

`skills/ocoreai/` is a published skill that teaches an outside harness. Claude Code, Codex, or any agent that
reads a Markdown file, to drive this server: the endpoint index, the agent-loop contract, and the honesty
vocabulary that separates `not_observed` from `supported`. It is executed, not trusted:
`bash scripts/probes/run.sh 39` boots its own server, runs every documented call, and goes red on its own
floor if it finds too few markers. Claude Code installs it in one step,
`/plugin install ocoreai --marketplace uingei/ocoreai` (the repo is its own plugin marketplace via
`.claude-plugin/`; the command line is the one `claude plugin validate` prescribes). Other hosts:
`cp -R skills/ocoreai ~/.codex/skills/` (`skills/README.md`). A client that would rather not read prose at all can enumerate the same
surface from `GET /v1/capabilities` → `endpoints[]`, which is pinned to the router by a build gate.

Standing at this machine, you can skip the install step: `ocoreai connect claude-code` launches the installed
harness with `ANTHROPIC_BASE_URL` pointed at this bridge. Nothing is written to any config file, the child's
exit is the whole change, and `--dry-run` prints the plan instead of exec'ing
(`scripts/probes/55-connect-harness-launch.sh` judges the launch against a stand-in harness).

A client that wants a machine-readable route index can use `openapi.json` at the repo root, or
`GET /openapi.json` from a running server. Both are generated from the endpoint catalog; `make openapi`
re-derives the file from the built binary (`ocoreai --openapi`), and `OpenAPIContractTests` fails the suite
when the committed file and renderer drift beyond the version line. The document currently describes the
route surface and shared error envelope, not field-by-field request/response schemas for every endpoint.

---

## Architecture

One process, no boundary: gateway (Hummingbird `:8080` + SwiftUI) → control plane (Scheduler `P0`→`P3`, OOMGuard, ConfigWatcher) → routing (HardwareRouter GPU/ANE/CPU, AdmissionGate) → inference (MLX Metal / CoreAI ANE, session pool, spec decoding) → persistence (SQLite + FTS5). The scheduler feeds the engine in-process, no localhost hop, no IPC. Directory layout: see the Modules table below.

---

## Configuration

Create `~/.ocoreai/config.yaml`:

```yaml
backend:
  preference: ["coreai", "mlx"]   # default order — first available wins
  wiredMemory:
    policy: "max"                  # max | sum | budget | fixed

models:
  default:
    enabled: true
    modelId: "mlx-community/gemma-4-e2b-it-4bit"
    source: modelscope       # "huggingface" forces the HF path; any other value → default hub (modelscope)

memory:
  enabled: true              # session memory (SQLite FTS5 + LLM compression)
```

> **Bind, auth and CORS are not YAML keys.** The address is `OCOREAI_HOST` / `OCOREAI_PORT`.
> `OCOREAI_API_KEYS` (comma-separated) enables auth; empty = unauthenticated.
> `OCOREAI_CORS_ORIGIN=<origin>` (or `*`) is what lets a **browser page** read a response: unset, no
> cross-origin reader is authorized, and native/`curl` clients are unaffected either way.

> **Full env-var reference**: the runtime surface is **31 environment variables** (23 static `environment["KEY"]` literals + 8 read through a constant, the hub accessor or an interpolated prefix, e.g. `HttpBridgePolicy.envVar`, `ConfigSystem.applyEnvOverrides`) spread across server/auth/backend/agent-approval/model-store/HF/ModelScope/web tools. See [`.env.example`](.env.example). Every key with its code-source default value (line-cited). A guard test set (`EnvKeysDocumentationTests`) fails the build if the file ever drifts from what the code actually reads.

Memory budget auto-detected from `sysctl hw.memsize`; default guard tier is `balanced` = 55% of physical RAM (tiers: safe 40% / balanced 55% / aggressive 75%, custom 20–85%, floor 4 GB). OOMGuard then enforces the downgrade chain 8-bit → 4-bit → refuse (no CPU tier on UMA), no disk I/O, the correct approach for Apple Silicon UMA.

Supported backends: `coreai` (macOS 27+ SDK, requires `#available` runtime check) and `mlx` (Metal). Default `backend.preference` order is `["coreai", "mlx"]`. First available backend wins (override in `~/.ocoreai/config.yaml`).

---

## Modules

| Module | Path | What It Does |
|--------|------|-------------|
| **Router** | `Router/` | Hummingbird HTTP router, endpoint dispatch |
| **Handlers** | `Handlers/` | Chat completion, SSE streaming, model download, multimodal |
| **Scheduler** | `Scheduler/` | Priority dispatch, memory tracking, OOM guard, HardwareRouter, AdmissionGate |
| **Engine** | `Engine/` | MLX/CoreAI inference bridge, dual-channel FM/ChatSession pipeline, FMToolProxy bridge, session pool, engine lifecycle, VLM pipeline |
| **Agents** | `Agents/` | Agent loop; multi-turn tool calling, reasoning → action cycle |
| **Tool Registry** | `Tools/` | Actor-isolated tool registration, dispatch, loop detection, audit trail |
| **Skills** | `Skills/` | Skill registry, loader, system prompt builder |
| **SQLite** | `SQLite/` | Session storage + FTS5 full-text search + memory events |
| **Config** | `Config/` | YAML config with hardware auto-detection |
| **MCP** | `MCP/` | JSON-RPC 2.0 tool server via stdio transport |
| **Multimodal** | `Multimodal/` | Camera, screen, audio I/O, TTS (Apple Speech), Vision OCR |
| **Security** | `Security/` | ContentGuard, StructuredLogger, audit trail, global crash handler, intent/natural-language classifiers, self-correction pipeline |
| **Reasoning** | `Reasoning/` | ComplexityAnalyzer, ThinkingBudget (adaptive reasoning depth) |
| **Profiling** | `Profiling/` | TimingHooks (latency/TTFB) |
| **Metrics** | `Metrics/` | Prometheus metrics collection and export |
| **Locale** | `Localization/` | i18n (en, zh-Hans shipped; ja, ko, fr, es defined) |

---

## Security

- **Network**. Binds `127.0.0.1` by default; `OCOREAI_HOST` can request another interface. A non-loopback bind without `OCOREAI_API_KEYS` is refused (`ServerAuthGate`). The server provides plain HTTP only; it does not provide TLS.
- **Auth**. Env var `OCOREAI_API_KEYS` enables it; `OCOREAI_ADMIN_KEYS` gates PATCH/DELETE. Empty/absent = auth off. Not a YAML key.
- **Outbound requests**. `web_search` sends its query to the configured search service (native default: Bing, DuckDuckGo, then Mojeek); `web_fetch` requests the URL it is asked to read; model downloads and explicit update checks contact their providers. Treat search queries and fetched URLs as data disclosed to those services.
- **Rate limiting**. Token-bucket rate limiter with configurable burst/window.
- **ContentGuard**, 3-stage input/output filtering for sensitive content.
- **StructuredLogger**. Structured audit trail, log file rotation.
- **Crash reporting**. An uncaught Objective-C exception writes a structured log to `~/Library/Application Support/ocoreai/logs/`. POSIX signal crashes are left to macOS crash reporting (`DiagnosticReports`); ocoreai deliberately installs no POSIX signal handler.
- **Concurrency**. Swift 6 strict concurrency, actor isolation on scheduler/tool registry/inference engine. `@unchecked Sendable` declarations carry concurrency justification comments.

---

## Status

Per-feature status with commit refs lives in `CHANGELOG.md`. A pinned ✅ table here would go stale on every commit. What is stable as of this commit:

- **Authoritative gate**: the CI `build-and-test` leg on `macos-26` (`make test-ci` → `xcodebuild` → `xctest`). Locally the same suite runs through `make test-clt`. The historical blocker was the agent sandbox, never the platform (`AGENTS.md` § Build / Test / Lint), so a claim about behaviour gets measured here rather than excused as environment noise. No rolling test count: it moves on every commit, and re-counting is one command (`grep -rE '^[[:space:]]*@Test' Tests | wc -l`).
- **Local builds** compile clean: ocoreai source 0 warnings (dependency-bundle noise aside).
- **Default-off surfaces** (deliberate, not missing): perception channels, TTS/speaker, self-correction pipeline. See "Known boundaries" above.

## Build info

- Swift 6.2 · SwiftUI · Hummingbird 2.26
- Declared `.macOS(.v14)` / `.iOS(.v17)` · Apple Silicon · pure SwiftPM. Executed on macOS 26; iOS is compile-validated (`generic/platform=iOS`), never run
- No `.xcodeproj`. The test gate runs through the SPM `ocoreai.xcworkspace` → `xcodebuild` → `xctest`

---

## License

MIT. Copyright © 2026 uingei@163.com

MIT covers ocoreai's own code. The product also carries third-party code under its own terms, and those texts travel inside the artifact (`ocoreai.app/Contents/Resources/THIRD-PARTY-LICENSES/`), readable in the GUI under **Settings → About → Third-Party Notices**:

- **Apple-derived source**. BSD-3-Clause. 49 files under `Sources/` retain Apple's copyright notice plus its verbatim BSD-3 header (`git grep -l "Copyright 2026 Apple Inc" -- Sources`; 35 of them name `coreai-models`, the rest are Apple-authored files from other Apple trees), and the verbatim upstream LICENSE ships as `THIRD-PARTY-LICENSES/Apple-coreai-models.txt`. Byte-compared against upstream at collection time.
<!-- claim:apple_derived_files>=49 :: git grep -l "Copyright 2026 Apple Inc" -- Sources | wc -l -->
<!-- claim:apple_coreai_named>=35 :: git grep -l "Copyright 2026 Apple Inc" -- Sources | xargs grep -l coreai-models | wc -l -->
- **34 SwiftPM dependencies**, 29 Apache-2.0 + 5 MIT, full text each; index in `THIRD-PARTY-LICENSES/NOTICES.md` / `THIRD-PARTY-LICENSES/manifest.json` (38 files in that directory: 34 dependency texts + Apple + dlpack + `NOTICES.md` + `manifest.json`).
<!-- claim:spm_deps=34 :: grep -c '"identity" : ' Package.resolved -->
<!-- claim:notice_files>=38 :: ls THIRD-PARTY-LICENSES | wc -l -->
- **Vendored header**, `Sources/lib/CXGrammar/include/dlpack/dlpack.h`, from dmlc/dlpack (Apache-2.0); text ships as `Vendored-dlpack-Apache-2.0.txt`. Any header under `Sources/lib/` with another holder must be added to that table. CI Class-I fails otherwise.
- **openai/codex**. Semantic reference only: Rust, never linked, no source redistributed, so no codex license text ships.
- **Apple system frameworks**. Linked by macOS at runtime, not redistributed.

Refresh before a release: `bash scripts/collect-third-party-licenses.sh` (packaging fails if any dependency has no text; `ThirdPartyNoticesTests` pins the same rule in CI).
