# Adoption runbook. What the leaders run, with the cite that proves it

> Long form behind § *Adoption* in `AGENTS.md` and the rungs of `docs/agent/long-horizon-goal.md`.
> The ladder owns *order and falsifiability*; this file owns *mechanics*. What each mechanism is, which
> tree ships it, and `file:line` in a local clone. Every number is a dated snapshot with the command that
> re-measures it; a stale cell is yours to notice.
> Cites are written `../references/<tree>/<path>:<line>`; the gate that checked that form retired 11-16,
> resolves and verifies, and because a bare `README.md:20` would silently resolve against our own README.

## The leaderboard (stars are the only ranking GitHub publishes for a repo)

`curl -sL api.github.com/repos/<owner>/<repo>`. Api.github.com is authoritative for HEAD (§ Upstream), a
mirror proves content, never HEAD.

Age and rate are columns now, because 10-28's re-measure turned up an eleven-week-old tree that outran
every premise here. Re-measure: `curl -sL api.github.com/repos/<owner>/<repo>`, then
`stars ÷ (today − created_at)`; the shape, not the number, is what the ladder reads.

| repo | stars | age d | **stars/day** | forks | open iss+PR | what the number is made of |
|---|---|---|---|---|---|---|
| openclaw/openclaw | 393 221 | 338 | **1 163** | 82 663 | 7 694 | local-first assistant; 6 native apps + 20+ chat channels |
| deepseek-ai/deepseek-harness | 263 687 | 76 | **3 469** | 31 890 | issues off | agent harness, everything-a-plugin; issue tracker disabled, Discussions on |
| NousResearch/hermes-agent | 257 756 | 463 | 556 | 56 519 | 51 492 | agent harness + skills/plugin catalog |
| anomalyco/opencode | 222 385 | 546 | 407 | 29 767 | 3 865 | terminal coding agent; 22 README locales |
| ollama/ollama | 185 027 | 1 220 | 151 | 18 659 | 4 468 | local server, two engine families behind one API |
| openai/codex | 131 273 | 563 | 233 | 20 739 | 25 124 | terminal agent + IDE + cloud surfaces |
| earendil-works/pi | 118 294 | 445 | 265 | 15 153 | 380 | minimal coding agent; extensions over core |
| vllm-project/vllm | 95 715 | 1 357 | 70 | 24 070 | 9 616 | serving (not an agent) |
| OpenHands/OpenHands | 92 031 | 959 | 95 | 12 227 | 1 138 | agent platform |
| aaif-goose/goose | 55 836 | 796 | 70 | 6 480 | 530 | agent platform + ACP |
| sgl-project/sglang | 38 288 | 1 024 | 37 | 9 937 | 6 210 | serving (not an agent) |
| Niko1221/Strata | 34 577 | 34 | **1 016** | 3 708 | 955 | local-AI product: desktop app + agent terminal + multi-backend engine |
| jundot/omlx | 23 108 | 257 | 89 | 2 071 | 573 | MLX server + native menubar app (closest published distribution analogue) |
| apple/coreai-models | 2 225 | 142 | 15 | 242 | 48 | our pin 2 |
| ddalcu/mlx-serve | 2 114 | 253 | 8.4 | 227 | 84 | MLX serving; 55 area guides |
| ashhart/TensorFold | 1 505 | 131 | 11 | 310 | 143 | Zig Metal engine + packaging |
| ml-explore/mlx-swift-lm | 848 | 391 | 2.2 | 445 | 127 | our pin 1 |
| **uingei/ocoreai** | **1** | 136 | **0.007** | **0** | **0** | this repo |

Two numbers decide how the ladder reads. Effort, 10-28 (commits/emails: one 14-day window, `git log
--since='14 days ago' --oneline | wc -l`; emails `--format='%ae' | sort -u`; tags totals, `git tag | wc -l`):
openclaw 11 359 commits / 543 tags / 320 emails, hermes-agent 5 714 / 234, TensorFold 2 724 / 50,
Strata 2 381 / 67, deepseek-harness 1 570 / 33, opencode 1 126 / 1 156, codex 587 / 1 501, ollama 62 / 719,
**ours 295 commits / 4 authors / 1 tag (`v0.1.14`); 317 re-measured 11-01.** Rate is the finding that had to
delete a sentence: this file claimed the field's best sustained rate is ~150/day and openclaw's total is
"~7 years of growth". Measured 10-28 the category's own record is **263 687 stars in 76 days**
(deepseek-harness, 3 469/day), with openclaw at 1 163/day and Strata. Created 2026-09-24, the closest
product shape to ours. At 1 016/day on 3 708 forks. So #1 is not bounded by arithmetic, elapsed time, or
engineering throughput; it is bounded by whether something outside the repo defaults to it. Two of the
three fast movers are institution-shipped (DeepSeek AI ships `dsh` under its own homepage; openclaw is the
501(c)(3) that employs its team and signs its releases), the mechanism a 1-star repo does
not have, and the honest response is the wedge rank in `docs/agent/long-horizon-goal.md` § Rung zero:
be *consumed* (rungs 1 and 6) rather than be admired. A star count stays a pruned estimate: the morning pass
found opencode 419 stars *below* its own two-day-old snapshot, and today every tree read higher than that
pass, which does not undo the pruning. It proves one delta cannot show it. No rung targets a day-delta; the
column ranks machines, not resolutions.

## The install machine (every tree in this set has all four parts)

- **An installer that provisions its own runtime**, so the reader's machine is not a premise:
  `../references/openclaw/README.md:30`, `../references/pi/README.md:28`, `../references/codex/README.md:19`,
  `../references/opencode/README.md:50`. Ours: `swift build -c release`, or a DMG behind a tag that does not
  exist, plus the Gatekeeper right-click that `README.md` documents.
- **A package manager, ideally self-serve:** `../references/codex/README.md:47` (brew cask), and
  `../references/omlx/README.md:58`, `brew tap jundot/omlx <repo-url>`, whose formula lives in the repo
  (`Formula/omlx.rb`), so publishing a release needs no third-party merge. A cask/tap is the difference
  between "readme archaeology" and one line.
- **Update inside the app,** so the second install costs nothing: `../references/omlx/README.md:53`
  (auto-update plus a `~/.omlx/bin/omlx` shim so terminal commands *and Apple Shortcuts* drive the
  app-managed server), and openclaw ships `appcast.xml` + `appcast-arm64.xml` + `appcast-x86_64.xml`
  (Sparkle). Ours: `Sources/ocoreai/Core/UpdateCheck.swift` parses the latest release and hands back a
  *release-page URL* for the Settings screen. A notification, not an update.
- **Degraded install, not failed install:** `../references/omlx/README.md` ships the native kernels behind
  an optional flag (`--with-custom-kernel`, needs full Xcode) so a machine without Xcode still installs.
  That is invariant 2 applied to packaging: install what your machine measured, and say which half you left.
- **Channels and release shape:** canary vs stable (`hermes-agent` `canary-release.yml`,
  `stable-release-publication.yml`), a rehearsed release (`opencode` `release-dry-run.yml`,
  `nightly-beta.yml`), and goose's version-bump-PR → release-branch → close-on-tag trilogy
  (`create-version-bump-pr.yaml`, `close-release-pr-on-tag.yaml`). Ours is two files now: the DMG's build
  half rehearses on `main` under `contents: read` (`package.yml`); only publish is tag-gated and unrun.

## The intake machine (what 320 author emails in 14 days costs)

- **vllm** `../references/vllm/AGENTS.md`. The policy an AI-assisted contribution must satisfy: `:8`
  duplicate-work checks as runnable `gh` commands, `:21` no low-value busywork PRs (a lone typo is not a
  contribution), `:27` no pure code-agent PR. A human must defend it, `:35` a user-visible change updates
  the rendered docs *in the same PR*, `:39` fail-closed: if it is duplicate or busywork, do not proceed,
  return the reason. Our analogue of `:8` is "grep for the mechanism that already exists", applied to
  symbols; nobody has written it for issues and PRs yet.
- **mlx-swift-lm** `../references/mlx-swift-lm/AGENTS.md`, `:5` AI-generated code is allowed, code you
  cannot explain is not, and AI-drafted prose is allowed only if the human read every word; `:24` the agent
  may draft a PR description and **may not open the PR, issue, or reply on the author's behalf**, with the
  refusals scripted verbatim so the boundary is not improvised per session.
- **pi**, `.github/APPROVED_CONTRIBUTORS` (411 lines) as merge policy in data, and `README.md:40`
  `npm install -g --ignore-scripts` as an explicit supply-chain contract (a normal install runs no
  lifecycle scripts).
- **opencode**. Intake closed by bots (`triage-close-issues.yml`, `triage-close-prs.yml`,
  `triage-pr-standards.yml`, `triage-contributor.yml`), and 22 README locales kept fresh by
  `bot-docs-locale.yml`. Latency is the product: 3 865 open issues at 222 k stars.
- **deepseek-harness**. Intake and review as *code with its own tests*: `.github/issue-management/`
  (`policy.mjs`, `rules.mjs`, `lifecycle.mjs`, beside `policy.test.mjs`) and `.github/review-ownership/`
  (`approval-policy.json`, `author-weight.mjs`, `check-approval.test.mjs`) publish an approval **weight** per
  reviewer derived from blame ownership, delegable in points, surfaced as a check by
  `.github/workflows/weighted-approval.yml`. That is one step past sglang's permissions-as-data: who may
  approve is itself data, unit-tested. It runs at 263 k stars with `has_issues: false`. The tracker is off,
  the policy is the queue.

- **openclaw**. Governance in the README: a 501(c)(3) that employs the core team and signs releases, with
  donors listed and expressly *not* owners ("OpenAI is a donor, not an owner"), plus `VISION.md` and a
  docs site. Institution, not vibes, is what a stranger delegates to.

## Agents as clients. The rung the audit says to take first

The leader does not compete with a local engine, it **consumes** one: "Models and agent harnesses (Claude,
Codex, local models) are plugins you can swap" (`../references/openclaw/README.md:20`). Every harness tree
here needs a model behind it; ocoreai is the only tree that is model *and* harness on one die, offline, with
no key. So the wedge is not to out-loop codex. It is to be the local-model plugin those loops install.

What that costs, and what landed 10-28/29 (the audit's first pass over-claimed the gap: it had not
read `GET /v1/capabilities`, invariant 2 cuts both ways):

- **The instrument runs the artefact**: `scripts/probes/39-skill-contract-exec.sh` boots its own server and
  executes every marker, 14 `exec:` on the scripted lane (nothing resident) and 5 `exec-model:` against a
  ready checkpoint. Flooring its own marker counts at 12/4 so a scan that stops matching is red, not
  vacuously green. CI runs it as its own step since 10-29 (7 s on the runner).
- **A real harness consumed the wire, measured 11-27**: Claude Code 2.1.332's own
  `/v1/messages?beta=true` request (captured live: `context_management`, `output_config`, adaptive
  `thinking`, a `role:"system"` message, 12 tools with cache_control blocks) replays green against the
  bridge, and a headless `claude -p` turn completes end to end against a resident checkpoint. That replay
  convicted a 2.3x counting lie the harness would budget on (tools were never in the counted prompt; the
  seam and probe 02's arms are the fix and the gate; round in `CHANGELOG.md`). The marketplace install
  (`/plugin install ocoreai --marketplace uingei/ocoreai`) validates green on `claude plugin validate`
  (Provides: skills: ocoreai) — install and consumption are now both measured, not promised.
- **The wedge's own harness consumed the wire, measured 12-09**: OpenClaw 2026.12.5 — the tree this runbook
  quotes for "local models are plugins you can swap" (`../references/openclaw/README.md:20`) — is installed
  here and registered `ocoreai` as an `openai-completions` provider through its official
  `config patch` route, then finished a write-file task on its own loop (`write` tool once, the exact token
  on disk, our log self-proves two `Assembled prompt` turns, `winnerProvider=ocoreai`, `fallbackUsed=false`).
  Two consumer-side registration facts, both honest on our face: the model id is the one `/v1/models`
  advertises (a bare short name 404s `model_not_found` — the exact-match shape every engine ships, omlx
  `model_alias` / vllm `--served-model-name`; no alias mechanism until a consumer needs one), and the
  `--local` embedded runner resolves the provider `apiKey` as an auth-store reference, so the first turn
  needs `openclaw models auth paste-api-key --provider ocoreai` (any value; the wire is loopback).
- **The re-run recipe landed 12-12 (re-measured on the day's release binary)**: boot
  `OCOREAI_ENABLE_HTTP=1 OCOREAI_HOST=127.0.0.1 OCOREAI_PORT=8100 OCOREAI_APPROVAL_POLICY=auto \
  .build/release/ocoreai serve < /dev/null` — with the GUI app running, add `OCOREAI_ALLOW_MULTI_INSTANCE=1`
  (the GUI holds the single-instance lock; the probes' sanctioned co-existence path), then
  `~/.openclaw/bin/openclaw agent --local --model ocoreai/LiquidAI/LFM3-1.7B-MLX-4bit --session-key <fresh>
  --json -m <task>`. Pass absolute paths in the task: openclaw's `read`/`exec` resolve relative paths against
  its own process workspace, not the launching cwd. Verify the deliverable's file bytes and the server log's
  own `StdTurn`/`Prefix cache reused` lines, never the exit code. The 12-12 round: a three-file sum task,
  `answer.txt` = `595` digit-for-digit against the fixture's pre-computed sum; four `StdTurn` turns all eos,
  divergence 0/2/6/8 climbing with the tool messages, reuse 16270/16544 → 16794/16847, last-turn
  firstToken 8926 → 178 ms.
- **12-14 re-run on a seeded bug-fix task, consumer registration fact #3**: register arms filtered by
  `state == "ready"`, never by bare id. The `/v1/models` list also carries on-disk weights with no
  runtime for the architecture (`state: "unsupported"`); an id taken without the filter gets a 400
  `model_unsupported` naming the cause and pointing at a ready id — our face degrades honestly, the
  trap is consumer-side. The round itself: OpenClaw `--local` on the LFM3 ready arm finished the fix
  loop on its own (read → edit `> 3`→`>= 3` → re-run tests → report), deliverable verified at the file
  bytes, four `StdTurn` turns all eos, reuse 16514/17341 → 17501/17701, and the harness-side usage
  carried our accounting (`cacheRead=51355`, `state: available`).
- **12-15 re-run on the 35B tier — consumer registration fact #4**: the provider models
  list is per-tier — a new arm must be added before use (`openclaw config patch` with the
  full models array; arrays replace, dry-run first). The same seeded bug-fix shape finished
  on `mlx-community/Qwen3.6-35B-A3B-4bit` (six `StdTurn` turns all `stopReason=stop`,
  deliverable byte-verified, harness usage `cacheRead=86020` — our accounting carried). The
  `reasoning:false` noise is isomorphic to LFM3's: consumer-side, not our face.
- **12-15 second harness: codex-cli 0.162.1 × the responses face, no config edits** — the
  provider rides `-c` overrides (`model_provider=ocoreai` +
  `model_providers.ocoreai.{name,base_url=http://127.0.0.1:8100/v1,env_key=OCOREAI_API_KEY,
  wire_api=responses}`), so the owner's `~/.codex/config.toml` stays untouched. exec-mode
  gotchas, both measured the same session: the fixture dir must be a git repo (or
  `--skip-git-repo-check`), and codex reads stdin unless it is closed (`< /dev/null`). The
  round itself: seeded threshold bug on the 35B ready arm, one line (`> 3` → `>= 3`), tests
  file byte-identical to the seed, manual re-run `OK`, our prefix lines in the server log
  (`Prefix cache reused 10465 of 10490`), harness token count (11 189) booked off our usage
  fields. The session's one ERROR line is codex reaching for `chatgpt.com/backend-api/ps/mcp`
  — consumer-side noise, not the wire.
- **12-16 second green on this harness — and the loop was ours.** The installed app served its own
  :8080 first (launch with zero `OCOREAI_*`, `/health` answers within 1 s — the trait fix holds on
  the shipped bundle), and the green task ran on the `serve` lane with
  `OCOREAI_APPROVAL_POLICY=auto`: an unattended round needs the env — the shipped `interactive`
  default fail-closes a wire caller's destructive calls (mechanism convicted and re-measured in the
  round-2 bullet below; this bullet's first wording, "parks on a GUI approval dialog", was wrong).
  Same seeded shape on the
  35B `template_ignores` arm: `git diff` carries exactly the `> 3`→`>= 3` line,
  `python3 test_discount.py` prints `OK` with exit 0, the server log carries the executions
  (`Tool 'exec_command' auto-approved (policy: auto)` ×7, `StdTurn ... reason=eos`), and the one
  ERROR line is the same `chatgpt.com/backend-api/ps/mcp` consumer-side noise. Consumer
  registration fact **#5**: codex exec always sends `reasoning.effort`, so against a
  `template_ignores` arm the only arm-safe setting is `-c model_reasoning_effort=none` — `none` is
  the spec's non-demand word and the face passes it; a demanded word (`xhigh`, the owner's config
  default) still earns the honest 400, correctly. **And attribute the loop honestly**: codex's
  `exec_command` hits our own registry's same-named tool, so the engine executed the whole fix
  server-side (open-items row `tool_results_unpublished`); codex's own rollout recorded zero
  `function_call` items. That is consumption — the harness carried the task in and the artifact
  out, byte-verified — but never report such a round as "the harness's loop drove the engine".
- **12-16 round 2 — the interactive wall measured (the park claim convicted), and the ownership
  split read off the rollout.** Three unattended runs of the same seeded task, zero `OCOREAI_`
  policy env: the installed app's own :8080 (35B), the serve lane on LFM3, the serve lane on 35B.
  **The wall is a fail-closed denial, not a GUI park**: every wire face marks its dispatch headless
  (`ResponsesHandler.swift`'s comment: "fail closed rather than park on the broker"), so under the
  shipped `interactive` default the first destructive call earns
  `Tool 'exec_command' requires approval but caller is headless — denying fail-closed`, the reason
  rides back to the model for recovery (`surfacing to model for recovery: denied(reason: "denied:
  interactive approval is not available on this (headless) channel")`), the turn completes at `eos`,
  the model narrates "tool access is restricted", the fixture stays seeded, and codex exits 0. A
  parked dispatch cannot produce a completed turn — the completion shape convicts the park; the
  approval banner belongs to the GUI lane a wire caller never reaches. Consumer registration fact
  **#6 — ownership follows the name collision**: of codex's declared 12 tools the server log splits
  `whitelist route (3 local + 9 caller-only of 12)`; caller-only names hand back per the OpenAI
  contract (`Tool call returned to caller (declared here, owned by the client)` — the rollout jsonl
  recorded 3 `function_call` items: `list_mcp_resources`, `read_mcp_resource`×2, which is why the
  round-1 zero-function_call reading was about collision names only), while the 3 colliding names
  (`exec_command`/`write_stdin`/`view_image`) execute in our registry — codex's own
  `--sandbox workspace-write` bypassed by a name collision (open-items row, owner-held three-way).
  Consumer registration fact **#7 — the exit code never reports task success**: all three runs exited
  0 with the task undone; verify the artifact bytes and the server log, never the rc. Arm shapes
  differ to the same place: LFM3 hallucinated `read_file` (rejected by name `undeclared_tool` — the
  upstream #812 shape working) and its handed-back `request_user_input` met codex exec mode's own
  wall (`request_user_input is unavailable in Default mode`) → a "still waiting for your response"
  turn. Side finding registered, not fixed: both on-disk embedder checkpoints fail to load against
  the pin (every wire turn logs it via post-turn `SemanticSearch` indexing; `/v1/embeddings` answers
  the retry-baiting `503 overloaded_error` — open-items embedder row).

## The first screen. Twenty lines decide

- **Badge the artefact, not the language**: opencode `README.md:12-14` (Discord members, npm version,
  release-workflow status), omlx `README.md:12-14` (license, Python range, **platform: Apple Silicon**. The
  reader self-selects), hermes-agent `README.md:10-16` (docs site, Built-by-Nous, three locale badges).
  `README.md:5-8` here badges Swift, platform, license and CI: the language, not the thing to install. A
  version badge is unreachable until a tag exists. Rung 1's second cost.
- **Route, do not describe**: codex `README.md:6-8` sends the IDE / desktop / cloud reader elsewhere before
  line 10, then installs in one line at `:19` (`brew install --cask codex` at `:47`); pi `README.md:21` lists
  interactive / print-JSON / RPC / SDK; omlx `README.md:23-28` anchors Install · Quickstart · Features ·
  Models · Benchmarks. Ours has no anchor nav and no install one-liner.
- **Show it working before it loads**: Strata ships the built UI and `npm run preview:ui` renders it on isolated
  simulated data, so a stranger sees the product with **no model resident** (`../references/Strata/apps/host/README.md:10`).
  Our nearest equivalent is CI-only (`scripts/e2e-gui-app.sh`, `GUI_REQUIRE_PIXELS`). It proves pixels to a
  runner, not to a stranger. Named pattern, no task assigned: a first screen is rung 2's to floor.
- **The policy line is a feature**: pi `README.md:11` says new-contributor issues and PRs are auto-closed and
  maintainers review them daily, and `:19` that Pi "skips features like sub-agents and plan mode. Ask Pi to
  build what you want". A promise about answering, and a named non-scope, both read as finished.
- **Locales are a channel**: opencode ships 22 README locales (`README.md:17-32`), hermes-agent 3
  badge-linked. Our P18 rule (English by default, exactly one Chinese file) is the owner's decision and it
  caps this channel. Recorded as a priced cost of a rule, not a licence to break it quietly.
  deepseek-harness keeps exactly one English and one Chinese file too, and pairs them per heading by
  hash (`README.i18n.yaml`, re-recorded by one command), so a mirror that drifts is machine-visible: a second
  language without a bot.

- **Name the preview and the danger on the first screen**. Deepseek-harness puts `SAFETY.md`, `BENCHMARK.md`
  and `BRAND_GUIDELINES.md` at the root and states "THERE WILL BE COMPATIBILITY-BREAKING CHANGES" above the
  run command; openclaw puts its privacy contract in README ¶2 with the telemetry doc named in the same
  sentence and one flag to silence it, plus `VISION.md` at the root. Ours carries a "Measured vs declared"
  block (the right instinct) and **zero** privacy or telemetry sentences in `README.md`. The cheapest line a
  local-first product can own, and the one a stranger checks before typing a model's worth of secrets.

## The proof surface. A gallery we own but do not publish

- pi publishes a **model catalog from CI** (`../references/pi/.github/workflows/publish-model-catalog.yml:1-14`),
  gated by a compatibility check and a minimum-version protocol (`scripts/check-model-catalog-compat.mjs`,
  `scripts/model-catalog-minimum-version.mjs`). vllm gives each feature its own page and documents how to
  extend it (`../references/vllm/docs/features/reasoning_outputs.md:441`).
- Our equivalent needs no new machinery and is invariant-2 native: `/v1/models` already publishes
  per-checkpoint *measured* verdicts (`vlm`, `max_model_len`, `toolCallDelivery`, `reasoningEffort`,
  `videoInput`) and `scripts/eval/` holds a 39-task scoreboard. A generated README table plus `models.json` (absent),
  refreshed by a probe with its command beside it, puts a measured gallery where strangers look. The
  leaders' galleries are adjectives, so here honesty is also the louder surface.

## Corrections and new baselines (10-28)

- **Bind a comparator to its `origin`, never to a well-known org** (twice in one pass):
  `../references/pi` is `earendil-works/pi` (**118 294 stars**) while `badlogic/pi` measures **102**; `coreai-models` is `apple/coreai-models`, and `ml-explore/coreai-models` is a
  404. A mechanism claim bound to the wrong org is worthless even when every line in it is true.
- **Intent and load**, unmeasured here before. Watchers: openclaw 1 696, hermes-agent 984, opencode 859,
  codex 666, vllm 607, **ocoreai 0**. Open issues+PRs (the API counts both together): hermes-agent 51 482,
  codex 25 097, vllm 9 609, opencode 3 853, **us 0**, and opencode answers its 3 853 with **five** triage
  workflows (`.github/workflows/triage-*.yml`). That is what the load costs; the load is not optional if the
  stars are wanted. Two settings cost nothing and 6+ trees already have them: Discussions is on for pi, codex,
  omlx, vllm, sglang and mlx-swift-lm and off here, and a homepage is set for 6 of the nine others.
- **The 20th tree, and what a tracker costs** (`deepseek-ai/deepseek-harness`, same day): 263 687 stars,
  1 115 watchers, Discussions on, homepage set, and `has_issues: false`. It carries 263 k stars with the
  issue tracker **switched off**, intake handled by policy code in `.github/issue-management/` instead of a
  queue. Our row is the cheapest delta on this page and is still unpaid: watchers **1**, Discussions **off**,
  no homepage, root `VISION.md` absent (openclaw ships one; a stranger reads it to judge direction).

## Not in this runbook

Star-buying, follow-trading, launch-week theatre, and any figure that has no command next to it. Adoption
machines are borrowed; the claims a stranger acts on stay gated by § *Two invariants* in `AGENTS.md`.
