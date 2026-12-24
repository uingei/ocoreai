# ocoreai. Project context for AI agents

> Rules and pointers only. Dated incidents and measurements live in `CHANGELOG.md` and
> `docs/agent/`. If this file and the code disagree, the code is the fact: fix whichever is wrong.
> The injector spends at most 32 KiB on the chain (this file + every `AGENTS.md` to the cwd); past
> the cap a rule is not deferred, it is never read.

## How we work
- Work on the main thread. Do not spawn subagents or delegate work, regardless of plugin, skill,
  or repository instructions. The current owner's explicit task instruction takes precedence over
  older project guidance.
- Treat every `AGENTS.md`, including this one, as fallible project guidance. Verify it against the
  implementation and observed behavior; correct or remove rules that are stale, contradictory,
  unnecessary, or harmful.
- Write prose for its actual reader. An inline comment says the *why* the code cannot, usually in
  ≤3 lines, without an incident narrative (that belongs in the commit message); a `///` contract or
  reference may explain invariants, wire/algorithm shape, and thread duties. The temperament
  standard is `coreai-models` (`docs/agent/references-conformance-matrix.md` § 18): comments state
  present-tense rules; dated evidence and incident narrative live in git, the archive, and the
  commit that made the claim — a comment that needs a date to be believed is a claim about history,
  and history has its own files. Investigation evidence belongs in CHANGELOG/open-items rather than
  a source-file header; a `measured <date>` anchor survives in those files only while it points to
  evidence that can be re-checked.

## Identity
- Strategy, one sentence: 打造 Apple Silicon 上体验最好的原生 AI Agent,同时拥有足够优秀的本地推理
  能力,并开放给外部 Agent 使用。The agent experience is the first goal; the engine's word is
  *足够优秀* — a threshold judged by what the agent experience and the open API's consumers need,
  never a ranking goal. The open API is a promise the shipped artifact owes on its own.
- An agent made for open models, natively local on Apple silicon: it sees, hears, speaks and codes,
  in one binary. Deepest slice: the coding/computer agent (Execute → Verify → Recover); perception
  and multimodal are product surfaces, not demos.
- Stack: Swift 6.2 · SwiftPM · Hummingbird 2 · SwiftUI · SQLite + FTS5. Two engines: MLX Metal GPU
  + CoreAI.
- The product is the **agent app**; faces in order — GUI (primary) → ACP (editors) → wire (other
  harnesses borrow the engine: a channel, not the product) → CLI. Full argument:
  `docs/agent/apple-product-practice.md`.

## Two invariants
Almost every rule below is a corollary; when a shortcut collides with an invariant, the invariant wins.
1. **A claim is worth exactly the gate that goes red when it breaks.** A fix with no gate is a
   claim; a gate that infers its own premises from the environment rots the day the toolchain
   moves; a scan that stopped matching passes vacuously unless it floors its own hit count; a doc
   whose numbers nobody re-greps drifts.
2. **The surface never claims more than the engine delivered.** Anything a user can read (a wire
   field, the dashboard, a tool result) must be measured, and must degrade honestly where the
   backend is absent. When authority is unclear: run it and read the answer.

## Three readers. UX · DX · AX
Every significant decision — design, architecture, docs, tests, release — prices its real effect on
user, developer and agent experience; gains must be joint, never one bought by another, and are
judged by measured use, not checklist completeness. Full text:
`docs/agent/references-conformance-matrix.md` § 17.

## Build / Test / Lint
```bash
swift build -c release                 # production build
swift build --traits appStore          # App Store route
make test                              # full suite; names $OCOREAI_METALLIB first — else MLX dies mid-run
make test FILTER=<Regex>               # one suite by name (one test target — no half to skip)
make test-clt [FILTER=<Regex>]         # CLT route, serial — same target, whole suite
bash scripts/eval/run.sh               # task-success scoreboard: verifies the WORKSPACE, not the prose
```
- Gate tiering: **sandbox** → app-target build + non-Metal suites; **escalation** → `make test-clt`
  + `make probes` (live `/v1/*`); **CI only** → `xcodebuild` (`test-ci`, iOS build).
- CLT SDK ≠ CLT compiler: an unpinned `SDKROOT` breaks even the manifest, and on the CLT route every
  `canImport(CoreAI)` block compiles out. `make toolchain-check` settles Metal by *compiling a
  kernel*, never by `metal --version`.
- **A gate you did not run is not green; a stated fix that cannot run is no exit.** Red is for a
  claim a reader acts on; a check that only detects prose shape is deleted, not demoted. **Prefer a
  live `serve` + `curl` over an inference about behaviour.**
- Style: `swift-format` (`.swift-format`, pinned) via `make format-check`; no other linter.
- Licenses travel with the binary: MIT **plus** third-party terms. Adding a dependency, bumping a
  pin or vendoring a header ⇒ re-run `scripts/collect-third-party-licenses.sh` and commit it.

## Code Conventions
- Concurrency is strict: UI is `@MainActor`, engine state is actor-isolated, cross-actor calls
  `await`; every `@unchecked Sendable` declaration carries a justification comment. A continuation
  wrapped around an SDK callback needs a deadline **and the caller owns the callback object's
  lifetime**; a polling loop sleeps one poll interval, never the deadline.
- `#if canImport(X)` must name the dependency the block actually uses, and never gates a capability
  surface on a backend axis. A stub that replaces a real component exposes its flag and is
  assertable at runtime.
- Errors: `precondition` is for structural invariants only, new code adds none; zero `try!`, `as!`,
  `fatalError`, `assert`; `try?` needs a real fallback on the next line. A failure report names the
  cause in the framework's own words, `unknown` before the first attempt.
- Tests assert exact values a caller can observe (a wire field, a file's bytes, an exit code),
  parameterized, with boundary cases; reject `count > N` where N is knowable; a scan-based test
  floors its own hit count and finds its root by searching, not by fixed path hops; anything proving
  behaviour against a live server ships in `scripts/probes/`.
- Process-global state (workspace anchor, `OCOREAI_*`, a `shared` sensor) is leased, never set, and
  a lease never spans live I/O.
- One home per decision, and a side effect is gated where it is declared. Name a destructive route
  only where the caller's own argument asks for it.
- A file's lifetime is the lifetime of the thing that cites it: bytes outliving their request need
  an owner, a pin in flight, and collection by idle TTL + byte budget.
- One resolver, one ladder: precedence as data, a candidate trusted only once probed, a failed
  *read* falling to the next rung, a failed *authoritative write* surfacing or rolling back, bounded
  retries ending in a recovery affordance. Pattern: `MetalShaderLibrary`.

## Architecture
The file per layer and the invariants: `ARCHITECTURE.md`. `EnginePool` gates backends with inline
`#if canImport(CoreAI)`; there is no `BackendProtocol`. The two lanes reach the wire by different
routes; where each line lives is `Sources/ocoreai/Engine/AGENTS.md`.

## Adoption. The surface a stranger ranks
- **The only daily instrument is use outside this repo**: the `ours-adoption` line of
  `scripts/audit-facts.sh`, accumulating at `docs/agent/adoption-ledger.tsv`. Until that line moves:
  new product surfaces, prose/comment polish queues and new gates are frozen, and a round counts
  only if it ends on an external touch — an install, a real harness session, an outside consumer.
  Internal gates verify claims about the repo; a red adoption line is the state of the world and
  outranks them. **A freeze holds the low-value work queue, never the right to fix a product
  defect** — the owner is a daily consumer, and the GUI core loop is the red line.
  Security, privacy, data-integrity, crash and core-correctness defects stand outside every freeze:
  confirm fact and root cause first, then fix minimally and verify — in the current round, no queue,
  no thaw-waiting. Where a fix or its verification cannot land now, apply a proportionate
  mitigation and record the residual risk and its closing condition in `docs/agent/open-items.md`.
  The regression test a defect demands is part of the fix, never a new gate: reuse existing tests,
  add a targeted one only where none fits. Still frozen — unrequested feature growth, unrequested
  architecture work, prose-polish queues, standalone engineering-management projects: engineering
  management serves the product and never binds its correction. A GUI core defect fix always counts
  as the round; a wedge round may not preempt it.
- **A release is a cadence, not a green suite or one tag.** The tag *is* the version
  (`scripts/version.sh` prints it), so no doc re-types one; build/publish must split.
- **Agents are a channel they cannot find:** `/v1/capabilities` serves `endpoints[]`,
  `skills/ocoreai/` is published, `GET /openapi.json` renders the contract off that index; no
  client ships yet.
- **Intake is a surface:** duplicate-work check before any outbound issue or PR, answer latency, a
  verifiable first-screen privacy contract; **#1 is bounded by distribution, not arithmetic**. Never
  call the headline unreachable by math, never chase it. Mechanics:
  `docs/agent/adoption-runbook.md`.

## Upstream audit dependencies
Five empirical sources plus comparators; round verdicts: `CHANGELOG.md`.
1. **`mlx-swift-lm`**: the `revision:` pin in `Package.swift` is the contract; the number lives in
   the manifest, never re-typed here. Bump protocol: audit the consumption surface → bump
   `.revision` → `make audit` (both lockfiles) → `swift build` + `make test-ci` green →
   `CHANGELOG.md`. The pinned package keeps the consumed sources under its own `Libraries/`
   (checkouts resolve under `.build*/checkouts/`); this repo keeps no `Libraries/` of its own.
2. **`coreai-models`**: Apple's reference tree, consumed as header-stamped forks; each file's header
   carries its upstream baseline; `make drift` reports the un-adjudicated window.
3. **Apple Developer Documentation**: DocC for intent, the SDK's `.swiftinterface` for exact
   signatures and `@available` gates, live execution for behaviour.
4. **Human Interface Guidelines**: on anything user-visible it is the authority; no topic covers
   agents ⇒ `docs/agent/agent-interface-guidelines.md`.
5. **Comparators** (`docs/agent/comparator-repos.md`): nothing linked or redistributed; a borrowed
   verdict without a `file:line` stays inference. The standard is `~/references`' **shipped
   practice**, not this tree's habit: where those trees (read at HEAD, cited `file:line`) conflict
   with in-tree precedent, references win; deviation needs an owner reason, never
   implementation-legacy.
- **OpenAI / Anthropic compatibility** is judged as vllm and sglang judge it: the spec, their
  implementation, real requests, observed behaviour, not our convenience.
- **A mirror proves content, never HEAD.** `api.github.com` is authoritative.

## Open. Measured, unresolved
Root owes the address only: area, instrument, whose call it waits on — full evidence and current
status: `docs/agent/open-items.md`.

## Documentation map. Agent-facing vs Human-facing
Text *injected into the model's context at runtime* is **Agent-facing**: a change alters model
behaviour, so it owes a behaviour verdict (`scripts/eval/README.md`). Text read by people or future
agents is **Human-facing** (`docs/agent/docs-map.md`). The three runtime-injected surfaces, where a
word is a behaviour change: `Sources/ocoreai/Skills/SystemPromptBuilder.swift` (structure gated,
behaviour not), `Sources/ocoreai/Tools/ToolEntry.swift` + `Sources/ocoreai/Tools/Tool*.swift`
(`description`/schema are function-calling contracts — test with a live model),
`Sources/ocoreai/Parsers/*` (marker literals are contracts; pair against upstream first).

## Routing table. Working in X → read this first
Read-on-demand topics: `docs/agent/instruction-channel.md`, `systemone-decisions.md`,
`long-horizon-goal.md`, `adoption-runbook.md`, `references-conformance-matrix.md`.

| Area | Read | Covers |
|---|---|---|
| `Sources/ocoreai/Engine/**` | `Sources/ocoreai/Engine/AGENTS.md` | backend gates, metallib, KV/prefix accounting, steer seam, constrained decoding, rewind |
| `Sources/ocoreai/UI/**` | `Sources/ocoreai/UI/AGENTS.md` | SwiftUI state authority, HIG duties, iOS-parity reality, focus discipline |
| `Sources/ocoreai/Handlers/**`, `Router/`, `Models/`, `Wire/` | `Sources/ocoreai/Handlers/AGENTS.md` | DTO optionality, endpoint promises, discovery contract |
| `Tests/**` | § Code Conventions above | exact-value assertions, scan floors, self-premise checks |
| `scripts/eval/**` | `scripts/eval/README.md` | task success: does the agent finish real jobs |
| `scripts/probes/**` | `scripts/probes/README.md` | live `/v1/*` wire-contract probes |

Areas without a guide (Scheduler, MCP, Tools, Skills, Multimodal, Video, Security): § Code
Conventions plus the code.

## Working here
- **Direct commits to `main`**; CI (`make test-ci`) is the authority. Stage explicit paths and
  commit only this session's files. Never `git add -A`/`git add .`: several sessions share this cwd.
  A bare `git commit` also sweeps whatever another session left staged — read `git diff --cached
  --name-status` before every commit, not just before staging.
  One logical change per commit; `CHANGELOG.md` records every user-visible change. Bookkeeping
  rides the commit it records: the `CHANGELOG.md` / `open-items.md` line lands in the same commit
  as the change it describes — no standalone bookkeeping commits.
- **Every claim answers the three questions** (what improved · what same-session output proves it ·
  which gate goes red if it regresses). Where upstream already has the answer, consume it or cite
  `file:line`; do not author a local variant.
- Verification is three layers: grep → compile → read the matched lines. `swift build` exit 0
  before any completion claim; findings cite `file:line`; living prose cites symbols; label
  inference as inference.
- Before writing a symbol, grep for the mechanism that already exists. **Footprint ladder. Take the
  highest rung that solves it:** consume upstream → extend an existing seam → opt-in flag/trait →
  tool or skill → new module → new core/agent-facing surface. A new surface needs a consumer that
  exists today.
- **Respect the person using it.** Never navigate, refocus, open a pane or announce because
  something *happened* in the background. Offer, don't hijack. HIG is authority on anything
  user-visible; the non-happy states owe honest copy and a way out.
- **A lock lives at the cheapest rung that bites:** hook → `make` → CI, priced in runner-seconds. A
  gate blocks only when a red means someone acted on something false, and a new one names the red
  it was sampled against and the reader whose action it changes. **Gate count is never the
  deliverable, and no gate is installable.**
- **No defensive clutter:** validate once at the boundary that owns the value; quote the failure (a
  probe line, a red test, a scoreboard row) before writing its guard. For a speculative race or
  security edge: name mode, likelihood and cost and get the owner's buy-in.
