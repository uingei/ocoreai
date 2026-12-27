# References problem audit — 2026-12-27

> Read-only **dated snapshot** of `~/references`; no reference checkout was modified. Each matrix row
> names the Git object read at capture time, not necessarily the live HEAD. `registry (dated)` means the
> problem axis comes from the older registry row, not a fresh verdict at this HEAD. `not adjudicated`
> means identity/README evidence only; it is not a claim that the upstream problem is unsolved.

## How to read the matrix

- **Documented mechanism** = a mechanism or capability is described by a named `file:line` in the
  snapshot object. It is documentary evidence, not a live run, and is not automatically "solved".
- **Current in-progress evidence** = an explicit roadmap, TODO, preview, experimental, or unreleased
  marker was read at the named object. A shipped feature or platform requirement is not an in-progress
  claim unless the tree itself labels it that way.
- **Limits / not adjudicated** = a stated limitation, a dated-registry gap, or an area that was not
  re-checked at this object. These are different states and are not collapsed into one another.
- **ocoreai** = whether the same problem is a real consumer need here, not whether another project
  is popular or well marketed.

Capture: 75 clones. The 74-clone Git-object snapshot is `/tmp/ocoreai-references-current.json` at
2026-12-27T06:41:59+08:00; `Agent-Venus` was read separately at HEAD `d7ea1fa7e4b6` on
2026-12-27T09:45+08:00. Several clones moved after the first inventory; each row names the Git
object read at capture time.

| Tree @ HEAD | Problem axis | Documented mechanism | Current in-progress evidence | Limits / not adjudicated | ocoreai |
|---|---|---|---|---|---|
| Agent-Venus @ d7ea1fa7e4b6 | multimodal MoE agent with CUA skill, safety evaluation and local vLLM serving | 19 native desktop tools and offline CUA/macOS preview checks are documented (`README.md:63-73`; `skills/agent-venus-cua/references/macos.md:33-49`) | no explicit roadmap read | end-to-end GPU inference is not verified (`README.md:75-79`); live macOS click requires explicit authorization (`skills/agent-venus-cua/references/macos.md:57-63`) | relevant CUA/tool-contract, safety and local-serving axes; no direct Swift consumer or adoption decision |
| BrowserGym @ 2706238abbbb | web-agent environment and benchmark honesty | research framework and benchmarks are present (`README.md:28-51`) | AssistantBench is marked WIP (`browsergym/assistantbench/README.md:11`) | explicitly not a consumer product (`README.md:28-29`) | benchmark honesty axis; no direct product consumer |
| FreeHand @ 6812004f612c | model-led agent harness and context control | shell/context harness is described (`README.md:29-36`) | Windows is preview (`README.md:51`) | alpha and no sandbox (`README.md:41-43`) | relevant harness/security trade-off; no adoption without a controlled A/B |
| Hybrid-Computer-Use @ 3dce91a97018 | computer use through AX/GUI with stale-action refusal | AX/GUI channel and live-layout refusal are present (`README.md:26-42`) | no explicit roadmap read | current implementation beyond the README was not re-adjudicated | same stale-GUI-state problem class; existing ocoreai open items own it |
| HyperAgents @ 59a68f672dfb | placeholder research tree | no useful axis established | none read | not adjudicated; registry calls it a removal candidate | none |
| INTACT-JEPA @ 69f8a2e96c00 | reward-free JEPA intent-to-action research | training/evaluation code release is documented (`README.md:43-46`) | no explicit roadmap read | SADL is a separate follow-on (`README.md:43`); robotics research, not an agent-serving surface (registry dated) | out of current product scope |
| MHR @ f03a9bf60d63 | parametric 3D human body model | identity/pose/expression/LOD parameters and pure-PyTorch loading are documented (`README.md:3-19,76-95`) | no explicit roadmap read | legacy TorchScript is limited to LOD 1 (`README.md:42-60`) | 3D research; no Swift consumer found, do not import into the agent core |
| MTPLX @ f85dabc35149 | MTP decoding as a Mac product | app/CLI, MTP and agent launching are present (`README.md:15-54`) | no current roadmap read | lossless is default; S-Mode trades precision for speed (`README.md:33-37`) | same MTP problem class; compare against the existing lane, do not copy blindly |
| OSWorld @ 61d031b59b60 | computer-use benchmark and environment honesty | benchmark/providers and task-cache updates are documented (`README.md:36-40`) | no explicit roadmap read | guest readiness and provider limitations remain documented (`README.md:175,256-261`) | evaluation-environment axis; not a GUI product requirement by itself |
| OpenHands @ 5d0ac00dcaa5 | multi-agent engineering canvas and backend control | multiple agents/backends and ACP-compatible agents are documented (`README.md:10-58`) | no explicit roadmap read | UI-state/locale completeness and live-mapping gaps were not re-adjudicated at this HEAD | ACP/UI-state axis; no direct adoption decision |
| Qwen3.8 @ 2ea10dc72582 | model-family architecture and wire promises | series information and architecture claims are present (`README.md:13-19`) | no explicit roadmap read | umbrella tree; detailed model support was not re-adjudicated | model/wire/thinking axis only |
| Qwen4 @ a2d8b7b6ebc9 | efficient long-context and long-horizon model architecture | architecture and weight-release information are present (`README.md:19-55`) | no explicit roadmap read | only the released architecture can be claimed; other model support is not inferred | pin/model-support axis; actual checkpoint loading remains a live test |
| Rapid-MLX @ 7a5d59ba3c18 | local Mac inference server plus agent launcher | server, app and agent launch are present (`README.md:9-30`) | `.claude/todo.md` lists an MTP measurement task (`.claude/todo.md:3-13`) | `ROADMAP.md` is explicitly historical (`ROADMAP.md:3-7`); current gaps need release notes | closest whole-product comparator; relevant distribution/API lessons |
| Roller @ c6f0b9d83550 | agent rollout collection, export and redaction | rollout/export/redaction flows are described (`README.md:56-73`) | no explicit roadmap read | identity beyond the scaffold was only README-read (registry dated) | data provenance/redaction axis; no direct consumer yet |
| SADL @ 193a50621ddf | representation-collapse mitigation for world-model training | project/training/evaluation release is recorded (`README.md:47-82`) | no explicit roadmap read | CUDA/PyTorch research environment (`README.md:66-82`) | out of current product scope |
| SERA @ 1ca8673bd527 | coding-agent trajectory/data generation | data generation from codebases is listed (`README.md:7-11`) | no explicit roadmap read | only README lead was read; no current verdict | evaluation-data axis; no direct consumer yet |
| SWE-ReX @ 5c995c365dfb | sandboxed shell runtime and interactive sessions | shell sessions, output/exit status and parallelism are present (`README.md:12-30`) | no explicit roadmap read | dormant since 2026-05 in the registry snapshot | exec/sandbox axis; no direct adoption decision |
| SWE-agent @ 3ea751c087f3 | configurable research agent | configurable tool-using agent is present (`README.md:27-35`) | current effort is explicitly moved to mini-swe-agent (`README.md:19-24`) | superseded by mini-swe-agent (`README.md:19-24`) | harness-simplicity foil, not a current dependency |
| SWE-bench @ 02e7a74ffd0b | real-issue software benchmark and reproducible evaluation | benchmark, multimodal v2 and Docker evaluation are documented (`README.md:34,44-58`) | no explicit roadmap read | Docker/environment requirements remain (`README.md:56-60`) | eval honesty/vacuity axis; existing eval board owns the consumer need |
| SWE-smith @ 9b74ac08118a | synthetic software-task generation | task generation from repositories is present (`README.md:28-31`) | no explicit roadmap read | Windows/macOS are not planned (`README.md:36-38`) | task-generation axis only |
| Strata @ 464a7bde8c67 | local AI product with engine and agent tools | desktop/agent/GGUF product shape is present (`README.md:26-54`) | no explicit roadmap read | detailed current limitations were not re-adjudicated | local-product comparator; no direct code adoption |
| TensorFold @ ccce693d0b2c | portable inference receipts and multi-backend engine | Zig engine with Metal/CUDA/HIP kernels is present (`README.md:12-13`) | no explicit roadmap read | receipt details and current model support were not re-adjudicated | receipt pattern only; no consumer requirement established |
| agent-client-protocol @ 507bb6e52d20 | editor-to-agent protocol standard | ACP schema and stable protocol version 1 are present (`README.md:7,23-29`) | JVM support is explicitly in progress (`README.md:37`) | wire compatibility depends on negotiated protocol/capabilities (`README.md:23-29`) | ACP face exists in ocoreai; a real editor turn is still the owed witness |
| aider @ 5dc9490bb35f | terminal pair programming and edit format | pair-programming/edit workflow is present (`README.md:11`) | no explicit roadmap read | dormant local HEAD in the registry snapshot | failed-edit round-trip contract is already consumed |
| autoresearch @ 228791fb499a | measured keep/discard research loop | research loop is described (`README.md:5-7`) | no explicit roadmap read | dormant in the registry snapshot | keep/discard pattern only |
| claude-code @ 077956b3526c | first-party coding-agent product | coding-agent product and install routes are present (`README.md:7-28`) | no explicit roadmap read | npm installation is deprecated (`README.md:14-17`) | peer behaviour diary; not an authority for ocoreai |
| claude-plugins-official @ c9308d8f85c0 | official plugin marketplace and validation | plugin catalog and validation rules are present (`README.md:3-37`) | third-party marketplace is being phased out (`README.md:10-12`) | PRs are not actively maintained and trust warnings remain (`README.md:4,14`) | plugin-channel axis; current channel needs re-evaluation before reuse |
| claude-skills-official @ 719bc4d77075 | reusable skill implementation | skills and SKILL.md structure are present (`README.md:6-24`) | no explicit roadmap read | demonstration/educational only; test before critical use (`README.md:24`) | skill-routing axis is already consumed |
| cline @ 9989d14323e8 | coding agent across IDE, terminal and desktop | product surfaces are present (`README.md:8,62`) | no explicit roadmap read | current implementation details were not re-adjudicated | publish/SDK embedding axis; no home established here |
| codex @ 2c3aa99b28a4 | first-party agent documentation and guardian context | product/docs and guardian-context mechanisms are in the dated registry | no explicit roadmap read | comparator, not authority (owner ruling) | documentation/guardian-context axis only |
| coreai-models @ 4ff00ab95961 | Apple Core AI export recipes and Swift runtime | export/runtime support and macOS/iOS/Xcode 27 requirements are documented (`README.md:3-55`) | no explicit roadmap read | this host cannot prove the macOS 27 live path | consumed as a header-stamped fork, not as a simple “pin 2” verdict |
| cursor-plugins @ 3f7f415a493a | Cursor plugin marketplace | plugin marketplace and manifest rules are present (`README.md:3,505-533`) | no explicit roadmap read | auto-merge is restricted to narrow safe additions (`README.md:529-533`) | owner tooling, not a comparator |
| deepseek-harness @ a27af8b2726e | plugin-based agent harness | plugin architecture is present (`README.md:5-7`) | developer preview in the dated registry | oversize/injected-surface details remain dated registry evidence | injected-surface and oversize-refusal axis is relevant |
| evals @ 8eac7a7de521 | shared evaluation corpus | eval framework is present (`README.md:3-5`) | no explicit roadmap read | hosted successor/Dashboard; local clone is dormant in the registry snapshot | ocoreai scores its own workspace; no shared-corpus consumer established |
| foundation-models-utilities @ 6c5a04c917b2 | Foundation Models client utilities and backend channel | utilities and the platform requirement are documented (`README.md:3-10`; `Package.swift:19-22`) | no explicit roadmap read | no live client round-trip on this host | wire may fit; external client/channel remains unverified |
| gemini-cli @ 65067659da4d | enterprise coding CLI and honest harness limits | enterprise CLI is present (`README.md:11-13`) | external roadmap is linked (`ROADMAP.md:1-4`) | enterprise-only/free-tier and harness-staleness warnings remain | supports the tool-surface/model-drift concern; no benchmark claim imported |
| goose @ 250d77def390 | agent platform with desktop, ACP and local inference | platform shape is present (`README.md:5`; dated registry has ACP/local inference) | no explicit roadmap read | native Apple shape/CoreAI and measured checkpoint verdicts are dated gaps | nearest product comparator; axes are not automatically debt |
| harbor @ 40e942491c84 | publishable, comparable agent benchmark runs | evaluation/optimization framework is present (`README.md:10-12`) | no explicit roadmap read | product adapter runs in a Linux sandbox (dated registry) | benchmark receipt/adapter axis; product entry is not assumed |
| harmony @ abd677f7ac96 | response-format role vocabulary | response format is present (`README.md:11-13`) | no explicit roadmap read | dormant since 2026-04-08 in the registry snapshot | role vocabulary is already cited |
| harness2 @ 686881751887 | recursive harnessing and asset provenance | harness/provenance mechanisms are in the dated registry | no explicit roadmap read | incomplete grades stay unscored; environment-scrub gap was recorded (dated) | provenance and environment-scrub lessons are relevant |
| hermes-agent @ 03c5a0cdb689 | agent loop, memory and skills | agent loop/memory/skills are documented (`README.md:25`; dated registry) | no explicit roadmap read | `tools/todo_tool.py` is an implementation, not proof of a roadmap; current loop details were not re-adjudicated | loop/skills patterns are already consumed |
| llama.cpp @ a08d6ab72931 | local LLM/MLM inference engine | local inference goal and ggml basis are present (`README.md:22-24`) | no explicit roadmap read | current model support/performance was not re-adjudicated | engine-depth axis; no direct Swift consumption |
| llm.c @ f1e2ace65149 | minimal C/CUDA pretraining reference | pure C/CUDA reference is present (`README.md:3-7`) | no explicit roadmap read | dormant since 2025-05-10 in the registry snapshot | out of current stack |
| mini-swe-agent @ eea7bc9f9c5e | minimal agent harness | minimal harness is the project's stated pole (`README.md:18-25`; dated registry) | no explicit roadmap read | simplicity ceiling is the comparator lesson, not a defect claim | harness-simplicity foil |
| mistral-vibe @ 41cad90b80ef | Mistral API coding-agent harness | coding agent with risk approval is documented (`README.md:20`); sensitive-file approvals, image/context compaction and ACP error handling are in `CHANGELOG.md:21-31,47-48,73-74` | managed shell tools are experimental (`docs/managed-shell-tools.md:3-6`) | no evidence here of local NemoChonk inference optimization; that claim is not imported | harness safety/compaction/ACP lessons are relevant; local-inference optimization is not established |
| mlx @ 9c1911c470ad | MLX array/kernel substrate | array framework is present (`README.md:9-10`) | no explicit roadmap read | current kernel/MTP support was not re-adjudicated; old absence claims are not reused | transitive substrate; no custom-kernel conclusion from the old row |
| mlx-lm @ bd0c171d51c5 | Python MLX generation and fine-tuning | generation/fine-tuning package is present (`README.md:3-8`) | no explicit roadmap read | outside the Swift-native stack | no direct consumption decision |
| mlx-serve @ 13b787717fd0 | whole Mac inference product and plugin SDK | Mac app/server/multimodal product is documented (`README.md:5`) | TODO and plugin SDK roadmap items remain (`TODO.md:9-14`; `docs/plugin-sdk-roadmap.md:14-15`) | the gap list is a dated snapshot and must be re-read at current HEAD | whole-product comparator; relevant but not copied |
| mlx-swift @ 7dae91036c46 | Swift array API substrate | Swift API is present (`README.md:5-7`) | no explicit roadmap read | transitive dependency, not an independent product verdict | consumed transitively |
| mlx-swift-examples @ ef1084dd5692 | official MLX Swift examples | example apps are present (`README.md:3-4`) | no explicit roadmap read | examples are not the pin and not a consumer verdict | app-shape reference only |
| mlx-swift-lm @ e1862000dc1a | Swift LLM/VLM layer on MLX | the Swift LLM/VLM package is documented (`README.md:3`) | no explicit roadmap read | consumption does not prove model loading or engineering quality | pin 1 is consumed; keep consumption separate from quality verdicts |
| mlxcel @ 0c64fd340c56 | local language/multimodal CLI and API | local model serving is present (`README.md:9`) | no explicit roadmap read | niche and current implementation were only README-read (registry dated) | nearest MLX app comparator, but no verdict yet |
| modelcontextprotocol @ aa5ff743903c | MCP wire/schema standard | protocol/schema home is documented (`README.md:3-12`) | no explicit roadmap read at this object | deprecation and version handling were not fully adjudicated | consumed as a specification, not as a product comparator |
| nanoGPT @ 3adf61e154c3 | minimal GPT reference and its lifecycle | minimal reference is present; README points to nanochat (`README.md:9`) | no explicit roadmap read | lifecycle/deprecation-by-pointer is the lesson | pattern axis only |
| nanochat @ 92d63d4e8bb4 | minimal full-stack LLM training reference | experimental training harness is present (`README.md:6-8`) | no explicit roadmap read | experimental and outside the current stack | no direct ocoreai need |
| nginx @ a6e4d98bcac5 | canonical forwarded-header/web-server semantics | web server/reverse proxy is present (`README.md:12-14`) | no explicit roadmap read | current configuration details were not re-adjudicated | consumed as environment authority for header semantics |
| oh-my-pi @ 6517637eb932 | coding agent with IDE feedback | IDE/LSP surface is present (`README.md:6,31`; `packages/coding-agent/src/daemon/modules/lsp.ts:1-12`) | no explicit roadmap read | current fork HEAD changed; DAP was not justified by a consumer | LSP diagnostics slice is relevant; do not import the whole harness |
| ollama @ 09eb4b80afb0 | local/cloud open-model serving | local/cloud model serving is present (`README.md:9-19`) | no explicit roadmap read | current engine pins and dual-lane details were not re-adjudicated | dual-engine lane is relevant, not a copy instruction |
| omlx @ 396847114fd1 | MLX serving plus native distribution and KV persistence | native app/server and hot/cold KV persistence are described (`README.md:46-48`) | no explicit roadmap read | current distribution details were not re-adjudicated | distribution/KV axis is already consumed |
| openai-openapi @ 62d7cac5fbb5 | OpenAI wire specification | specification and generated-artifact policy are present (`README.md:22-24`) | no explicit roadmap read | generated artifacts must be checked against the spec, not memory | consumed as the wire authority |
| openclaw @ ba11a8bb3fc3 | local assistant, channels and pluggable models/harnesses | local assistant/channel/plugin shape is present (`README.md:18-20`) | no explicit roadmap read | `scripts/dated-todo-scan.mts` is a scanner, not evidence of a roadmap | distribution wedge; no direct adoption decision |
| opencode @ 781a52dfe1eb | contract-first API and replayable HTTP harness | desktop beta is documented (`README.md:65-72`); API/codegen/replay remains dated registry evidence | no explicit roadmap read | current implementation details were not re-adjudicated | contract/replay axis; no new surface without a consumer |
| pi @ 3604020428e6 | minimal extensible agent harness | minimal harness is documented (`README.md:15`) | no explicit roadmap read | the auto-close policy at `README.md:11` is intake policy, not delivery work; deferred tools/code mode/docs-lift details remain dated registry evidence | relevant harness patterns; no wholesale architecture import |
| qwen-code @ 5f94f7f45e78 | coding agent across terminal/editor/desktop/browser | multi-surface agent is present (`README.md:10-30`) | agent teams/arena/workflows are experimental or opt-in (`README.md:30`) | current trust/self-mod details were not re-adjudicated | workspace trust/self-mod axis; no direct adoption |
| rllm @ 61cbf29be16c | agentic reinforcement learning across harnesses/backends | RL framework is present (`README.md:8,20`) | no explicit roadmap read | unread beyond README; no current verdict | training-side; out of current product scope |
| sam-3d-body @ b5c765a0d89d | single-image full-body 3D human mesh reconstruction | reconstruction model and demo are documented (`README.md:3,23,82-95`) | no explicit roadmap read | checkpoints require access and heavy Python dependencies (`INSTALL.md:16-53`) | 3D research; no Swift consumer found, out of current scope |
| sglang @ 77e06aadf777 | agentic inference serving and compatibility | inference framework is present (`README.md:21-23`) | no explicit roadmap read | current compatibility/permission details remain dated registry evidence | consumed as a compatibility second opinion |
| software-agent-sdk @ 4e5990987e4d | OpenHands agent SDK/server/tools/workspace | SDK APIs are present (`README.md:30-32`) | no explicit roadmap read | loop/status-owner details are from the 12-23 registry read, not this HEAD | loop/status-owner pattern is relevant; no architecture import without owner call |
| splash @ 9b9c018a3c98 | local Apple Silicon inference product | local inference engine and agent/API support are present (`README.md:7-9`) | no explicit roadmap read | detailed product gaps are dated registry evidence | product-twin comparator |
| terminal-bench @ 567c989ec147 | continuous agent benchmark | continuous benchmark and public roadmap are documented (`README.md:8-12`) | no explicit roadmap read at this object | task bugs and sandbox requirements remain operational concerns | benchmark hygiene confirmation; no new product surface |
| tokenspeed @ 618fe9d4fd13 | datacenter agentic inference engine | scheduler/control-plane design is present (`README.md:9-13`) | no explicit roadmap read | Apple backend support was not re-adjudicated at this HEAD; old “no Apple” claim is not reused | axis only; no direct stack fit established |
| uni-agent @ e205e5b8b5a5 | long-horizon agent training/evaluation | training/evaluation framework is present (`README.md:24-26`) | no explicit roadmap read | training-side and unread beyond README | out of current product scope |
| unsloth @ 6e8153c1361a | desktop model run/train | desktop run/train app is present (`README.md:6,23`) | no explicit roadmap read | AGPL/licensing boundary was recorded in the dated registry | train+run axis only; license review required before any borrowing |
| vllm @ 60d790863c71 | compatible serving and intake policy at scale | serving stack is present (`README.md:10-17`) | no explicit roadmap read | current compatibility details remain dated registry evidence | consumed as a compatibility judge, not copied |
| vllm-metal @ 52f5d103327b | vLLM backend on Metal | Metal plugin and request-aware attention path are present (`README.md:12,37`) | no explicit roadmap read | mostly outside the Swift-native engine stack | axis only; no direct adoption |

## What this snapshot changes

1. It closes the registry coverage hole without inventing verdicts: `Agent-Venus`, `MHR`,
   `mistral-vibe`, and `sam-3d-body` now have rows in `comparator-repos.md`.
2. It prevents two common mistakes: a historical roadmap is not a current roadmap, and consumption
   of `mlx-swift-lm`/`coreai-models` is not proof of upstream engineering quality.
3. The actionable ocoreai needs remain the existing ones: honest configuration/permissions and
   recovery, visible GUI/AX state (`docs/agent/open-items.md`: “GUI e2e proves the window, not the
   driving”), model/tool-surface drift checks (“A turn's tool surface costs 19 points”), real
   external harness/ACP round-trips (“The ACP face ships what it proves”), CoreAI/macOS 27 live
   verification (“CoreAI / macOS 27 items unverifiable on this host”), and adoption evidence
   (`docs/agent/adoption-runbook.md`). This audit does not create new product gates or authorize
   feature growth. The worktree's separate uncommitted configuration/permission changes are not
   certified by this audit.

## Snapshot drift and high-relevance recheck

The matrix remains pinned to the objects above. At re-check, **19** clones had moved: `OpenHands`
`5d0ac00dcaa5` → `85ee9221e6d0`; `Rapid-MLX` `7a5d59ba3c18` → `4c4dfd836273`; `TensorFold`
`ccce693d0b2c` → `9e0e959d68a0`; `claude-code` `077956b3526c` → `31efb8eb37ff`; `codex`
`2c3aa99b28a4` → `57b4f222c3bf`; `hermes-agent` `03c5a0cdb689` → `9365f4c0ff07`; `llama.cpp`
`a08d6ab72931` → `3aac6b7107c8`; `mlx` `9c1911c470ad` → `e297bd95964d`; `mlx-serve`
`13b787717fd0` → `0c1c66f19246`; `oh-my-pi` `6517637eb932` → `a5437f9f4403`; `omlx`
`396847114fd1` → `f0e19107e123`; `openclaw` `ba11a8bb3fc3` → `2911faedf7ba`; `opencode`
`781a52dfe1eb` → `feb5081958f5`; `pi` `3604020428e6` → `295ba95efc37`; `qwen-code`
`5f94f7f45e78` → `a7cc6284cd13`; `sglang` `77e06aadf777` → `6e20a5956ed2`; `tokenspeed`
`618fe9d4fd13` → `03e83fc1f2e5`; `unsloth` `6e8153c1361a` → `ed199df105c7`; and `vllm`
`60d790863c71` → `424e88f0f5a0`.

The highest-relevance drift rechecks are:

- `mlx-serve` current HEAD `0c1c66f19246`: `docs/plugin-sdk-roadmap.md:14-15` still marks MTP round
  policy not started and the parity harness not started; `TODO.md:9-14` still lists thinking-stream
  delivery, Responses defaults, prefix reuse and the iOS build gap.
- `oh-my-pi` current HEAD `a5437f9f4403`: `packages/coding-agent/src/daemon/modules/lsp.ts:1-12`
  still describes shared language-server processes and diagnostics/registrations/progress replay.
- `opencode` current HEAD `feb5081958f5`: `README.md:65-72` documents a desktop beta but does not
  establish the dated registry's API/codegen/replay verdict.
- `pi` current HEAD `295ba95efc37`: `README.md:15-19` still states the minimal harness pole and
  explicitly skips sub-agents and plan mode; `README.md:11` is intake policy, not roadmap evidence.
- `hermes-agent` current HEAD `9365f4c0ff07`: `README.md:25` still describes memory and reusable
  skills; `tools/todo_tool.py:1-3` is an in-memory revisioned task implementation, not a roadmap.
