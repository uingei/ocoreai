# Comparator repositories. Who is good at what

> Long form behind § *Upstream Audit Dependencies* 5. Cells are **dated snapshots** off the local
> clone; re-measure the diary column **from the disk**, so the command cannot itself go stale:
> `for r in $(ls "$HOME/references"); do printf "%s=%s\n" "$r" "$(grep -c -- "$r" CHANGELOG.md)"; done`
>. Coverage is a different question from freshness and is now an instrument, not a habit:
> `bash scripts/audit-registry-coverage.sh` (in `make audit`) names every clone carrying no row, floors its
> own hit count, and counts a multi-name bullet as a row for **each** name it carries, which is the shape
> that let a one-name regex report `coreai-models` as a hole while missing `mlx` (11-25).
>. Nothing re-derives these lists since 10-28 (P16 was deleted as prose-shape), so a stale cell is
> yours to notice. Coupling re-derives two ways, both printed: `git grep -lE '`<tree>`|references/<tree>'`
> counts **cite coupling**, the loose `git grep -l <tree>` counts **name mentions** and is
> substring-naive both ways (`-w` lesson: consensus § What the corpus did not know, bullet 5).
> A **pin** is a build input (`Package.swift:43`); everything else is a comparator. Owner ruling 12-02, the
> corpus's one purpose sentence: its job is to let us **understand the field, find the problems genuinely
> unsolved, and pick a better route** — never a route to copy. The one class exception is the **standard**
> (openai-openapi, MCP, nginx, HIG): there conformance *is* the correct stance, because the compat boundary
> prices deviation onto us. And none of the three jobs runs on the clones alone: they run through this file's
> rows, the problem map, the consensus denominator, and our own board — without those layers the corpus
> degrades to a prevalence ledger (§ *How to use* 5). The field-wide context-economy table (§ *How to use* 4):
> consensus § The injected ruleset.

Each entry is one clone under `~/references/`: what it holds, the axis worth borrowing, how far the audit got.

- `vllm`. Python serving stack; `entrypoints/serve/utils/tool_calls_utils.py`,
  `entrypoints/anthropic/serving.py`
Contains: OpenAI + Anthropic compatibility. Parallel-call filtering, `finish_reason` resolution,
  OpenAI→Anthropic field mapping. Plus the **intake policy** an AI-assisted PR must satisfy
  (`AGENTS.md:8,21,27,35,39`; full text: adoption-runbook § The intake machine). And since 11-04, in-tree: a Rust
  front-end rebuilding the northbound serving layer over the ZMQ engine boundary, self-labelled experimental and
  not feature-complete (`rust/README.md:3`, `:5`), 596 file-touches in 14 d.
Borrow: consumed, cited by file:line (rounds 19–20); our home for the policy is `CONTRIBUTING.md`

- `sglang`. Python serving stack; `srt/entrypoints/openai/{protocol,serving_chat}.py`,
  `srt/entrypoints/anthropic/protocol.py`
Contains: the same compat axis, second opinion. Discriminated `delta.type` unions, `tool_choice`
  vocabularies, `/v1/decisions` (the AR route to typed yes/no・choice・score reads,
  `docs/agent/systemone-decisions.md`), and "upgrade the word only if a call landed **and** it stopped
  naturally". Second axis: **permissions as data**, 123 workflow files driven by
  `.github/CI_PERMISSIONS.json` + `.github/MAINTAINER.md` (cites in `adoption-runbook.md`). Third (11-04): the
  same move vllm made, `sglang-server` "Sglang server in rust" shipped as a PyO3 extension
  (`rust/sglang-server/Cargo.toml:3`), and a **generated API** (`rust/sglang-api-codegen`, `sglang-api-types`),
  which makes two serving trees generating their HTTP contract beside opencode's codegen package.
Borrow: consumed, cited by file:line; permission-as-data is the honest shape for CI rights at scale

- `harmony`. Openai/harmony: the gpt-oss response format itself (Rust core, Py/JS bindings); 4 538 stars,
dormant since 04-08. A format library's lifecycle, not a harness cadence.
Contains: the role set (`src/chat.rs:44-52`: user/assistant/system/developer/tool) that our
`MessageBuilder.swift` developer-channel decision now cites at the primary (was vllm/sglang secondary;
read 11-12 at `abd677f`).
Borrow: primary cite for role semantics only; no code adoption

- `omlx`. MLX serving project, 23 108 stars. The closest published *distribution* analogue to us: a Python
  MLX server in a native SwiftUI menubar app
Contains: per-model serving knobs, and the four-part install machine. DMG, in-app auto-update, a
  `~/.omlx/bin/omlx` shim, a self-serve tap in `Formula/omlx.rb` whose optional-kernel flag degrades instead
  of failing (`README.md:53`, `:58`; mechanics: `adoption-runbook.md` § The install machine).
Borrow: consumed, that quartet is rung 2 of `docs/agent/long-horizon-goal.md`, and degraded-not-failed is
  invariant 2 applied to packaging. Agent-serving layer read at the object 12-03 (owner named it after the
  first study round skipped it — the row already said "closest distribution analogue" and it still did not get
  opened): tiered KV across a mid-conversation context change is its agent-readiness thesis, § Claude Code
  Optimization (real window reported so the harness auto-compacts + SSE keep-alive), one-click setup for eight
  harnesses from the admin dashboard, `omlx launch codex` with a resident-model catalog, Welcome three-step,
  one admin API under three skins, the env-var-forbidding knob code, named `patches/` per upstream fix,
  `dev1→rc1` tag channels. Full practice: `docs/agent/apple-product-practice.md` 7 + P8-P11. Its wire behavior
  already moved our 11-30 `metrics` ruling; the product was read only now. Standing ruling: not a concurrency
  baseline — product practice is what is borrowed.

- `lmstudio-bionic`. **No clone — closed app**, and it is the incumbent of our identity slot: owner ruled
  12-12 it is 同类产品, and the object convicted my first two reads (a `*` glob skips the dot-dir holding the
  engine `bin/`; runtime extensions live in the home dir, not the bundle). Read 12-12 from on-disk artefacts on
  this host: `/Applications/Bionic.app` v1.2.6+2 — `Resources/app/package.json` states `name:"lm-studio"`,
  author `team@lmstudio.ai` (Electron shell, 1.9 GB, engines under `.webpack-bionic/bin` + the 1.4 GB
  hidden bin); agent side closed and **not read** (app.asar unopened — unread stays unread).
Contains: the **multi-backend host shape**, measured in `~/.lmstudio/extensions/backends`: `llama.cpp` ×3
  versions side-by-side (2.84–2.86.1, dylibs incl. `libllm_engine`), `mlx-lm` 1.16.0, `omlx` 0.8.0 and `splash`
  1.8.0 as ~190 KB manifest shims whose engines ship as bundled Python runtimes (`splash-server` via
  `_amphibian/app-splash-mac26-arm64@19/bin/python`, `supported_model_formats: []` — it serves only its own
  artifacts, e.g. `models/incoai/Qwen3.6-35B-A3B-Splash`), plus ASR/TTS extensions and a 3.3 GB `vendor` runtime
  store. It **consumes the `omlx` row above** as a backend — the wedge this runbook plans for us, shipped for
  someone else.
Borrow: the pricing question it owns — "why not just Bionic?" answered by our measured rows (coding-loop board
  37/45 k=3 on our loop×engine, `scripts/eval/README.md` § Board ledger; external-harness wire consumption
  green, probe 64; GUI-first faces with ACP/wire/CLI). No code path exists to borrow (closed); the axis is
  product positioning + the host-knob taxonomy (per-backend version pin, manifest-shim pattern for
  python-hosted engines).

- `mlx-swift-examples`. Apple's example tree for mlx-swift (apps from MNISTTrainer to LLMBasic, plus
`Configuration/`, `Data/`, `Libraries/`). Named by the coverage gate 12-12 (on disk, no row since the clone
  arrived). The pin is `mlx-swift-lm`, not this tree; its axis is the **ladder of official examples** — what
  Apple itself considers the minimal correct shape for train/infer/VLM apps.
Borrow: reference for app-shape sanity checks only; nothing consumed. Row registered to close the gate's red
  (a named clone with no row is a hole in the instrument, not just in prose).

- `hermes-agent`. Agent-loop reference (#2 in the category: 257 756 stars, 5 714 commits in 14 d, 234 tags)
Contains: loop shape, tool-result handling. Second axis (10-28): the ops machine behind the number, 57 workflow
  files (itemised in `adoption-runbook.md`) and `SOUL.md` (the voice a user hears is not the discipline a
  session follows). Its
  `prompt-surface-diff.yml` renders, from production code, the system prompt and `tools[]` a stock install
  sends, per surface and model family, and a stale snapshot fails a test. Third axis, re-read 11-04 at mirror
  `9302ba9e21`: a **skills tier**, 44 under `skills/`
  against **141** `SKILL.md` under `optional-skills/` (re-counted 11-24 at local HEAD `39ca68b38f`; the
  11-04 read said 142 at mirror `9302ba9e21`; the delta is `optional-skills/yuanbao/SKILL.md`, moved out
  of core in `0acc079a01`), which "are not
  copied to `~/.hermes/skills/` during setup" and are
  reached by `hermes skills browse|search|install` (`optional-skills/DESCRIPTION.md`; the consequence is §
  Open's tool-surface row, not restated here). And a capability face that carries its own
  refusal boundary in frontmatter: `unbroker` removes a person's data from broker sites and states what it
  will not do. "does **not** defeat anti-bot systems, does **not** act on anyone without recorded consent,
  does **not** remove public records" (`optional-skills/security/unbroker/SKILL.md:23-24`).
Borrow: consumed; `prompt-surface-diff` is the pattern § Documentation Map would use *if* the owner quotes the
  red it must catch. The gate layer is frozen, so it is a named pattern, not a task. The tier is an axis with
  a consumer today (our one published skill, `skills/ocoreai/`), the refusal block is invariant 2 as shipped
  product copy rather than a guardrail.
Re-anchored 11-20 (the corpus-wide cite sweep found the named file gone): the standalone
  `prompt-surface-diff.yml` no longer exists. The machine is now the committed snapshot
  `tests/fixtures/prompt_surface/` rendered by `scripts/ci/prompt_surface.py`, its blocking seat is
  `tests/ci/test_prompt_surface.py`, and the PR summary rides as a step of
  `.github/workflows/repo-guards.yml` (python lane, advisory-only comment; the test is the red). The
  row's reading. A stale snapshot fails a test. Survives the rename intact.

- `ollama`. Go server; the root pin files `LLAMA_CPP_VERSION=b11963`, `MLX_C_VERSION=57731b00e8…`, both
  changed since the 11-02 read while this row still quoted the old values (see § How to use 3)
Contains: two engine families (llama.cpp + MLX C) behind one local API, each pin versioned separately. The
  closest published analogue to our MLX + CoreAI dual path, and (mirror `e9fde36d`, re-read 11-04) a local AR
  server shipping the Jev axis as `/v1/systemone` (`api/client.go:449`) on an engine-internal
  `ScoreRequest`→`ScoreResponse{Logits}` lane whose question order is load-bearing (`systemone-decisions.md`
  § Shape C).
Borrow: consumed for the lane shape (stars: the runbook's leaderboard); the published-logits seam stays the
  owner call. Their lane proves it possible, it does not make ours exist
Re-checked 11-20 against our own tree (the self-research convicted this sentence's half): the decisions
  lane does now exist here, `POST /v1/decisions` ships behind `DecisionsHandler` with
  `DecisionsContractTests`, probe 49 and its openapi entry. While the published-logits seam
  (`/v1/systemone`-shape) has zero routes, measured. The logits half of this sentence stands; the
  "does not make ours exist" half was overtaken by our own code.

- `llama.cpp`. **the corpus's deepest evolution record, and the tree both rows above now consume**: 12 174
  commits since the squashed `2023-03-10 Initial release`, 8 383 tags, 700 commits in 30 d. Cloned here since
  the corpus began and unregistered until this 11-06 read, which is this row's only sin
Contains: depth-after-early-bet, all commit-dated: grammar sampling 2023-07-23 (`#1773`), json-schema-to-grammar
  2023-08 (`#2588`). Constrained decoding four and a half months after first release; IQ2_XS 2024-01-11
  (`#4856`); speculative refactor 2024-11-25 (`#10362`); MTP is a flipped-tensor-option 2025-09-30 (`#16359`) →
  first-class spec support 2026-05-16 (`#22673`) → still the hottest sub-axis 11-05 (recurrent-model conv
  snapshots `#31660`); tool calling is a **Peg grammar** now (rules named by index `#30088`, `chat-peg-parser`
  `#29942`). The rival road to our `Parsers/*`: grammar, not marker literals; JSON schema got an internal IR
  (`common_schema`, `#28736`). The motion sits on the product face: `tools/ui/` broke out 2026-05-16 (`#23064`),
  tool calls ride `/v1/realtime` (`#31287`), the hottest dir over 6 mo is `tools/` (6 171 touches) over `src/`
  (2 551); AGENTS.md revamp landed 2026-10-04 (`#29656`). The 2023 engine wrote its agent-contributor rules
  3.5 years late too.
Borrow: axes, no consumption. The MTP absorption cadence (8 months from "tensor optional" to "first-class
  spec") is the honest timescale for any engine absorbing a new head, ours included; the Peg road is worth a
  re-read before `Parsers/*` grows again (§ Documentation Map prices the marker literals).

- `mlx-serve`. **the closest whole-product analogue to our own sentence** (audited 11-04 at `8d82ebe2`,
  re-read at `6b39f8b8` the same day. Three `docs/reference.md` numbers moved +1, no claim did; 388 commits
  in 14 d; Zig engine + SwiftUI app): "chat, coding agents, images, video, music, speech and 3D.
  One native app and one local server that speaks the OpenAI, Anthropic and Ollama APIs. It runs offline,
  needs no Python and no account" (`README.md:5`), on five engines (`src/engines/*`, ane among them) behind ~40
  model-family plugins (`src/plugins/`) and one SDK (`src/sdk/`).
Contains: the convention that a behaviour claim ships as a committed shell probe (the rule behind
  `scripts/probes/`); **native MTP with a runtime acceptance gate**. Speculation stops mid-decode once
  per-draft acceptance falls under break-even and stays off for the request (`docs/performance.md:15`, `:20`);
  a **shipping ANE lane**. Dense Qwen packs entirely on the Neural Engine to 64K contexts across an Ultra's two
  ANEs, a model it cannot run or a load that does not fit serving "on the GPU, logged by name" (`docs/cli.md:76`,
  `docs/reference.md:441`, `:451`); head-to-head decode numbers against LM Studio, oMLX and MTPLX **on those
  trees' own checkpoints**, each on its shipping defaults, so there is "no best-config collapse"
  (`docs/performance.md:9`); and contracts it declares unverified for its embedded engines
  (`docs/known-issues.md:46`).
Borrow: what it does *not* do is the surviving wedge. It hosts Claude Code and Codex rather than *being* the
  agent (`README.md:49`), pastes a screenshot instead of capturing the screen
  (`../references/mlx-serve/app/Sources/MLXServe/Views/ChatView.swift:3472`; no `ScreenCaptureKit`/`SCStream`
  symbol in its `app/Sources`. Absence of symbols, not a run), and its ANE lane **refuses grammars and forced
  tool calls by name** (`docs/reference.md:454`). The part-by-part verdict is `long-horizon-goal.md` § Rung
  zero 4's. One home; this row holds the axes.

- `Rapid-MLX`. **the 28th tree, and the one that ships our own sentence** (`raullenchai/Rapid-MLX`, Apache-2.0,
  Python engine + a 332-file SwiftUI app; 4 097 stars api.github.com 11-04, created 02-25, HEAD `8178a75`
  11-03, 405 commits in 14 d, **290 tags**). Its first screen is
  an agent launch, not a model: "Run Codex, Claude Code, OpenCode, Pi, Hermes, Crush or Goose with a local
  model on Mac: `rapid-mlx launch <agent>`" (`README.md:7`), over "OpenAI- and Anthropic-compatible LLM
  inference server for Apple Silicon, built on MLX, focused on reliable tool calling for coding agents"
  (`README.md:13`).
Contains: (1) **the harness side, built**, 17 configs in `rapid_mlx/agents/profiles/`, **ten of them trees this
  file tracks**, nine isolable (`isolated.py:23`) applied through a setup **plan with a diff** (`setup.py:83,332`
. The `--remove` flag this row cited died there; re-anchored 11-06), merge-safety rule in
  `config_merge.py:1-15`, and each writer **fits the window to the agent's own compaction rules**. Claude Code's
  autocompact buffer, Codex's `effective_context_window_percent`, OpenCode's `limit.output`, Hermes' 64K/128K
  (`context_budget.py:1-21`); a base-URL config alone mis-promises the context. (2) 29 tool-parser modules with an auto-detect fallback (`rapid_mlx/tool_parsers/`)
  against our `Parsers/*`. (3) spec decode as data, `spec_decode/{capability,registry,report}.py` over `mtp/`,
  `dspark/`, `speculative/{native_mtp,dflash,ddtree,suffix_decoding}` and a `tensorfold_*` family. It *consumes*
  a comparator of ours; "Registry flags are recommendation evidence… runtime preflight owns compatibility"
  (`spec_decode/capability.py:4-6`). (4) **a benchmark as a contract**. Immutable versioned
  protocol files, one JSON-Schema record, runs kept local until an explicit `share`, unobserved settings
  recorded `unknown` and "never guessed" (`community-benchmarks/README.md:54`), never-sent list (`:59`). (5) it will not grade what it cannot confine
  (`scripts/benchmark_glm53_real_tasks.py:226-228`; axis: § *Where the field confines a child*). (6) a single
  `AGENTS.md`, 258 lines, 13 688 B, the only one in 4 271 files, re-measured 11-06. Now a **ruleset aimed at
  coding agents**: plan-before-edit with scope-escalation to the tracker, a PR skeleton whose required
  Why/Non-goals/AI-assistance disclosure gates review, "distill findings instead of committing raw agent
  transcripts", and never naming another project as a change's inspiration (bytes: consensus § The injected
  ruleset).
  (7) a computer-use lane, shipped: `rapid_mlx/computer_use/{perception,ax_driver,backend}.py`
  behind `routes/cua.py`, where every element gets a session ref bound to the live AX element (`CFEqual`) and an
  action naming a ref from a stale observation **is refused**, one run at a time because the AX/CGEvent computer
  is a shared resource, with an explicit approval endpoint (`docs/engineering/decisions/
  2026-10-02-cua-hands-background-input.md`: hands that drive a window without taking the user's cursor).
  (8) **its own agent, with hands**, 12 tools at `chat_runtime/tools/__init__.py:318-331`: `read_file`/`grep`/
  `glob`, then `write_file`, `patch`, `terminal`, `execute_code`, `delegate_task`, web and weather, each with a
  risk class that debits the context budget (`bounded_result`, `:70,81`; the axis is § *One more thing the field
  measures that we do not*), **on by default** (`action_policy.py:26-30`), whose docstring draws its own line:
  "Deterministic approval heuristics, **not an OS sandbox**" (`:3`). Served on the wire by `routes/agents.py`;
  tool calls are grammar-constrained from `tools` + `tool_choice`. "STRUCTURALLY GUARANTEES" the name exists and
  the schema holds, "only the FORM of a call, never the decision" (`api/tool_grammar.py:1-8`).
Borrow: **no home here today** on four axes. The reversible harness profile (11 of 12 serving trees ship
  theirs: § *The harness side…*), a machine-readable eval record with an immutable
  protocol (`scripts/eval/` has neither), confinement at the child boundary, and risk-classed context debit.
  Against `long-horizon-goal.md` § Rung zero 4 the corpus's hardest read. Agent, screen input, speech both ways,
  image, video, MCP, constrained tool calling; two of that rung's three parts do not survive it (verdict: the
  rung's, re-measured 11-04). What it does not hold is the *shape*: an app
  bundling a Python sidecar is not one binary, and no ANE lane exists in the tree.

- `harness2`, `google-research/harness2`, Python agent harness (`dependencies/ASSETS.json` path→sha256,
  `scripts/check_provenance.py` exit 1 on any changed or missing asset, `dependencies/PINNED.md`); 21 commits,
  17 of them on 11-01. Re-read at mirror `6868817`
Contains: **release-asset provenance**. Every redistributed file pinned by digest in a committed map, with a
  checker that fails on drift. Second axis, new since 10-20: **a day spent making grades unforgeable**,
  incomplete judge output stays *unscored*, not failed (`1f8e95e`); two fenced verdicts in one reply are
  rejected, not first-parsed (`591554d`); a judge exception leaves the grade ungraded (`0865e63`); a runner
  that kept any attempt with a non-empty output dir let "the improver, composer and reflection … read a run
  that looked as if the agent chose to stop" (`6868817`. It appends one error event, and records exit 124 as
  the time limit, `-9`/`137` as SIGKILL). `0a40ff8`: nothing recorded *which task* a cached rollout answered,
  so editing a task's instructions under the same id let resume pass the old answer off as a completed result.
Borrow: consumed. Adopted as manifest schema 2 (`pin` + `licenseSha256` + `verifiedAgainstPin`, `vendored[]`)
  in `docs/agent/third-party-notices.md`. The second axis reads as **two confirmations and one gap**: our board
  digests the task bytes and the tool declarations into its conditions line and refuses to compare across a
  difference (`scripts/eval/_conditions.py:46-57`), writes the wire's own `finish` word beside every task
  (`scripts/eval/_eval.py:349`), and never resumes a scored run, so `0a40ff8`'s class cannot arise here. The
  gap is `742d48f`, whose subject is the finding: "Every launcher except the improver passed the whole host
  environment to agent subprocesses, keys included". This cell read 11-04 and our half went stale: every
  launcher now starts from `ChildProcessEnv` (re-measured 11-25 across all eight `Process()` sites under
  `Sources/` — each sets `environment` from `sanitized()` or, for `connect`, `removingSecrets` keeping the
  caller's contract keys), the policy pinned to exact values by `ChildProcessEnvTests` since 11-18. The open
  MCP row in `open-items.md` beside it is file/network confinement, not env.

- `TensorFold`. Zig engine, "Metal or CUDA kernels directly" (`README.md:4`; `zig/`, `app/`, HIP docs),
  4 002 commits in 14 d re-read 11-26 at `f36acccd` (1 843 at the 11-04 read). Its axis is **invariant 1 as a
  user-facing artefact**: the **receipt**, a portable evidence record a measurement travels in.
Contains: `docs/receipts/` holds 16 bundles (MTP chain, KV pages, drafter counts, per-device), each naming its own
  pinned commits (`README.md:221`); a receipt carries hardware and attempt rows and **never** prompt text,
  output, machine names, serials, addresses or local paths (`docs/community-benchmarks.md:16`); a run whose
  reply cannot qualify is still written, "with null fingerprints and exit status 1" (`docs/cache-benchmarks.md:69`);
  draft counts stay local because the published board has no field for them, "since equal timings do not" prove
  a drafter ran (`docs/community-benchmarks.md:16`); a claim from a stale device says "have not been reproduced
  on the maintained tree" (`docs/WINDOWS.md:6`). Second axis, measured 11-26: it **serves `qwen4_exp` on
  Metal** — the architecture our pin lacks. `zig/src/families/flashnext/` reads the checkpoint's `indexer_*`
  budget (`config.zig:242-246`), gates the host-backed PLE by name (`--ple-on-ssd` requires `qwen4_exp`,
  `zig/src/core/engine_api.zig:243-244`) and ships the native MTP head with bit-exact depth parity; the M5
  Ultra numbers under its CHANGELOG 1.3.5 (`#4964`) are the tree's own receipt, not a measurement here. The
  consequence is ruled in the open-items Pin-1 row, not restated. Third axis: its agent front door ships as
  text — the README sends a coding agent to `docs/recipes/SKILL.md` ("Building with a coding agent?"), a
  Claude Code guide for a local server and its prompt prefix landed 11-25, and the install verbs are `brew`
  + `pull` + `serve`.
Borrow: the shape, not the machinery, `scripts/eval/`'s run dirs are evidence but not a *portable* one, and
  nothing here publishes one. Named pattern only: the gate layer is frozen (10-28), and a published receipt
  needs a consumer that exists today. The contributor skill is rung 6's front door at a tree on our die,
  priced as the same named pattern, not a task.

- `Strata`. Local-AI product: desktop app, agent terminal, C++ engine across CUDA/HIP/SYCL/Metal, and the
  closest *product* shape to ours in growth terms, 34 577 stars in 34 days (1 016/day; 2 381 commits in 14 d)
Contains: `launch --plan` prints a multi-GB mutation before doing it, then exits untouched
  (`docs/TERMINAL_LAUNCH.md:110`); engine packages carry a manifest `engine_component.py` checks before start
  (`packaging/ENGINE-COMPONENT.md`); installers fetch the engine for the GPU present. Read again 11-04
  (2 049 commits in 14 d, 71 tags): "No account needed" (`README.md:25`), and it **hosts** the harnesses rather
  than being one. "Claude Code · Codex CLI · OpenCode · oh-my-pi · pi.dev · Hermes Agent · OpenClaw" behind
  `strata connect` (`README.md:168`); the built UI ships with an isolated **simulated-data preview** a stranger
  can open with no model resident (`apps/host/README.md:10`); and a README whose status claims went stale was
  *demoted*, not edited. Kept as `docs/README-historical.md`, labelled historical (`apps/host/README.md:12`).
Borrow: consumed for the dry-run (`Models/ModelDownloadDTO.swift` `DownloadPlan` + probe 36). This row's other
  half. "integrity checking of runtime-fetched artefacts is still open". Was stale as written; the honest
  shape is **route-named**. Bytes we fetch ourselves are re-hashed against the digest the hub declared (size
  compare when it declares none; a cache hit is trusted as found, the trade ollama takes), pinned by
  `DownloadIntegrityTests` + probe 43, `Models/ModelScopeDownloader.swift:1136-1144`, compare at `:1165`.
  What is genuinely open is the `hf:` route, where the bytes arrive through upstream `HubClient`
  (`Engine/MLXBridge.swift:33-34`), whose file record carries an ETag for caching and no weight digest
  (`.build/checkouts/swift-huggingface/Sources/HuggingFace/Hub/File.swift:11`). § Upstream's to carry, not a
  second local hasher.

- `MTPLX`. MTP speculative decoding for MLX
Contains: MTP drafter/acceptance behaviour against our `_runInferenceWithMessages` →
  `generate(::mtpDrafter:)` path, and a per-seat memory policy: `ee9cca4f` prices a family's prefill from
  measurement (MLX peak over each chunk's end state, reset per prompt) and narrows the width before refusing.
Borrow: consumed. Pricing from measurement landed as `Engine/KVCacheResidency.swift` + probe 35 (bytes read
  off the cache, not a constant); narrow-before-refuse still has no ocoreai seam
Re-read 11-20 at `eb580fce`, which convicted this row of more than staleness: the tree is now a product
  shipping the flagship. First screen "The fastest way to run Qwen 3.8 on a Mac", Qwen 3.8 Flash Next
  125B-A6B on native MTP (`README.md:5,15`), a receipts board with a version/machine/date on every number
  (`:19-36`), and its own honesty line at its version boundary: the image path rides the compiled verifier
  while "that sampled comparison has not yet been repeated for images" (`:34`). Our pin's inability was
  re-measured the same day (`qsa`/`ngram` zero times in the built checkout). The gap and its owner decision
  keep their one home in the `Qwen3.8-Flash-Next` row; this row's addition is the "a small tree ships it" pressure.

- `vllm-metal`. Metal backend for vllm
Contains/Borrow: touched, mostly out of stack for a Swift-native engine; where the Jev axis was first
  found named (`docs/structured_decisions.md:3` → `systemone-decisions.md`).

- `openclaw`. **the #1 repo in this category on GitHub** (393 709 stars 11-02, launched 2025-11-24 at
  1 163/day), TypeScript + 1,596 Swift, and not
  even the only native Apple app here (mlx-serve, MTPLX, omlx ship `@main … App` shells and all four gate their
  GUI harder than we do; `Rapid-MLX` ships a fifth behind an explicit `main.swift`
  (`apps/rapid-mac/Sources/Rapid/main.swift:7`). A hand-typed list, so read it as a floor, not a census). What its headline is made of. First-screen privacy contract, install machine,
  appcasts, channels, skills. Is itemised in `docs/agent/adoption-runbook.md`; it also states the
  load-bearing line for our wedge: local models are **plugins it swaps**, not a rival it builds. Two of its
  120 workflows have no analogue here: `maturity-scorecard.yml` publishes a maturity score generated from
  committed QA evidence as a PR diff. The score moves only by measurement; `update-migration.yml` exercises
  a user's stored config across the upgrade. Our persisted keys declare their scope (§ Working here in
  `AGENTS.md`) but nothing proves they survive one. Iteration shape: `docs/agent/competitor-iteration-paths.md`.
Borrow: consumed. Adoption machine audited 10-28 (`docs/agent/long-horizon-goal.md` § Rung zero)

- `splash`. **Our product twin, not a "Python MLX server" — the row mislabeled it for months and this is now
  read at the object (12-03).** Promise: a local inference engine for Apple silicon that runs coding agents and
  OpenAI/Anthropic-compatible applications on one Mac (spec decode, Metal kernels, memory planning, vision,
  built-in chat page). Delivery machine: `app/` a Swift package with Tests; `install/` an engineered module
  family (assembly/cached/clients/families/gguf/hub/launcher/local/models/paths); dmg-drag + `brew install
  incoai/tap/splash`; first run downloads model+draft and prints `Ready`; each harness arrives as a product
  verb (`splash codex|opencode|claude|hermes|pi`); README carries the model × draft table; 9 296 doc lines
  incl. `docs/internals.md` (4 091: weight load, kernels, sparse attention, ANE prefill, residency/KV,
  admission/eviction, disk tier, failure traces) and a `SECURITY.md` with a plain threat model. Practice home:
  `docs/agent/apple-product-practice.md` 5-6.
Contains (consumed earlier): the usage identity a client sums, `count == input + cache_read` (`:889`), and the
  keys a face must leave absent when it measured no creation.
Borrow: consumed (`AnthropicCacheUsageTests` + probe 22); product-shape borrows ride P6.

- `codex`. Comparator, not authority (owner's ruling 11-03; the policy is root § Upstream 5), Rust. Worth
  copying: how a first-party agent documents itself, 131 273 stars on an **81-line README**, because the
  surface lives in `docs/` (`agents_md.md`, `skills.md`, `execpolicy.md`, `sandbox.md`, `slash_commands.md`,
  `install.md`), with install by script, npm and cask (`README.md:19`, `:47`) and 3 441 B of guides against
  our 21 453 B root.
Contains (11-04): an axis the 81-line README cannot show, `codex-rs/guardian-context`, "shared context sections
  for synchronous Guardian review and asynchronous scoring", where **a contributor that fails aborts collection
  rather than returning partial context** (`src/lib.rs:5`), contributors declare their scope once, and hosts own
  admission/compaction/lifecycle; the section set carries authorization truth (`RootConversationSection`,
  `TrustedUserAnswersSection`) and its own budget module. Fail-closed context assembly is invariant 2 applied to
  the prompt, and it is the one part of this tree worth reading again.
Borrow: the README is a signpost, not a manual; ours is a manual, and this file's header is that finding
  measured on ourselves. Owner ruled codex an ordinary comparator on 11-03 (§ Upstream 5), so this is a
  registered axis, not a debt.

- `mlx-swift-lm` (pin 1) and `coreai-models` (pin 2). Engineering consumption is § Upstream 1–2; the practice
  axis is in both and missing here: **the repo ships the skill that teaches an outside agent its API**,
  `mlx-swift-lm/skills/` + `skills/README.md` (install steps for another vendor's agent) and
  `coreai-models/skills/skills/{working-with-coreai,model-authoring,model-compression-exploration}`, packaged for
  **two** hosts, `skills/gemini-extension.json` and, re-read 11-09, its own `.claude-plugin/marketplace.json`
  (`owner: Apple`; 5 of the 40 trees here ship that manifest).
  `mlx-swift-lm/AGENTS.md` carries the AI-usage policy
  with scripted refusals (`:5`, `:24`. Draft a PR description yes, open the PR on the author's behalf no).
Borrow: a published skill for `/v1` is rung 6 of `docs/agent/long-horizon-goal.md`; the policy belongs to
  `CONTRIBUTING.md` when outside intake exists to apply it to

- `goose`. Rust agent platform; `crates/goose-{context-management,download-manager}`,
  `ui/{desktop,goose-acp}`, `agent-client-protocol = 2.2.0` (`Cargo.toml:23`). Product-position threat
  assessment 12-04 (owner's second "好好学学" forced the object read): the NEAREST neighbor to our identity —
  agent product + desktop + CLI + ACP backend + in-process local models (`providers/avian.rs`,
  `local_inference.rs`, GGUF without a separate server) + `oi-kit` kit seam. It lacks: native Apple shape,
  per-checkpoint measured verdicts, ANE/CoreAI, eyes/ears feature families, the regime. Our differentiation
  must name exactly that intersection (`docs/agent/apple-product-practice.md` § What ocoreai IS, corrected
  shelf + practice 8). An earlier draft here said "goose = no engine, cloud-first" — convicted at the object,
  retired.
Contains: ACP as a third surface (editors as clients); compaction as its own crate
  (`context-management/lib.rs:49`). Downloads are *not* a gap, `Models/ModelScopeDownloader.swift` resumes
  on Range + If-Range identity. Third axis, read 11-04 at mirror `461285bbf`, unregistered until now:
  **`crates/goose-local-inference`**. Our dual-engine pool in another stack, with three decisions we have not
  made. `llamacpp` and `mlx` sit behind one trait whose contract includes `available_memory_bytes()`
  (`backend.rs:33`, `:49`), so memory truth belongs to the backend that owns the allocator, not to a router
  reading OS counters; `compact_tools_json` hands a prompt **name + description and no parameter schema**
  (`tool_parsing.rs:4`); and a model without native tool calling gets an emulator path whose fences include
  on-demand discovery (`list_functions`/`get_function_details`, `tool_emulation.rs:5`, `:62`), so the schema
  arrives for the tool asked about rather than all 40 up front. Its honesty is written at the seam: history
  entries the emulator syntax cannot represent are "silently dropped" (`lib.rs:613`).
Borrow: ACP is a new core surface (ladder rung 6) ⇒ an owner call, not an audit. The three are **axes, not
  debt**: no `BackendProtocol` here by decision (root § Architecture), `tools[]` carry schemas because the wire
  promises them (`ToolCallWireContractTests`), and deferred tools already have one home (`pi`'s `tool_search`,
  § Open's tool-surface row.
Re-anchored 11-20 at `3b3d838ed` (the corpus-wide cite sweep): the tree rebranded. First screen is now
  "Open Intelligence Kit (oi-kit) and goose", and the three cited crates are renamed
  `crates/oi-kit-{context-management,download-manager,local-inference}`; the axis verdicts stand, the
  `goose-*` paths in the row above read against those. `agent-client-protocol = 2.2.0` still sits at
  `Cargo.toml:23` verbatim (measured).

- `opencode`. TypeScript monorepo; `packages/{protocol,schema,httpapi-codegen,http-recorder,session-ui,desktop,tui}`
Contains: contract-first wire. The HTTP API is a spec and the SDK is generated from it
  (`packages/httpapi-codegen`), which is how a server project ends up inside other people's products, and
  **cassette replay** (`http-recorder/README.md`: record real HTTP once, replay it). The axis our harness lacks. Second axis (10-28;
  222 385 stars, 1 126 commits in 14 d, 1 156 tags): the intake and rehearsal-release machine (cites:
  `adoption-runbook.md`).
Borrow: consumed; replay is for harness regressions, never for capability claims

- `pi`. TypeScript monorepo, 11 packages (`agent`, `coding-agent`, `codemode`, `durable`, `evals`, `mcp`,
  `tui`); the leanest injected surface in the set. One 8 845 B `AGENTS.md`, no area guides (118 294 stars)
Contains: **deferred tools**, `tool_search` ranks them with BM25 and loads matches into the conversation's
  `modelTools`, so a loaded tool stays offered after compaction
  (`packages/durable/src/tool-search/tool-search.ts:1-13`); **code mode**. Tools called from a program rather
  than a JSON call (`packages/codemode`); a **faux-provider** suite whose package rule is "No real provider
  APIs, keys, or paid tokens" (`packages/coding-agent/test/suite/harness.ts`); **docs-lift evals**. Each case
  runs in isolated `without_docs`/`with_docs` containers and reports lift (`packages/evals/README.md:1-14`):
  that tree *prices* the instructions it injects.
Borrow: consumed. Three of those are § Open items in `AGENTS.md` (per-turn tool surface, scripted engine,
  docs lift); shipping less, honestly, is how the category's #5 got there

- `deepseek-harness`, `deepseek-ai/deepseek-harness`, TypeScript, developer preview since 2026-08-13:
  **263 687 stars in 76 days** (api.github.com 10-28, 3 469/day), the fastest mover here and the tree that
  falsified the ladder's growth ceiling (`long-horizon-goal.md` § Rung zero). Its tracker is **off** at 263 k
  (`has_issues: false`, Discussions on) while intake and review run as *code with its own tests*:
  `.github/issue-management/{policy,rules,lifecycle}.mjs` + `policy.test.mjs`, and
  `.github/review-ownership/approval-policy.json`. Reviewer **weight** from blame ownership, points
  delegable, published by `weighted-approval.yml`. Four axes, all new to this corpus: (1) **the injected
  corpus is a tested surface**, `snapshots/session/agent-instructions-budget*/` pin sessions whose
  system prompt states its own budget (fixture text quoted 10-28; `pin: true`), so what a budget
  drops is a fixture a reviewer diffs and the model is told; (2) **oversize is
  refused, never truncated** (`docs/config-catalog.md:378`, re-anchored 11-04. It was `:359` at last read) and
  every result view carries `truncated`/`total`
  "so a UI never presents a partial result as complete" (`docs/subsystems/tools.md:623`); (3) **a translation
  mirror is a record**, `README.i18n.yaml` pairs each heading's en/zh block by hash outside code blocks and
  re-records with one command, while our P18 mandates one zh mirror and pairs nothing; (4) the first screen
  names the preview and the danger (`SAFETY.md`, `BENCHMARK.md`; § The first screen in the runbook).
Borrow: consumed for the honesty gap in `docs/agent/open-items.md` (our injector drops the tail silently at
  `Sources/ocoreai/WorkspaceContext.swift:229`). Policy-as-data and the pairing record are named patterns, not
  tasks. The gate layer is frozen (10-28), and a new check owes the red it was sampled against.

- `claude-code`. First-party CLI ledger, registered 11-02 on the owner's word (154 258 stars api.github.com,
  ~257 release objects; its 1 130 515 B `CHANGELOG.md` is a product-behaviour diary. Every Fixed line an observed defect)
Contains: invariant-2 copy as shipped (`CHANGELOG.md:687` failed search ≠ empty search; `:272-273` rewind copy
  over-promising), the dated-deprecation format (`:11`), stall/steer vocabulary beside our terminal-word § Open (`:36`, `:429`).
Borrow: live tracking axis. The track/mine/verify loop and last-read marker live in CHANGELOG 11-02(112); it shows
  field alignment, never behaviour (our gates keep that job). last-read `v2.1.318` (mirror `90380ef`)

- `claude-skills-official`, `anthropics/skills`: the reference skill implementation (19 skills, template, spec
  → agentskills.io); registered 11-09, present unread before. The `llm.cpp` sin. A skill routes on
  `name`+`description` and nothing else (`../references/claude-skills-official/README.md:86-90`; survey of the
  19: `license` 17/19, else nothing), and the channel is a `.claude-plugin/` manifest.
Borrow: consumed 11-09. The survey sent our unread `triggers:` list into `description`, pinned by probe 39
  §0b; verdicts and cites: CHANGELOG 11-09

- `claude-plugins-official`, `anthropics/claude-plugins-official`: the curated Claude Code catalog (41 plugins,
  14 vendor entries); registered 11-09. Entries arrive `git-subdir`-pinned by `ref`+`sha`, renames ship as data,
  sha and `owner/repo#tag` are honoured by the harness (`../references/claude-code/CHANGELOG.md:8690`, `:9281`),
  and `claude plugin validate` is the offline artefact gate (`:4610`).
Borrow: consumed 11-09. Versionless `.claude-plugin/` manifests plus the validator's own prescribed install
  line; verdicts and cites: CHANGELOG 11-09

- `qwen-code`, `Qwen-Coder/qwen-code`, TypeScript coding-agent CLI, registered 11-03 (mirror refreshed 11-04 to
  `35aa4b76ae`, 689 commits in 14 d); peer of `claude-code`/`codex`/`opencode`/`goose`/`pi`
Contains: **the computer-use axis as a vendored dependency**, `packages/cua-driver` is a vendored Rust CUA
  runtime whose MCP interface "exposes 19 Computer Use tools", plus a one-shot CLI and in-process Python/TS
  SDKs, with the upstream snapshot in `.vendored-from` and every local difference written in
  `.vendored-patches.md` (`packages/cua-driver/README.md:4`, `:8`, `:147`). A *patch ledger* beside our
  per-file-header baseline + `make drift`; the same problem, one home each. Its hottest directory is a hosted
  control plane (`packages/managed-agent-server`, 3 357 touches in 14 d): loopback by default, and "with the
  default `auto` mode a non-loopback address refuses to start" (`README.md:15`), the CLI fetching a server JAR
  into "the verified versioned cache" (`:25`).
Contains (11-03): the trust axis written down the day it landed, `Config.isExplicitlyTrustedFolder()` separates
  *folder trust* from *authorisation to run what the repository supplied*: project skill/subagent hooks,
  project skill permission grants and workspace `.lsp.json` commands need the affirmative signal, an IDE
  denial wins, disabled trust denies, a lost signal cannot leave grants alive through the legacy default,
  and only the loader. Never the JSON. Decides whether a config came from the workspace
  (`docs/design/2026-11-03-project-execution-trust.md`).
Borrow: axis, **no home here today**. Measured absence: disk skills load only from the directory the
  caller hands over and the app hands `nil` (`Skills/SkillRegistry.swift:65`, `App.swift:391`), the three
  skill tools are read-only (`Tools/BuiltInTools.swift:73,111,142`), and an MCP command reaches a process
  only through an endpoint built in-process (`MCP/MCPBridge.swift:941` → `MCP/MCPStdioClient.swift:247`).
  Re-read this entry the day we add workspace-scope MCP, hooks or skills.
Contains (11-09): **a write gate on its own self-modification surfaces**. The acceptEdits fast-path exempts
  its config/skill/hook/command/MCP filenames and persistence paths, and a `permissions.allow` rule resolving
  to one of them is **re-checked through the classifier** so an allow rule on `Bash(*)` cannot silently become
  permission to rewrite the agent's own settings (`docs/users/features/auto-mode.md:18-21,63-68`; profile
  writes are self-modification too, `docs/design/fork-profiles.md:51-53`). The same move our
  `autoloop-protected.txt` makes. Goalposts leave the default-approve path. Run as a product rule, not a
  loop veto.

- `FreeHand`, `microsoft/FreeHand`, Python agent harness, registered 12-09 (arrived on disk 12-09, HEAD
  `114545c`; api.github.com: 8 587 stars, pushed 2026-12-08; arXiv 2612.02442, Microsoft AgentOpt series).
  **Object read 12-10 at disk HEAD `ee2e106`** — all three first-screen claims verify at the object: the runtime
  description is 202 words (`wc -w src/freehand/prompt.md`), the tool surface is exactly one `bash`
  (`runtime/agent.py:298-321`, `TOOLS` a module constant; MCP never joins it — their `AGENTS.md:38-39` quoted
  below holds in code), and context self-pruning is a mechanism, not a slogan: `transcript.json` **is** the
  context, the harness writes it after every turn (`agent.py:998`), SHA-detects the model's edits and adopts
  them keeping the mid-turn tail (`load_transcript_if_edited`, `agent.py:1007-1046`, per-edit token estimate
  journaled), makes an edit "last good" only once the API accepted it (`agent.py:1003-1005`), and on a provider
  rejecting edited history (tool-pairing validation, `rejects_transcript_edit`, `agent.py:560-577`) restores
  last_good quoting the API's own error verbatim (`agent.py:1732-1742`). The five-benchmark/three-model-family
  win over Codex, Claude Code, Gemini CLI, OpenCode, Pi and DeepSeek Harness stays the tree's reported claim
  (README.md:159-179; Harbor runner, `docs/benchmarks.md`) — not re-run here.
Contains: **the counter-thesis to our harness surface, priced with receipts** (as first-screen states it):
  a ~200-word runtime description (`src/freehand/prompt.md`), **one** `bash` tool, and the model prunes its
  own context — against "dozens of pre-designed tools" and "automatic compaction at a fixed threshold"
  (`README.md:31-32`, `:141`, `:143`). Its own honesty clause: preset workflows "pay off when the model can
  make them well: with weaker models, traditional harnesses still do better" (`README.md:20`) — the
  checkpoint-quality split our own board measures, stated as a product line. Per-turn meter of context size,
  tokens with the cached share, cost and elapsed time (`README.md:150`). Engineering shape: the runtime is
  stdlib-only and must import on Python 3.9 because it is copied into benchmark containers (`AGENTS.md:32-34`);
  MCP servers are "reached from bash; they are never turned into tools of the model" (`AGENTS.md:38-39`) —
  the inverse of our `tools[]` wire contract, which carries schemas because the contract promises them.
  Compaction is where the design splits, and the split is the datum: `runtime/compaction.py` is **adapted
  from pi-mono with attribution** (`compaction.py:3-5`) and ships **disabled** (`DEFAULTS enabled: False`) —
  yet an overflowing turn still force-compacts at the window's edge as a last resort, the reason stated in
  the code: "a turn that overflows is lost anyway, and a model that keeps its own context short never gets
  there" (`compact_context(force=True)`, `agent.py:1394-1409`; overflow detection is provider-error
  pattern-matching, `compaction.py:251-261`). Policy-triggered only when the person opts in; failure-triggered
  always. Per-turn telemetry (turn, context size, tokens, cost, elapsed) is ON by default (`agent.py:214`,
  `:1848-1852`); a turn ends on a reply without a tool call (`agent.py:1683-1686`).
Borrow: **the counter-thesis is frontier-conditional, and the tree's own numbers say so** — on lower-tier
  models the order reverses (Terminal-Bench 4: Codex 34.9% vs FreeHand 29.2%, Claude Code 41.6% vs 34.9%,
  DeepSeek Harness 28.9% vs 23.8%; README.md:181-184: "Freehand is built for frontier models; with a smaller
  model, that model's first-party harness may serve you better"). Our `SystemPromptBuilder` + declared
  `tools[]` (≈20 distinct names measured 12-10, plus the curated/dynamic surface) are exactly the shape this
  tree claims holds *frontier* models back — but our wedge regime, local open models (LFM3-1.7B, Qwen3.6-35B),
  is the region where their data puts structured harnesses ahead: positioning verification, not an absorption
  target. Pointer correction: `docs/benchmarks.md` (24 lines) carries Harbor run mechanics only — the ablation
  design lives in the paper (README.md:186), so a future prompt-diet proposal reads the paper, not that file.
  Recorded axes, no home today (§ Adoption freezes new surfaces): policy-vs-failure compaction triggers for a
  future `ConversationCompaction` decision; per-turn cost telemetry as an agent-facing prompt surface; and pi
  confirmed teacher-of-teachers — FreeHand adapted its compaction with attribution, the field running the
  lifecycle this tree runs.

- `cline`. **the 27th tree: cloned here since the corpus began, never registered until 11-04** (the row that
  falsifies this file's last completeness claim. § *How to use* 2). TypeScript monorepo, 71 277 stars,
  82 commits in 14 d against **855 tags**, four publish legs (`cli-`/`desktop-`/`sdk-publish.yml`,
  `ext-vscode-publish.yml`), install by npm, VS Marketplace and JetBrains (`README.md:51`, `:80`, `:92`),
  13 per-provider config pages under `docs/provider-config/`; tracker open with 1 757 issues.
Contains: (1) **the agent published as an SDK**, `sdk/packages/{shared,llms,agents,core,sdk,ui}` carrying its
  own `AGENTS.md`, `ARCHITECTURE.md`, `CHANGELOG.md` and a publish leg, so another product embeds the engine
  instead of hosting it: opencode's codegen rung reached from the other end. (2) **an eval board that says it is
  half-off**. "Smoke tests (Layer 2) are partially disabled while the eval framework is repointed at the new
  SDK CLI", the scenarios kept and the command still run against whatever `cline` is on `$PATH`, the regression
  workflow left off until someone wires the build (`evals/README.md:5`). Invariant 2 applied to a scoreboard,
  which is the failure our board's `tools[]` row is about. (3) **known-reds named inside the injected ruleset**:
  two tests whose failure is a cloud-env artefact are written into `AGENTS.md:14-15` with the cause and the
  instruction not to chase them; ours lives one hop out in `docs/agent/build-gate-reality.md` instead of in the
  model's context. (4) **intake defended against agents**, `repo-strip-agent-badges.yml` and
  `repo-delete-agent-promo-comments.yml` are the only workflows in this corpus that treat AI-generated noise on
  the issue tracker as the surface it is.
Borrow: axis, **no home here today**. We ship no SDK, no package-manager route for the binary (a DMG and a
  source build: `README.md:23`, `:35`); the skill channel's manifest closed 11-09 (`.claude-plugin/`, CHANGELOG
  11-09), and nothing machine-defends our intake. Re-read the day we publish a
  client or open intake; (3) already has a home.

- `SWE-bench`, `princeton-nlp/SWE-bench`, Python benchmark harness, registered 11-03 (HEAD `02e7a74`,
  09-02); the big sibling of our own `scripts/eval/`
Contains: a vacuity floor argued in our own words, `SUITE_RAN` (`swebench/harness/grading.py:31`) demands
  a *non-zero* run count as evidence, because karma prints `Executed 0 of 0` and under `FAIL_ONLY` an empty
  status map scores every test resolved; no parsed results **and** no sign of running ⇒ invalid, not a pass
  (`:142`, `:160`), and the parsed verdict is cross-checked against the test command's exit status since a
  patch can print its own `PASSED` lines (`:163`).
Borrow: confirmation, nothing to take. Our halves already bite: an empty `expect_cmd` is a harness fault
  (`scripts/eval/run.sh:323`), an empty artefact snapshot fails the run (`:342`), and a verifier is a shell
  rc rather than parsed text, so an answer cannot forge its own evidence.

- `OpenHands`. The Agent Canvas React/TypeScript frontend, registered 11-03 (`AGENTS.md:5`; HEAD 11-03)
Contains: two mechanisms this repo already gates harder. i18n: `src/i18n/translation.json` generates
  `declaration.ts` and `scripts/check-translation-completeness.cjs` confirms locale coverage
  (`AGENTS.md:8-10`). Ours requires each delivered table to span every `StringKey` exactly once, with no
  orphan, no blank value, real CJK where expected and matching format-specifier arity
  (`Tests/ocoreaiTests/LocaleResolutionTests.swift:31,43,55,74,92`) plus no copy outside the table (`:116`).
  And a harness note that corroborates ours: "the persistent shell can garble long multi-line `commit -m`
  bodies … use `git commit -F <file>`" (`AGENTS.md:16-18`). The incident class our `-F -` habit exists for.
Borrow: axis only, no new gate. No engine here, so its axes are UI state and locale, not serving.

- `software-agent-sdk`. The OpenHands **agent core** — SDK, Agent Server, tools, workspace, clients —
  which the row above assigns elsewhere and the corpus did not hold until 12-23. Registered 12-23
  (HEAD `92af93af2`, 12-22); 1827 python files under `openhands-sdk/openhands/sdk/`. This is the first
  harness in the corpus whose loop and verdict share one owner, and it is read in
  `harness-blueprint.md` § 4 rather than summarised here.
Contains: `Agent.step()` does not repeat — "Otherwise, just return, **Conversation will kick off the next
  step**" (`openhands-sdk/openhands/sdk/agent/base.py:666-686`) — and the Conversation's status moves
  through a table that **names the impossible transitions as data** (`_UNREACHED_MOVES`, from which
  `_ALLOWED_TRANSITIONS` is derived, `conversation/state.py:100-114`), written only by
  `transition(to, reason)`, "the only way SDK code changes it", where an illegal move raises instead of
  being persisted (`:839-868`). A wire-safe failure contract sits beside it: `FailureKind` × `retryable` ×
  `user_action` from `Literal["none","retry","settings"]`, frozen with `extra="forbid"`, `detail` used
  locally and never copied out (`event/error_classification.py:1-50`), with `classify_error` stating why
  authoritative class names are checked before detail heuristics (`:52-70`). `critic/` scores on artifacts,
  the transferable one being `EmptyPatchCritic` — non-empty git patch or 0.0
  (`critic/impl/empty_patch.py:29-49`). Also `agent/acp_agent.py` at 5484 lines, i.e. ACP is a
  first-class face and not an adapter.
Borrow: two shapes, both for delta 2 in the blueprint — a reason on every status write, and the negative
  space written down; plus `EmptyPatchCritic` as what an artifact-level gate over our "dispatched tools,
  delivered nothing" family would look like. **Refused**: a Conversation layer of our own (the loop is
  upstream's by owner mandate, and that would be unrequested architecture), and consolidation-style
  memory (a different product from consented recall). **Trap recorded, not imported**: the class
  docstring advertises five stuck patterns and the fifth is `# TODO: blocked by …/issues/282` +
  `return False` (`conversation/stuck_detector.py:486-495`) — four ship.

- `Qwen4`, `QwenLM` README + 28-page tech report, registered 11-03 as `Qwen3.8-Flash-Next` (HEAD `6988587`,
  08-27); upstream renamed the repo `QwenLM/Qwen4` — same history, `6988587` an ancestor of HEAD `a2d8b7b`
  "Update Qwen4 (#14)" 12-04 (README-only +52/−45; the tech report untouched since the initial commit) — and
  the coverage gate's red named the rename the day the disk moved (12-05: a row with no clone beside a clone
  with no row). The corpus's first **model** tree. The other 24 are engines, harnesses and products, and
  nothing read the axis of what the next twelve months will run on.
Contains: 125B-A6B MoE, a 3×Gated DeltaNet + 1 full-attention layer schedule (QSA from CPT on), 7.6× prefill
/ 4.9× decode at 1M kernel level, RULER >512K 90.08 → 93.00. Plus a **native MTP module** reusing QSA
top-k indices across draft steps (mean accepted length **4.06** at four steps, Tab. 4: the number our lane owes
at rung 3's acceptance gap); +51B N-gram embedding tables prefetched from host memory. The capacity route
unified memory is built for, rung 4's wedge made concrete; 256K native was cited off the README's serve line
(`--context-length 262144`, old README:115) — that line died in the rename's rewrite; the untouched tech
report still holds the Flash-Next numbers; and a NoPE ablation whose post-training endless-generation rate
jumps (§2.1.1). The field's stalls are
trained-in, one more datum on the terminal-word call. The load gap **closed at the 12-02 bump** (pin
`bf5a5d438 → f6b6bfe3f`, `a390d50` #818 "Add Qwen3.8-Flash-Next (qwen4_exp)" 11-30 crossed): the LLM factory
now registers `"qwen4_exp"` and its `Models/Qwen4Exp.swift` header states the shape in upstream's own words,
"qwen3_next with QSA sparse attention, hyper-connections and an n-gram embedding (PLE)" (measured in the
resolved checkout: `qsa`, `indexer`, n-gram and PLE code present; the old pin's zero-occurrence verdict,
measured 11-26, is superseded, not re-typed here). What that closes is **model code presence**, not a run:
no Flash-Next weights on this host (the `Jundot` `…-mtp` entries stayed KB README stubs, re-measured 11-26),
and "our engine loads it" stays inference from the factory route until a real checkpoint answers. The
`Qwen35`/`Qwen35MTP` registrations and dense `Qwen3.8-27B-4bit` remain as before.
The rename's README adds the Qwen4 side, read whole at `a2d8b7b` 12-05: **Qwen4-35B-A3B weights are out**
(12-04, `../references/Qwen4/README.md:50`; id `Qwen/Qwen4-35B-A3B` `:56`), the Qwen4 architecture claims a
**native 1,000,000-token window** on the GDN+QSA hybrid + Gated Residual + host-offloaded N-gram embedding +
Muon stack (`../references/Qwen4/README.md:23,40-44`), and the Mac axis widened: **mlx-vlm supports Qwen4
(vision + text)** (`../references/Qwen4/README.md:107`), alongside llama.cpp/transformers/LiteRT-LM and
SGLang/vLLM/TokenSpeed serving recipes (`:131,138`). Weights are public; the host still holds none — the
download stays the owner's act, and the MTP weights fetch is unchanged (12-05).
Borrow: the priced shape the board's one-checkpoint curve aims at (§ Open in `open-items.md`); what it cannot
price is exactly what this family is: MTP acceptance, GDN cache economics, 256K tool calls. The upstream port
half is **done by #818**; what remains is the owner's download and one board arm.

- `Qwen3.8`. The **series umbrella** (`QwenLM/Qwen3.8`, five tracked files: README, LICENSE, two issue forms,
  `inactive.yml`; HEAD `2ea10dc`, 08-17, 0 commits in 14 d). Registered 11-04 because the tree has been cloned
  here since the corpus began and no row admitted it. The completeness sentence it wrote, and why the scan it
  cited could not see a missing row, live once in `comparator-consensus.md` § What the corpus did not know
  about itself (one home). Sibling of the row above: that one is a flagship's tech report, this one is what the
  family promises.
Contains: the vendor's own acceptance framing. The series is "designed to carry complex, multi-step tasks
  through to completion with greater reliability" (`README.md:19`), scored as "better handling of environment
  feedback" (`:23`). The four axes of `long-horizon-goal.md` restated by whoever trains the model our board
  runs. Plus two **wire words** the family is trained on: `reasoning_effort`, and `preserve_thinking`, which
  retains "reasoning context from historical messages" (`:25`).
Borrow: `preserve_thinking` is the vendor's name for the cost § Open's thinking-uncounted row already owes;
  the consequence and its owner live there, not twice.

- `modelcontextprotocol`. The spec's home, not a codebase (4 945 commits since 2024-09; audited 11-06): the
  draft carries its own `docs/specification/draft/changelog.mdx` and
  `docs/specification/draft/deprecated.mdx`, and the date-version discipline pins the draft at
  `2026-07-28` (`a11b1550`, 05-27); the governance grew in the open around it. SEP process 2025-07-18 (`#987`),
  maintainer nominations 2025-08-22 (`#1368`), WG charters current 10-13 (`#3376`) and 10-30 (`#3447`)
Contains: the substrate `Sources/ocoreai/MCP/` speaks; every wire word we advertise in `tools[]` ages on this
  tree's dated versions, so it joins § Upstream's third source (docs-for-intent) with a date to cite.
Borrow: consumed as spec; the charter/WG machinery is an intake axis whose home is `adoption-runbook.md`,
  nothing lands from this row today.

- `terminal-bench`. The agent benchmark that declares itself *continuous* (`harbor-framework`; dataset
  versioned on the Hub, README demands five oracle solves in the target sandbox before a task ships). Oct 2026:
  ~40 verifiers converted in one day to typed RewardKit workers/native (10-22, `#2290`–`#2301`), integrity
  checks preserved through the conversion (`#2471`), plain semver aliases published beside the release tags
  (`#2538`, 11-03; audited 11-06)
Contains: the engineering spend is on the verifier framework, not on tasks. Verifier-as-versioned-unit.
Borrow: confirmation, nothing taken. Our verifier is a shell rc an answer cannot forge (§ Testing Quality; the
  same confirmation SWE-bench's row already holds once). Typed verifiers are an axis only if the board's scope
  grows, which is the owner's call.

- `harbor`. The Terminal-Bench authors' eval/optimize framework and the benchmark the field publishes to
  (76 commits/14 d, HEAD `cf4bd004` 11-25; the "+133/14 d" this row carried was the 11-14 snapshot). Read
  11-26, and it is more than the "external-task supply" this row guessed: a **generic ACP client adapter**
  makes any ACP agent benchmarkable (`src/harbor/agents/installed/acp.py`; distribution kinds
  `binary|npx|uvx|local` `:45`, checksummed binary archives with `darwin` targets `:563,:583-584`), with an
  `acp:<id>` shorthand that resolves `agentclientprotocol/registry` (`acp_registry.py:10-11,15`); every run
  persists as an **ATIF** trajectory receipt (`models/trajectories/trajectory.py:15-19`, current marker
  `ATIF-v1.8` `models/README.md:24`). The wall, measured: the adapter installs and starts the agent **inside**
  the sandbox environment (`acp.py:1166,:1733`, `environment.exec`), so a leaderboard entry needs an agent
  binary that runs there (Linux; `environments/apple_container.py` runs Linux VMs on macOS hosts) and our
  engine is Metal-only — the same three-OS-shaped wall as the ACP Registry's listing rules. The reachable
  form of the re-aim's benchmark half is therefore **the field's harness on our wire**: `harbor run --agent
  claude-code` (`README.md`, Terminal-Bench-2.0 section) with `ANTHROPIC_BASE_URL` pointed at our
  `/v1/messages` bridge is a Terminal-Bench number on a model this box serves, priced by sandbox→host
  networking and the owner's download, not by new surface here.

- `SWE-ReX`. Sandboxed-shell runtime interface, dormant since 2026-05; registered 11-14, zero prior cites.
  Adjacent to our exec/eval domain; read only when a live cite reaches for it.

- `HyperAgents`, 145 files, placeholder README, zero commits since 2026-04: no axis, no verdict;
  removal candidate.

- `agent-client-protocol`. Zed's ACP schema tree (Rust); registry debt only. Verdicts already sit in
  `comparator-consensus.md` and `CHANGELOG.md`. Contains: how an external editor becomes a harness
  consumer (§ Adoption); the `/v1` ↔ ACP differential is the read that makes it a plan.

- `OSWorld`. The computer-use eval (1 668 commits since 2023-10): the 11-02/03 work is per-task honesty
  audits landing from `*-reviewed` branches, `#682` verifies the guest's key-repeat policy before trusting
  input, `#683` preserves an incomplete cleanup's retry, `#684` compares all folder messages. Each fix a score
  that previously could lie (audited 11-06)
Contains: the field re-audits a published eval corpus as ongoing engineering, dated per fix.
Borrow: nothing taken. Our analogue is `scripts/probes/` running live (§ Testing Quality, one home); the row
  exists because the registry answers for every clone on disk.

- `BrowserGym`. The web-agent env (ServiceNow; single-maintainer cadence, 270 of 390 commits): its October
  fixes are refusal-shaped, `full_reset` returns an explicit status "to prevent silent skips" (10-28, `#406`),
  the `program_html` evaluator's race and empty-string handling (`#408`), plus a `webarena_verified_hard`
  subset (`#416`) and the Knows Workspace benchmark (10-05; audited 11-06)
Contains/Borrow: one more instance of "silently skipped ≠ passed"; the axis lives once in SWE-bench's row, so
  nothing lands twice.

- `Hybrid-Computer-Use`. Microsoft's `computer-use` MCP server (5 commits, 10-30..11-02): coding agents drive
  Linux/macOS/Windows through the accessibility tree plus a visual `GUI` channel, and an action planned on a
  desktop that has since changed is **rejected, not sent**, `gui_frame_stale` (`CHANGELOG.md:20`,
  `README.md:42`); one channel's mutation invalidates the other channel's plan (`README.md:74`; audited 11-06)
Contains: a second org converging on the Rapid-MLX `CFEqual`-bound-ref move (that row's part 7). Refusing
  actions planned on stale observations, shipped as product, not as a gate.
Borrow: an axis to § Open's multimodal row (`screenStatus` needs a delivered frame): the refusal is shippable
  today; no task, the refusal's home is invariant 2.

- `nanoGPT`. The 2022 minimal-GPT reference; its last commit (2025-11-12) is a README naming `nanochat` and
  deprecation. A reference tree dying by pointer, not by silence (audited 11-06)
Contains/Borrow: the axis is how a dated artefact ages; ours are the § Upstream pins and dates. Named
  pattern, not task.

- `llm.c`. The C/CUDA pretraining reference, dormant since 2025-05-10 (`#801`; audited 11-06)
Contains/Borrow: nothing to take; registered because the registry answers for every clone on disk, and every
  dated claim about this tree ends at that date.

- `nanochat`. "the simplest experimental harness for training LLMs": full-stack (tokenizer → pretrain →
  finetune → eval → inference) tuned by one complexity dial, `--depth`; its last commits (2026-07-03) add
  inference benchmarking and tests on the way out (audited 11-06)
Contains/Borrow: the one-knob reference shape and the explicit supersession chain nanoGPT → nanochat; training
  is out of stack. Axis only.

- `autoresearch`. Karpathy's overnight research loop, 36 commits 2026-03-06..25 and dormant since: the agent
  edits `train.py`, trains five minutes, keeps or discards on measured loss, and the human-editable surface is
  `program.md`. "research-org code" (audited 11-06)
Contains: the unscored cousin of `scripts/eval/`'s keep-or-discard loop, no paired-flip floor, no scoreboard.
Borrow: pattern only; the floors that make keep-or-discard honest live once in `scripts/eval/README.md`.

- `aider`, `Aider-AI/aider`, Python terminal pair-programmer, 50 047 stars (api.github.com 11-10),
  **dormant: local HEAD `5dc9490bb` 2026-05-22 and the repo's `pushed_at` agree**. The tree that made
  SEARCH/REPLACE the field's edit format stopped the same day on both sides (registered 11-10)
Contains: the failed-edit round-trip as a prompt contract, `aider/coders/editblock_prompts.py:27-28`
  ("All changes to files must use this SEARCH/REPLACE block format… ONLY EVER RETURN CODE IN A
  *SEARCH/REPLACE BLOCK*"), `editblock_coder.py:84` (the failure report names the count: "# N
  SEARCH/REPLACE blocks failed to match!"), `:122` (the reflection asks back fixed versions of **only the
  failed blocks**), `base_coder.py:101,939-940` (`max_reflections = 3`, then a printed stop).
Borrow: consumed as reference for our edit-repair row (`EditMismatchRecoveryTests`, `tasks-edit-repair.json`,
  the `edit-noop-split-strip` proposal): same family as our `OK-but-invalid`, and its bounded reflection
  budget is the resolver ladder's "bounded retries that end in a recovery affordance" with a number on it.

- `SWE-agent`, `SWE-agent/SWE-agent`, Python, 20 772 stars (api.github.com 11-10); **the clone is stale,
  HEAD `3ea751c0` 2026-07-16 against upstream `pushed_at` 2026-11-09**. A dated snapshot of the clone
  as found (registered 11-10); refresh the mirror and re-read before quoting anything new from it
Contains: the ACI thesis on record (`README.md:105`, *Agent-Computer Interfaces Enable Automated Software
  Engineering*) made concrete as **tools-as-config**: `config/default.yaml:33` and `config/bash_only.yaml:208-216`
  declare tool bundles, the reply parser (`parse_function: single_bash_code_block`) and the budgets
  (`per_instance_cost_limit: 3`, `per_instance_call_limit: 250`) as data, and `next_step_template` states the
  `OBSERVATION:` wire word for tool results (`config/default.yaml:29`).
Borrow: axis, nothing consumed. Precedent for holding tool surface, parser and budget as one declarative
  unit; ours is Swift structs (`ToolEntry.swift`). Re-read after a refresh before quoting anything new.

- `mini-swe-agent`, `SWE-agent/mini-swe-agent`, Python, 9 500 stars (api.github.com 11-10); the same tree
  family as the row above, at the opposite complexity pole (HEAD `04d809ce` 2026-09-03 against upstream
  `pushed_at` 2026-11-09. Same stale-clone note) (registered 11-10)
Contains: the minimal-harness hypothesis, `README.md:17` declares v2, `:21` asks "What if our agent was
  100x simpler, and still worked nearly as well?", and `:26` claims "Just some 100 lines of python for the
  agent class" (the claim is scoped to that class: the whole v2 `src/` tree measures 5 349 LOC, read off the
  disk). `AGENTS.md:4`. "the simplest, smallest, most readable agent", with protocols in `__init__` and
  the agent/environment/model/run split below it.
Borrow: axis only. The foil for `scripts/eval/`: when the board's harness grows, `mini` is the price
  ceiling to compare against before adding another file to it.

- `unsloth`, `unslothai/unsloth`, Python, 79 276 stars (api.github.com 11-10); **the corpus's
  highest-cadence tree: 6 698 commits in 90 d off this clone's log, HEAD `5a1bf45da0` dated the read day
  11-10** (registered 11-10)
Contains: train + run + local product in one repo. "Run and train LLMs, MLX, GGUF, diffusion…"
  (`README.md:95`), three shipped surfaces (Desktop app / Studio web UI / Core CLI, `README.md:132`) with
  `studio/backend` + `studio/frontend` + `INFERENCE_ENGINES.md`/`MCP.md`, an env-var port discipline that
  probes the next 20 ports and rejects browser-restricted ranges instead of failing (`README.md:167`), and an
  MLX-side export filter in `unsloth/_mlx_trl_all.py` (PEP 562 `__all__`, resolved names never bookkept).
  **License is AGPL-3.0-only per file, `studio/LICENSE.AGPL-3.0`**. A read-comparator, never vendorable
  into the MIT binary (the license rule at `AGENTS.md` § Build / Test / Lint).
Borrow: pattern-in-prose only, AGPL is the boundary. The cadence (its 90 d is our open cadence item's
  denominator), and the Desktop/Studio/Core ladder on Apple silicon; any borrowed verdict travels as a
  `file:line` citation, not a byte.

- `nginx`, `nginx/nginx`, C, 32 089 stars (api.github.com 11-10), 100 commits in 90 d off this clone. The
  registry's first **environment-authority** entry: a tree whose conventions our code already defers to,
  not a peer codebase (registered 11-10)
Contains: it is the frontend our own middleware names, `Sources/ocoreai/Middleware/RateLimitMiddleware.swift:223,240`
  trust `X-Real-IP` "for nginx-style frontends", and that header's canonical meaning is
  `src/http/ngx_http_request.c:175`. Nothing else here is comparable to us (C event-loop server; our HTTP
  layer is Hummingbird).
Borrow: header and proxy semantics only, where a trust boundary reads a forwarded-for header, this tree is
  the authority for what the header means; registered so the five-clone sweep closes with a verdict on every
  disk tree, not a shrug.

- `foundation-models-utilities`. Apple's utilities package over the Foundation Models framework
  (`apple/foundation-models-utilities`, Apache-2.0; HEAD `6c5a04c` 10-30), registered 11-20 on the owner's
  deep-research read, zero prior cites
Contains: the package's load-bearing half is `ChatCompletionsLanguageModel`. It "can communicate with any
  server that uses the chat completions REST API" (`README.md:47`), i.e. Apple's `LanguageModelSession`
  pointed at *any* OpenAI-compatible server (`Sources/FoundationModelsUtilities/LanguageModels/ChatCompletionsLanguageModel.swift:23`):
  appends `/v1/chat/completions` unless the base URL already carries a version (`:632`), sends
  `stream_options {include_usage: true}` (`:731`), `response_format` and `tool_choice` (`:729-732`); plus
  history helpers (`RollingWindow`, `DropCompletedToolCalls`, `SummarizeHistory`) and a `skills/` tree that
  teaches foreign coding agents the package. Its tests are a served-side expectation checklist: SSE edge
  cases, tool calling, usage reporting, error handling, structured output
  (`Tests/FoundationModelsUtilitiesTests/LanguageModelsTests/ChatCompletionsTests+*.swift`).
Borrow: **a consumer channel our wire already fits**. Our `streamOptions.includeUsage` emits the final-SSE
  usage chunk (`Handlers/ChatHandler.swift:2023-2024`), `responseFormat` parses (`Models/OpenAIModels.swift`),
  probes 12/54 hold delivery; what is missing is a live round-trip of *this* client against us and the
  publication by which an FM-based iOS app finds us. Verdict and ownership: `references-problem-map.md`
  § Field-solved here 1; the shipped-`skills/` pattern behind rung 6 gains its third pin-adjacent tree here.

- `gemini-cli`. Google's terminal agent, maintained for enterprise Code Assist (HEAD `d4cb1713f` 11-19),
  registered 11-20 on the owner's deep-research read, zero prior cites
Contains: a first screen of demotions. Free tier and AI Pro/Ultra moved to Antigravity CLI on 06-18
  (`README.md:14`), "Not optimized for Gemini 4+" (`:15`), and the load-bearing line: "Don't use Gemini CLI
  to benchmark Gemini models. Its harness isn't tuned for Gemini 4+ and produces unrepresentative scores"
  (`:16`).
Borrow: one cite. A peer writing in its own README that a harness drifted from its model produces
  confidently unrepresentative scores is § Open's tool-surface premise stated by Google. The tree is not a
  benchmark instrument here (its README says so); the consequence keeps its one home in § Open.

- `mlx-lm`. Apple's Python MLX LM package (HEAD `2d4df8d` 11-19), registered 11-20 because the clone sat on
  disk unregistered since the corpus began
Contains: generation, LoRA/full fine-tuning, quantize-to-Hub and `mx.distributed` over MLX (`README.md:3-14`)
. The Python sibling of our pin 1.
Borrow: nothing to take. Fine-tuning is out of stack (the `nanochat`/`llm.c` verdict), serving is Swift;
  it stays readable as upstream's Python-side reference when a model-family behaviour needs a second
  implementation to cross-check against.

- `mlx-swift`. The Swift array framework pin 1 itself sits on (HEAD `00afc1d` 11-17), registered 11-20,
  139 CHANGELOG hits as the substrate, never a row of its own
Contains: the MLX Swift API; model code it explicitly delegates. "LLM and VLM implementations are available
  in mlx-swift-lm" (`README.md:15`).
Borrow: nothing beyond pin 1; registered so the sweep answers for the substrate checkout when the pin row
  moves (§ Upstream 1 owns that mechanics).

- `mlx`. ml-explore's C++/Metal MLX core, the kernel substrate pin 1 sits on (HEAD `5598dfa0a` 11-24, clone
  arrived 11-23), registered 11-25 by the sweep that found the hole (`scripts/audit-registry-coverage.sh`)
Contains: the allocator and scheduler (`allocator.h:53` `Allocator::malloc` is the pure-virtual every backend
  implements; `scheduler.cpp`), a runtime knob registry with no env dependency (`config.h:13-14`
  `Config::update/get`, `:34` `register_config_handler`), and the Metal kernel sources no Swift binding
  exposes (`backend/metal/kernels/*.metal`, `arange.metal` …). A `getenv` sweep of the Metal and common
  backends returns one runtime variable, `MLX_METAL_GPU_ARCH`, so upstream pressure policy is API, not env.
Borrow: axis, no consumption, priced by two measured absences. `qsa`, `ngram`, `MTP` and `speculative` are
  zero times in the whole clone (grep, 0 files each, 11-25), so the Qwen3.8-Flash-Next load gap does **not**
  close by consuming the core, and the prediction held: it closed 12-02 in the Swift model layer of
  `mlx-swift-lm` (#818), the core never moved on it; and the knob sweep says our `MemoryTracker`/`OOMGuard`
  route has no upstream env rung to ride. This is where a kernel-class ceiling is decided, so it is read
  before any custom-kernel spend is proposed, not after.

- `oh-my-pi`, `can1357/oh-my-pi` (Stencil Labs, **a fork of `pi`**; HEAD `63bfb67d16` 11-20), registered
  11-20 on the owner's deep-research read. Named once by `Strata`'s row as a hosted harness, never read
Contains: "A coding agent with the IDE wired in" (`README.md:6`): 31 built-in tools, 14 LSP ops, 28 DAP ops,
  ~80k lines of Rust core (`:31`, the tree's own claim); LSP is a multiplexed daemon. One language-server
  process per identity plus instance index, reserve→open→attach with a token, per-session request-id remap,
  `initialize` answered from cache for later sessions, diagnostics/registrations/progress replayed, a
  detached session's documents closed, watched-file changes forwarded (`packages/coding-agent/src/daemon/modules/lsp.ts:3-12`);
  the agent sees `diagnostics`/`hover`/`definition`/`references`/`rename`/`symbols`/`evaluate` as tool ops
  (read off the tool sources). Shelf packages, one line each: `mnemopi` (local SQLite memory engine),
  `snapcompact` (bitmap-frame context compression for vision), `metaharness` (benchmark runners + Harbor run
  storage + live dashboard), `natives` (Rust bindings: PTY, shell, grep, audio, WebRTC).
Borrow: **a problem that exists here unsolved**. Zero `lsp`/`dap`/`sourcekit` symbols under
  `Sources/ocoreai/Tools/` measured 11-20; our post-edit feedback is a full build plus the edit-repair
  round trip. The remedy is a new agent-facing surface ⇒ owner call under § Adoption's ladder, whose rung 1
  the ladder itself names: sourcekit-lsp exists to consume. Lineage note: `pi`'s row and this one share a
  ancestry. Deferred tools live there, IDE feedback here.

- `evals`, `openai/evals` (HEAD `8eac7a7` **2026-04-14**, dormant here), registered 11-20. The five doc
  hits on the bare word were `pi`'s and cline's packages, which the registry grep could not tell apart
Contains: an eval corpus as a registry (datasets under Git-LFS, `README.md:19-26`) whose hosted successor is
  the Dashboard (`README.md:3`).
Borrow: axis only. Our board scores its own workspace's tasks; a shared corpus needs consumers we do not
  have, and the verifier-honesty floors already keep their one home in the SWE-bench row.

- `cursor-plugins`. The owner's own plugin repository (installs this workspace's pstack plugins; HEAD
  `0b46ec39` 11-19), registered 11-20 to close the disk sweep
Contains/Borrow: not a comparator, never will be. It is the tooling § How we work runs on; the row exists
  so "the registry answers for every clone on disk" keeps no hole.

- `tokenspeed`. `lightseekorg/tokenspeed`, a datacenter inference engine "designed for **agentic
  workloads**, with TensorRT-LLM-level performance and vLLM-level usability" (`README.md:7`, read at
  `fc603378` 12-02; clone arrived the same day and the coverage sweep registered it the same day).
  Non-profit-backed (LightSeek Foundation) with NVIDIA/AMD support; its receipts board runs Blackwell,
  GB300 and MI355X (`README.md` News section, 05–11 2026).
Contains: the load-bearing idea is **split planes**. A C++ control plane encodes request lifecycle, KV-cache
  ownership and overlap timing as a finite-state machine whose resource safety the type system enforces at
  compile time, over a Python execution plane kept off the request path (README "Core components"; the PyTorch
  ecosystem-landscape post quotes the same differentiator). Kernels are a first-class subsystem behind a
  portable public API plus a centralized registry, with a plugin seam for heterogeneous accelerators.
Borrow: axis only, priced by a measured absence. Zero `metal`/`mps`/`apple` in either README (word grep,
  12-02), so it is not a Mac comparator and its TPS numbers never enter our consensus denominators. The one
  axis with our shape is **compile-time KV/lifecycle safety**: our scheduler enforces the same invariant at
  runtime (`SchedulerActor`, `MemoryTracker`, `OOMGuard`). Read before any proposal to move that enforcement
  into types, not after.

- `openai-openapi`. `openai/openai-openapi`, the wire standard's source of truth (HEAD `14222d8c` 12-02,
  clone arrived that day, registered by the same sweep). A **standard**, not a comparator: the corpus's
  second environment-authority after `nginx`, consumed the way § Upstream 4 consumes the HIG.
Contains: the spec text itself. Reading mechanics that cost a wrong claim when guessed: path keys drop the
  `/v1` prefix, enums live in `components/schemas`; `CreateChatCompletionRequest` composes the response
  properties through `allOf`.
Borrow: consumed as spec. Every 12-02 refuse-by-name field on chat/completions, completions, messages and
  responses was sampled against it (`UnsupportedFeatureRefusalsTests`); memory never states the spec's
  content, this file does, with a `file:line`.

## How to use this file

1. Where a tree has the answer, cite `file:line` rather than authoring a local variant, and land the change
   with its upstream line, our line, and the gate that goes red.
2. Re-derive coupling both ways (§ header) **from the disk's tree list**, `-w` on the name measure. Bare
   `pi` matches `Float.pi` (458 files), bare `cline` matches "decline" (7): wrong both ways without it.
   Dated counts, zero rows and this instruction's own misses live once in `comparator-consensus.md`
   § What the corpus did not know about itself (bullet 5).
3. **A resolved cite is not a verified claim.** An 11-04 read of 64 cites off their mirrors found no false
   claim but five stale positions and one blank line every gate passed. Which instrument sees which half, and
   why an inline quote beats a second scanner: `competitor-iteration-paths.md` § What that gate does not see.
4. **This file answers "what does tree X hold". A claim that the *field* does Y is a different question with a
   different denominator**, so it does not live here: `scripts/comparator-consensus.sh` measures it,
   `comparator-consensus.md` holds the verdicts, `comparator-innovation.md` who holds one alone.
   Adding a tree? Add it to the disk, not to a typed list, and the instruments pick it up.
5. **"Best practice" is a strict term, not a compliment (owner ruling 11-20).** A mechanism qualifies only when,
   on a named axis, it is shipped in a real product, **and** reproducible comparative evidence shows it beats the
   feasible alternatives **net** (complexity, upkeep, perf cost, side effects), **and** the axis is a problem
   ocoreai actually has at a cost worth paying. Three questions: **Shipped?** (actually running in a real
   product) · **Proven better?** (a controlled comparison, never a lone favorable number) · **Relevant?** (the
   problem is ours and the gain is worth the cost). **Adoption is not effectiveness:** a diffusion count or a
   consensus row proves someone copied it, not that it works (the rule `comparator-innovation.md` already
   prints: "a printed count carries no verdict"); a gate that went red proves it caught something, not that the
   mechanism beats its alternatives. The three ledgers therefore **narrow candidates and never substitute for
   the effect test**: consensus = has the field converged, innovation = who influenced whom, problem map = do we
   have the problem. Keep the three tiers distinct. **worth-studying** (relevant + shipped somewhere) licenses
   reading and prototyping; **proven-effective-without-controls** licenses a local before/after on our own
   board; only **proven-net-advantage** licenses adoption as a default.

## Clones 12-16/17 — registered 12-20 without adjudication

The `audit-registry-coverage` leg went red 12-16 on trees arriving faster than any round
registered them (registry last touched 12-12; clone birth dates `stat -f %SB`). These rows close
the coverage hole with what was actually read — each README's identity section, hand-read 12-20 —
and carry **no verdict**; studying any of them still owes the worth-studying test above.

- `INTACT-JEPA`. World-model research (PyTorch): "isomorphic intent-to-action learning for
  search-free world models" — end-to-end JEPA control without broad action search. Robotics
  research; no agent-serving surface read yet.
- `SADL`. PyTorch research accompanying INTACT ("supply-and-demand loss" for representation
  collapse; trains/evals LeWM and INTACT). Research only as far as read.
- `Roller`. Python, PyPI `roller-agent` (11-15): CLI that scaffolds agent tasks/config
  (`roller init`); README also fronts Valen-Decision (multimodal System-One decision models,
  0.8B–27B). Identity beyond the scaffold layer not yet read.
- `SERA`. AllenAI coding-agent data tooling: data generation from arbitrary personal codebases;
  claude-code driver `sera-cli` referenced. Read from README lead only.
- `SWE-smith`. Python, SWE-bench-family synthetic bug/task generation (swesmith.com). Generator,
  not a harness; board-relevant only.
- `mlxcel`. Swift/MLX: "runs language and multimodal models" (spreadsheet-shaped niche unconfirmed
  — README lead only). Nearest MLX-app comparator; unread.
- `rllm`. Python: "agentic RL on any harness, with any backend, on any benchmark". RL wrapper;
  unread.
- `uni-agent`. "An open training framework towards frontier agentic intelligence". Training-side;
  unread.

## Current snapshot 12-27 — registered without full adjudication

- `Agent-Venus`. Multimodal MoE agent with CUA skill, safety evaluation and local vLLM serving
  (HEAD `d7ea1fa7e4b6`). Documented: 19 native desktop tools and offline CUA/macOS preview checks
  (`README.md:63-73`; `skills/agent-venus-cua/references/macos.md:33-49`). No explicit roadmap read.
  Unresolved/limits: end-to-end GPU inference
  is not verified (`README.md:75-79`), and live macOS click requires explicit authorization
  (`skills/agent-venus-cua/references/macos.md:57-63`). ocoreai: CUA/tool-contract, safety and
  local-serving axes only; no direct Swift consumer or adoption decision.
- `MHR`. Python/PyTorch parametric 3D human body model with identity, pose, facial expression and
  LOD parameters (`README.md:3-19`, HEAD `f03a9bf60d63`). Documented: parameterized body model and
  pure-PyTorch loading route (`README.md:76-95`). No explicit roadmap read. Unresolved/limits:
  legacy TorchScript is limited to LOD 1 (`README.md:42-60`).
  ocoreai: 3D research; no Swift consumer found, so no agent-core import.
- `mistral-vibe`. Mistral API coding-agent harness (HEAD `41cad90b80ef`). Documented: risk approval
  (`README.md:20`), sensitive-file checks (`docs/managed-shell-tools.md:19-32`), image/context
  compaction and ACP compaction errors (`CHANGELOG.md:47-48,73-74`). Current in-progress evidence: managed shell
  tools are experimental (`docs/managed-shell-tools.md:3-6`). Unresolved/limits: no evidence here
  of local NemoChonk inference optimization; do not import that slogan. ocoreai: harness
  safety/compaction/ACP lessons are relevant; local-inference optimization is not established.
- `sam-3d-body`. Single-image full-body 3D human mesh reconstruction (HEAD `b5c765a0d89d`).
  Documented: reconstruction model and demo (`README.md:82-95`). No explicit roadmap read.
  Unresolved/limits: checkpoints require access and heavy Python dependencies (`INSTALL.md:16-53`).
  ocoreai: 3D research; no Swift consumer found, so out of current scope.
