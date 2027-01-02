# Open. Measured, unresolved

The long form of § Open in `AGENTS.md`, which owes only the address. Nothing here is a capability claim:
where a number is unmeasured it says so, and where a fix is blocked by the host or by upstream it names
which. A resolution goes to `docs/agent/closed-items-log.md`; a decision becomes a rule in `AGENTS.md` or
the area guide, with its gate. Per-item evidence is in `CHANGELOG.md` (grep the symbol).

Lines rot, symbols do not: cite the symbol, never a bare `File.swift:123` (a line number survives only
as a frozen finding or under a pin/marker — root § How we work). `scripts/cite-hygiene.sh` reports the
bare-cite count per living-prose file (this file carried 55 at the 12-11 audit); conversion is
opportunistic — a wedge round that touches a bullet fixes that bullet's cites, and none is translated on
its own account (the 12-03 repair-queue ruling). Exempt from the count: pinned cites (`at pin <sha>`,
`at HEAD`) and comparator cites (a `~/references` tree, hand-read and content-unverified by its own
row). The script is a report, not a gate: new gates are frozen until `ours-adoption` moves, and the
line-cite-anchor gate that blocked on this shape was retired 11-16.

## Batch 01-02. Model-switch durability residual

- **In-flight turn drain is unproven (UI/).** `SessionCompressor.forkSession` copies rows present at fork time; `ChatState.cancelInference` starts an asynchronous interrupted-row write and an active `chat` can still be finishing. The deterministic ordinary and UI-interrupted cases pass, but they do not prove that a late stream write cannot miss the fork. Closing condition: fault-inject a late old-turn write during a model switch and prove either a drained fork containing it or a refused switch with the old binding intact. Whose call: the next GUI/model-switch round.

## Batch 01-02. Shutdown lifecycle residual

- **The 30-second shutdown timeout still needs a fault-injection verdict (App/, Headless/).**
  `OcoreaiEngine.stop` catches the `withTimeout` failure and then continues toward releasing the
  engine and semantic-search references. No test has forced an accepted drain past that deadline, so
  this is an unverified residual risk, not a claim that every timeout crashes. Closing condition:
  inject a drain that exceeds the deadline and prove whether MLX teardown waits for accepted work;
  if it does not, make teardown conditional on a clean drain. Whose call: the next headless lifecycle
  round.

## Batch 12-23b. One row opened by the transcript-parity round

- **Prose between fences renders raw while the no-fence branch decodes (UI/).** Measured 12-23 by
  reading the site: `SegmentedContent`'s `.text` case renders `Text(segment.text)` plain, while
  `ContentRouter`'s no-fence branch decodes inline markdown via
  `AttributedString(markdown:interpretedSyntax:.inlineOnlyPreservingWhitespace)` — the same prose
  shows `**bold**` raw in a fenced message and bold in an unfenced one. The no-fence branch's own
  comment records that it was fixed for exactly this reason ("displayed raw markdown syntax instead
  of formatting"); the fenced branch was missed by that fix. Not fixed in the parity round: the
  decode decision has no assertable unit surface today (SwiftUI `Text` is not Equatable), and an
  ungated rendering change does not meet "a gate you did not run is not green". Closing condition:
  a pure decode seam whose verdict (decoded vs plain fallback) is assertable, or a live GUI re-read
  showing fenced prose formatting identically to the unfenced branch. Whose call: the next GUI
  round that touches `MarkdownMessage`.
  **Closed 12-23 —** the decode moved to `InlineMarkdownText.decodedInline`, and
  `MarkdownProseDecodeTests` asserts its decoded-vs-nil verdict (red sample: forcing the seam to nil
  reddens both decode arms; restored, green). Both `ContentRouter` branches render through the one
  `InlineMarkdownText` view, so fenced prose decodes like unfenced prose and gained the fallback's
  `.textSelection`. The wiring layer (both branches calling the shared view) stays ungated, per this
  row's own boundary; a live GUI re-read remains the alternative closing path for a future round.

## Batch 12-23. Two rows opened by this round

- **The scaffold deletion initially landed against its own pre-registration; the required A/B has now
  run and the frozen rule returns DELETE** (Skills/, eval/). `scripts/eval/scaffold-ablation/PREREGISTRATION.md`
  froze the rule before any arm ran and its third case reads "an unrunnable arm is not a verdict: the row
  stays open, **the deletion does not land**". At the time of the deletion the arms had not run, and the
  deviation was stated rather than explained away: the *cost* was measured (+82/+59/+42 prompt tokens by
  band), while the *benefit* had never been measured. **Resolved 12-23:** two release builds at the same
  HEAD `ec0cdf08` were run in isolated worktrees, with arm A restoring the scaffold and arm B retaining
  its deletion. The default 45-task set ran at k=3 interleaved A,B,A,B,A,B on
  `LiquidAI/LFM3-1.7B-MLX-4bit`: A `42,42,41`, B `42,42,41`, with 135 paired cells, b=1, c=1 and exact
  McNemar p=1.0. All conditions matched except `binary`; there were zero faults. B is not below A, so the
  frozen rule says **delete**; this verdict is scoped to that checkpoint and task set, not a claim about
  every model. Raw results are in `/tmp/ocoreai-scaffold-results-1223`. The pre-registration was not
  edited and no new gate was added: `_conditions.py`'s `binary_token()` and `_repeat_stats.py`'s binary
  hypothesis accepted the pairing.

- **The post-turn index still fans out one task per message (Handlers/, SQLite/).** Measured 12-23:
  `persistConversation` wraps each added row in its own `Task`, and `SemanticSearch.embedMessage`
  spawns a second `Task` inside itself, so the outer one buys nothing — `embedMessage` is `async` only
  to be callable from the handler. The load race this round closed was the expensive half; what
  remains is N serialized forward passes where one batched call would do, and **the batch seam
  already exists** (`EmbeddingService.embedTexts` / `embedTextsDetailed`, already used by the wire's
  `/v1/embeddings` at `ChatCompletionsRouter.swift`'s `embeddingsHandler`). So this is
  "extend an existing seam", not new machinery: collect the turn's `(rowId, text)` pairs and make one
  call. Held this round for an ownership reason, not an engineering one — the call site is in
  `ChatHandler.swift`, which another session is mid-edit on (two hunks removing `ThinkingTelemetry`),
  and committing that path would commit their unfinished work. Closing condition: one persisted turn
  logs one `Embedding model loaded` **and** the handler makes one indexing call; instrument is the
  same `serve` + one turn + `grep -c` pair, plus `ToolSurfaceHonestyTests`-shaped count if a scan is
  wanted. Whose call: whoever owns `ChatHandler.swift` next.
  **Closed 12-23, same day — the ownership blocker ended when that session's refactor landed.** The
  handler now collects the turn's rows and makes one `SemanticSearch.indexMessages` call; the
  per-row `embedMessage`/`embedMessage_impl` pair is gone (it had no second caller). Both halves of
  the closing condition measured on one turn against a throwaway `OCOREAI_DATA_DIR`: one
  `Embedding model loaded`, one indexing call, zero `semantic embed` warnings, and **5 rows / 5 rows
  carrying a vector** — so the batch indexes rather than silently dropping. The count 5 is also the
  corroboration for the coalescing row above: five added rows were the five callers that raced one
  load. Gate: `PostTurnIndexBatchingTests`, red-sampled by deleting the assistant-row append.
  **What is not closed**: the batch has no upper bound, because the wire's own `embeddingsHandler`
  does not bound `input.texts` either. Adding one here would be an unrequested guard against a
  failure nobody has measured; if a large history ever bursts a single batch, that measurement is
  what earns the bound.

## Batch 12-22b. Two rows opened by the turn-ceiling round

- **The turn ceiling has no live end-to-end proof on a real model (Engine/, Tools/).** `TurnBudget`
  counts at the registry choke and both lanes ask `EnginePool.enforceTurnBudget`, and
  `TurnBudgetTests` decides every threshold and both model-facing strings against a real
  `ToolRegistry.call` — but nobody has watched a *whole runaway turn* end on it, because that needs a
  loaded model and a full budget spent. The instrument already exists: the registry logs
  `Turn tool budget exhausted for '<tool>': attempt N of ceiling M` at the refusal. Closing condition:
  the next k=1 board row (`scripts/eval/run.sh`) shows that line **absent** — present means the net
  moved into legitimate work and the number, not the test, is what changes. Whose call: whoever runs
  the board next.
- **The FM lane honours the ceiling but cannot enforce the stop (Engine/, macOS 27 only).** Every FM
  dispatch crosses `ToolRegistry.call`, so the refusal and its wording arrive there; what does not
  arrive is the stop, because the FM turn loop belongs to the FoundationModels SDK and
  `enforceTurnBudget`'s cancellation has no loop to leave. So on that route a model that ignores the
  refusal keeps paying refusals. Closing condition: on a macOS 27 host, an FM turn that calls again
  after the first budget refusal ends with a stated reason; today this host reports `CoreAI SDK
  present but platform < macOS 27`, so the FM path compiles out and nothing here can go red on it.
  Whose call: whoever runs a macOS 27 machine.

## Batch 12-22. Four rows opened by the constrained-decoding round

- **The constrained runners' no-double-feed has no gate that can go red on this host.** `EngineInference`
  's pipelined and legacy constrained runners used to accumulate every token and hand the whole list to
  `_flushResidualTokensAsync`, which re-decodes it into parsers that only append — so a constrained turn's
  answer reached the wire twice. Fixed 12-22 to the upstream shape
  (`CoreAILanguageModel.respondConstrained` sends `result.text` and keeps no accumulator). Verified by
  grep → compile → line read; **not** verified live, because all three constrained runners sit behind
  `#if canImport(CoreAI)` + `@available(macOS 27)` and this host reports `CoreAI SDK present but platform
  < macOS 27`. Closing condition: one `response_format` request against `/v1/chat/completions` on a macOS 27
  host, asserting the answer text appears once. Whose call: whoever runs a macOS 27 machine. `LegacyConstrainedDecodingStrategyTests` is the nearest home and drives the strategy, not the runner's tail, so
  it cannot carry this; no new gate was added (freeze).
- **An unknown chat role answers 200 here; both named judges refuse it.** Measured 12-22 against the debug
  bridge: `role:"developer"` → 200 and the instruction takes effect (`MessageBuilder`'s
  `instructionMessageRoles` already carries it, citing vllm and codex — upstream coreai-models reached the
  same place later, #637). But `role:"oracle"` and `role:""` both → **200** with a normal answer, while
  sglang refuses at the schema boundary (`sglang/.../openai/protocol.py:768-775`, a `Literal[...]` role) and
  #637 answers 400. Two of three authorities refuse, so the divergence is real. What the server does with it
  is *not* a drop, and the log names it: the request assembles as `[system,oracle,user]` (and `[system,,user]`
  for the empty role), so an unknown role is coerced into the system slot and the model obeys it. That makes
  the gap a contract-honesty one rather than data loss — the caller is told nothing is wrong when its role
  was never a role — and it makes the cost of closing it concrete: every client sending an unusual-but-
  harmless role starts failing instead of getting its instruction honoured. Owner call — this is a wire-contract
  change, not a defect fix, and the freeze holds unrequested surface growth.
  **Closed 12-31 —** `ChatCompletionRequest.validatedMessages()` and `ResponsesWire.validateMessageRoles()`
  now enforce `Message.supportedRoles` through the shared `Message.validatedRole` / `normalizedRole` seam,
  before model resolution or scheduler admission. The pre-fix scripted reproduction returned 200 for `oracle`
  and the empty role on chat and Responses; the fixed explicit chat, auto `/v1`, and Responses routes return
  400 with `messages[N].role` or the original `input[N].role` and value, while `developer` and valid case
  variants still return 200. `ChatMessageRoleTests` and probe 37 carry the regression; the final full suite
  is 3925 tests / 695 suites passed.
- **The U+FFFD hold-back in the two constrained strategies is upstream's, not ours to fork.** All three
  derived strategies hold a decode that ends in U+FFFD; upstream's own two carry the identical whole-delta
  `contains` check (`PipelinedConstrainedDecodingStrategy.swift:265`,
  `ConstrainedDecodingStrategy.swift:202`) and `VanillaDecodingStrategy.safeUTF8Prefix` is this tree's own
  unbounded trailing strip. coreai-models #673 fixed exactly this class in `StreamingTextDecoder` (which
  this tree does not mirror) without touching the constrained pair. Left as-is per "consume upstream, never
  author a local variant"; worth one upstream report if a real checkpoint ever emits a stray U+FFFD mid-turn.
- **The pairing ledger's red is pre-existing, and its three rows are two different kinds of gap.**
  `386653ac7`/`f254dd36a` name the same 15 commits: the `dd9d655bc` window, which the pin moved forward
  into and then **back out of** on 12-20 — those commits never shipped, and the retreat row
  (`39d4ca1b7 dd9d655bc..191bdfa76 0/0`) is the record of that. `a06f4b3ed` is different: a genuine forward
  bump (`d8d2de27f..191bdfa76`, the revision v0.1.21 shipped) that named 3 of 23 and left 20 unread. So one
  gap is bookkeeping about an abandoned window, the other is 20 commits nobody wrote a verdict for. Two
  exits for the first, none for the second but reading them: name the 20, or let a backward move cite the
  row it retreated to (a gate change — not made unilaterally, and the freeze holds the bookkeeping half).
  Whose call: the owner's. Measured 12-22; the row count and the split are `bash scripts/upstream-drift.sh
  pairing`.

## Batch rulings 12-03. The owner-call queue closes here

The owner handed the sweep ("继续", 12-03). Each ruling below is the decision; where a row still reads
"Owner call", this section supersedes that sentence, and the row stays in place for its evidence. Funding rule
after the pivot: a ruled fix is implemented when the wedge (real users of the coding-agent face) needs it, or
it waits honestly; every behavior change named here rides an existing flag or reverts in one commit.

- Timing convoy + loaded-host reds (`MCPStderrDiagnosisTests`/`EngineBusyAdmission`/`SleepSteerWake`/
  `EnginePoolLoadingGateTests`): neither a serial lane nor a wider budget. The arms assert release-vs-deadline
  ORDER; when one next reds the fix is a clock seam or a reseed, never a number widening.
- Nameless `tool_reference`: keep the silent drop (Strata shape). Ruled.
- Sessions TTL: honor the promise with a boot sweep of rows past the caller-configured `ttl_days`; destructive,
  so it lands with the wedge and logs its counts. Until then "retention" claims read unenforced.
- Pre-write syntax gate: keep paying the ~2-task board price — a stranger's corrupted file costs more than a
  scoreboard point. Re-measure opportunistically on the current baseline.
- `verify-order-before-done`: one re-measurement on the current binary + LFM3 baseline with the `python`/
  `python3` confound closed; that run, not the convicted veto, decides.
- AutoAB self-baselining: no. The loop keeps the operator-supplied base and stays parked under the freeze.
- CRLF fixture in the frozen set: no; `LineEndingFidelityTests` is the gate; byte fidelity is not the wedge.
- `response_format` beside `tools[]`: or-form tag landed 12-31 (engine veto gone); residual = checkpoint judgment, per-iteration enforcement waits the owner's call.
- Stall terminal word: one named `error_code` carrying the ladder's counters (mini-swe-agent shape) replaces the
  std lane's throw out of `toolDispatch`. Ruled; funded by the wedge.
  **12-09 premise read — the ruling waits honestly, and the row now says what it waits on.** Since
  10-25 (`06c44108`) the std lane catches the stall throw in the dispatch closure and turns it into
  terminal wording: the wire receives a finished turn, and no anonymous throw exists to replace. The
  ruled shape rides a hard stop that would trade the finished turn for an error, and no wedge spin has
  been measured since the wording landed (the 68/86-refusal counts predate the ladder; 12-08's
  synthetic repros escaped inside budget). The trigger is a measured non-compliant-model spin:
  terminal wording on the wire, model calls the same tool again, turns trade refusals against
  generation passes until `finish=length`.
- mlx-swift-lm bump: cadence is the ship round's own (owner full charge 12-20; the 12-09 "hand on the
  owner's push window" premise is retired — pushes are routine now, the bump rides the round that proves it).
- **`dd9d655bc` is CI-blocked, pin retreated to `191bdfa76` (12-20)** (upstream/, CI). CI's three macOS-26
  legs crash the region-isolation checker at `ChatSession.swift:1483:20` (`Task`-capture-list pattern,
  upstream's own 11-02 line — present under the old pin too; the trigger is the 12-18 window's context
  changes #801/#928/#856 to the same file, or runner-compiler drift). **Verdict 12-20: the retreat's
  CI run went green on the same runner-day ⇒ window-shaped trigger, toolchain drift excluded** —
  the old line is fine alone, only with the window's context does that runner's checker choke.
  First paid at the v0.1.20 tag leg (number consumed, ship.sh rule; v0.1.21 shipped green 12-20).
  Closing conditions: a shape workaround from mlx-swift-lm (the downstream report is drafted with the
  runner/job evidence `gh run view 50587293661 --log-failed`; duplicate check done — apple/swift has
  7+ open reports of this checker family, e.g. #88569, and mlx-swift-lm has none — filing needs the
  owner's token, this host's PAT is write-blocked off-own-repo) or a newer upstream revision that
  dodges the checker; the 25-commit window (#923 counting, #801 cache moves, #928 checkpoints, #856
  pipeline parallelism) waits blocked meanwhile. **12-20 later same day:** the report is finished at
  `docs/agent/region-checker-upstream-report.md` (dupe re-check: mlx-swift-lm issues still 0); filing is
  the owner's paste — the host PAT is write-blocked off-own-repo. **12-21 measured on PR #2, no
  escape at 26.6:** runs 50643312424 (`3e0795833`, ChatSession byte-identical to `dd9d655bc`) and
  50646351789 (`4ad907635` = 12-20 15:26 origin/main, #951/#643's five further same-file edits) both
  fail the same checker ×9 on the `macos-26` legs; the `xcode-27`-label leg compiles the whole window
  and ran 3939/3939 green at `4ad907635` (its one red was this repo's license-manifest bump duty,
  fixed in-PR). The runner's `xcode-27` label is GA (actions/runner-images#15397) — the waiting
  options are upstream shape or our build legs, not an image update. **Resolved 12-21 (landed
  12-31, CHANGELOG): the five build/release legs moved to the GA `xcode-27` label**
  (actions/runner-images#15397; matches the daily host and upstream's self-hosted 27.2 — their green
  never tested 26.x), five-leg CI green at `4ad907635` (run 50661048181, moved seats executed), pin
  advanced — the Qwen4 window carries #870 onward. **Owner directive 12-20: Qwen3.8-Flash-Next and
  Qwen4-35B-A3B, supported well — landed pieces:** qwen4 admitted to `pureMTPDrafterSelection`,
  registry self-discovery replaces the deprecated registrations, quick-load card for
  `mlx-community/Qwen4-35B-A3B-oQ4e-mtp` (Flash-Next deliberately not a newcomer card: its
  `Jundot/…-oQ4h-ngram-mtp` quant is 178 GB measured; loads by id, runs on this host daily).
  **Owed for this directive (whose call: mine, next round):** eval-board task-success rows per model
  (`scripts/eval/run.sh`), MTP tok/s comparison (config-arm route per memory), one GUI AX walkthrough
  of the new card. **Done 12-21, RAM coexistence:** with oMLX resident at 90.7 GB RSS (`omlx-server`,
  `lsof`/`ps` on host PID) and `vm.swapusage` at 3072 MB total, this tree's release `serve` booted on
  port 60999 and answered `coexist-ok` — `MemoryTracker` read the real ceiling (`budget: 70.4GB`,
  `HardwareRouter pressure callback wired`), no jetsam, no stall. The measured number is 90.7 GB, not
  the ~84 GB this row carried. Upstream issue stays
  a community good (owner's paste), no longer our critical path. Related standing row: local `make test-ci` SIGSEGV on this host — the CI compiler
  surface has no local equivalent, which is exactly what this row just paid in a version number.
- Local `make test-ci` xctest SIGSEGV (this host only): bundle dies loading `EngineImpl`/`CoreAIPipelinedEngine` metadata (nil completion); old-pin control crashes identically → not a tree regression. Instrument: `make test-ci`; authority: CI legs green at 042ac348, bump re-verifies there post-push. Whose call: environment repair (owner's machine), no code fix owed yet.
- **Client-abandon does not cancel the turn (Engine/, Handlers/)** — closed 12-14; full record in
  `docs/agent/closed-items-log.md`. The fix is `DisconnectCancellation` (the token is born at
  `OCoreAIContext.init`, the one seam that sees the channel; `ChannelEvent.inputClosed` is the
  timely signal on Hummingbird's half-closure channels, `closeFuture` covers full closes), and
  probe 31 is its live gate — first fully green run in history (both faces stop ~1.6 s after the
  abandonment; the red sample convicted the closeFuture-only first cut on the non-stream face).
  The 12-13 board skip (`copy-with-suffix` at 180 s) was a harness-timeout artifact riding this
  defect; a board re-run is the wedge's to schedule, not owed here.
- Mid-turn steer default flip: rides the first paired board verdict on the current baseline; bypass lanes keep rollback.
- Thinking uncounted on the tools lane: accept the disclosure; no local count-only processor (fork cost, no consumer).
- Rewind reserve: keep the default (measured flat); re-open only with a memory-pressure consumer.
- `max_kv_size` × compression trade: disclose in the "Max KV" hint copy (both locales); `.allowPartial` semantics stay.
- Reasoning-lane pooling: keep the honest `not_observed`; pooling surgery is priced only if users feel the cold prefill.
- Probe tiers: the scripted lane keeps its CI seats; no nightly — no Metal runner exists for the checkpoint tiers.
- Chain ceiling (capacity gate, disclosure verdict, short-corpus arm): all three ride the board; the board is
  parked until the wedge restarts it.
- Gate layer / tag: the tag moved (v0.1.16 → v0.1.19); cadence lives, row closed.
- Release credential split: ruled yes — build under no secrets, publish from a `release` environment over
  artifacts (opencode shape); it lands before scaled distribution.
- A caller `stop` starving a constrained turn: refuse at `ConstrainedDecodingStrategy.createSession` naming both
  exits — silent truncated JSON violates invariant 2; refuse-by-name is the house shape.
- Notarisation + first run: ruled yes to both — notarise the next release, and move the default first-run
  checkpoint toward the eval baseline so the 794 s cold stop is not the first screen.
  **12-09 artifact read — the checkpoint half is on main only; no stranger has ever installed it.** The
  move landed `d7b14d97` (12-05); `git merge-base --is-ancestor d7b14d97 v0.1.19` says no, and the DMG a
  stranger installs today (the README's `curl | sh`, run verbatim into a scratch prefix this session,
  rc=0) ships `gemma-4-e2b-it-4bit` as `defaultEntry` — 3.3 GB on disk, the 794 s first screen. The
  instrument is one line (`git show <latest tag>:Sources/.../ConfigStruct.swift | grep modelId`); a
  ruled fix a stranger cannot install is not shipped. The tag half waits on the owner's publish
  authorisation (the v0.1.19 round records it as an authorised lane).
  **12-21 measured — the shipped half moved.** `git show v0.1.21:Sources/ocoreai/Config/ConfigStruct.swift`
  reads `modelId: "LiquidAI/LFM3-1.7B-MLX-4bit"` in `defaultEntry`; the DMG a stranger installs at the
  newest tag now leads with the eval baseline, and v0.1.21 shipped green 12-20. The 12-15 limits below
  stand untouched.
  **12-15 adds two reach limits the "move the default" ruling silently assumed.** (1) It is a default,
  not a migration: `ModelConfigEntry.init(from:)` decodes `modelId` as required whenever the key is
  present, so any install with a written `~/.ocoreai/config.yaml` keeps its chosen arm forever —
  this host's own file reads `modelId: mlx-community/gemma-4-e2b-it-4bit` while main's `defaultEntry`
  is the eval baseline. Making that number move for existing installs is a product call about
  overwriting a choice the user made, not an engine gap. (2) The installed-vs-released instrument has
  a vacuous arm: `scripts/version.sh` prints the newest tag, so a local build of a tree 142 commits
  past `v0.1.19` stamps `0.1.19`, and both `e2e-gui-app.sh`'s version-parity leg and
  `verify-installed-release.sh`'s "installed version == tag" check then pass for bytes no release
  carries. Neither compares content; the honest reading of that PASS is "the stamp was current".
- Load waiter: `Retry-After` on the loading 503, and a pool-owned load task so the prewarm row gets its Stop. Ruled yes.
- Compat faces injecting our workspace context: **ruled pure** — the engine faces serve only what the caller
  sends; our context reaches a turn only by explicit opt-in (the shape already in flight). The field agrees and
  the harm was measured (probe 64).
- MTP drafter-mixing witness + MTP decomposition: both wait on one weights fetch (`Qwen3.8-27B-MTP-4bit`),
  which rides the first-run checkpoint act. No decision pending.
  **12-09 artifact read supporting the fetch's shape**: a standalone `*-MTP` repo is a
  drafter-only artifact — the on-disk `Qwen3.6-35B-A3B-MTP-4bit` safetensors index is 46 tensors
  (`fc`/`norm`/`pre_fc_norm_*` + one `layers.*` stack, zero embed/lm_head/target layers) and
  upstream registers its type only as a standalone drafter (`Qwen35MTP.swift:421
  "qwen3_5_mtp": .standalone`), so `MTPDrafterModelFactory` can load exactly this shape while a
  target load must never. Requested as a chat target it now answers 400 `model_unsupported` and
  the `/v1/models` row flips `unsupported` (probe 66; CHANGELOG 12-09) — the fetch waits on the
  checkpoint act, not on any engine gap.
  **12-09 code read, lane dormant here** (0 of 2 090 `Qwen3.6-35B-A3B-4bit` weights are `mtp.*`; the
  fetch above is what wakes it): a terminal stall breaks the loop after pairing the tool message and
  yields `.done` with the pre-stall text — the model never reads the terminal wording, so an
  answer-less stall turn can ship empty or stale content as a finished turn. When the drafter weights
  land, that break owes either the std lane's answer pass or a named terminal.
- Inherited context-window clamp: no memory-based policy number; explicit cap + honest 400 + watermark stay.
- Keyword-guard config seat: unfunded until a consumer; the default stays off.
- MCP child confinement: ruled yes — platform sandbox at `MCPBridge.connectEndpoint`, throwing and naming the way
  out when no profile builds (TensorFold shape); it lands with the wedge, which is when strangers register servers.
- Wire camera/mic/screen: ruled yes to all three small closes — per-request loopback discrimination on the
  capture face, the user's off-toggle gating the wire path with a named refusal, `Cache-Control: no-store` on
  frames (Rapid-MLX shape).
- The two large tooling READMEs: length is ruled the deliberate cost of the declared single home; no cut, closed.
- qwen4/Flash-Next and the prose-suspension repair: unchanged (11-26 and 11-17 rulings stand); the repair queue
  no longer takes rounds — prose is repaired when a wedge round touches it.
- CJK comment convergence: the count (`grep -rnP '^\s*//.*[\x{4e00}-\x{9fff}]' Sources --include='*.swift'
  | wc -l`, 1 150 at 12-03) stays as the datum; the one-file-per-round conversion is **cut** — it spent rounds on
  polish no outside reader prices (§ Adoption freeze). English wins as a habit of new code, and a comment a wedge
  round already rewrites lands in English as a side effect; nothing is translated on its own account.

- **The GUI's turn boundaries began unconfirmed downloads — a P12 escape on the first-screen bypass path**
  (UI/, Models/). Found and landed 12-11, the site read through to the object: the first screen's `.needsModel`
  step offers two acts — `confirmDownload()` (P12's confirmed act: tracked progress + Stop via `ModelManager`)
  and "Choose another model" (`bypass()`). Bypass routes to the normal UI, where the chat picker is empty on a
  clean machine (`refreshLocalModels` = loaded ∪ disk-ready), the send path falls back to
  `config.defaultModelId` (`ChatView.sendVoiceMessage`), and `ensureModelLoaded` then begins the hub download
  **inside the chat's own task** (the inline `loadModel` the 12-09 wire re-measure named: "a multi-minute fetch
  … answers the TRIGGERING caller with a hang"). A multi-gigabyte transfer ran behind the chat spinner — no
  confirmation, no progress on the chat surface, no Stop that reads as a download: the "silent gigabyte … in a
  disguise" P12 forbids, reopened through the very button that declined it. **Landed 12-11 — the gate sits at
  all four GUI turn boundaries**: send (before the composer is touched, so the typed text survives the refusal),
  retry, and resend-from-message / commit-edit (before their truncations, so a refused turn drops nothing).
  `ChatState.refuseTurnIfModelNotDownloaded` refuses a model that is neither resident nor on disk
  (`ModelManager.isReadyWithoutDownload` — the picker's own list, prefix-stripped; an absent engine falls
  through to the turn's own honest engine error, the world `ChatStateSendPathTests` test 1 pins). The refusal's
  face is the confirmation: the banner names the model (byte-exact in both tables) and its Download act runs
  `ModelManager.load` — the same tracked-load seam the first-run flow uses, so progress + Stop + Range-resume
  stay on the Models page, one home. The wire/ACP faces keep serving explicit naming (the caller's request is
  the confirmation there; the pool-owned-load-task ruling bounds the wire's answer separately). Gates:
  `ChatModelDownloadGateTests` 8/8 — the pure canonical-membership fact, the engine-absent fall-through, the
  byte-exact banner per table, the composition, three boundary arms (refusal state + intact transcript / open
  editor), and a wiring scan counting the gate at all four boundaries (the send site is the one boundary no
  window-free test can drive). Red sample measured: the resend gate and the send-site call removed → 3 named
  reds (the boundary arm, scan view=0, scan vm=3), restored → green; the 192 adjacent tests / 39 suites green
  (locale-table completeness and the no-off-table-GUI-copy arm included). **Residual closed same day (12-11)**:
  the `recommendedModels` curation gap — LFM3-1.7B, the default the first-run names (`d7b14d97`), now leads the
  quick-load list (hub `.modelScope`, verified Code 200 at the 12-05 move) and `quickModelLFM3` is delivered in
  both tables. The anti-drift gate is `LocaleResolutionTests.firstRunDefaultIsQuickLoadable`, keyed on
  `ModelConfigEntry.defaultEntry.modelId` itself, so a future default move reddens it until the list follows;
  red-sampled by drifting the default out — only that gate reddens, because the count/description arms stay
  green on a stale list, which is exactly the class they miss. The refusal's Download button never depended on
  it (it downloads the named model); this was a Models-page curation gap, not a dead end.
- **The GUI's model list offers non-chat artifacts as chat models, and its chat path lacks the embedder gate
  all four wire faces have** (UI/, Engine/). Read 12-11 auditing the configured-vs-offered seam.
  `ModelStore.discoverReady` admits any directory with a non-zero `.safetensors` (`isReadyModelDir` /
  `hasValidSafetensors`) with no model_type check, so a cached **MTP drafter**
  (`mlx-community/Qwen3.6-35B-A3B-MTP-4bit`, `model_type: qwen3_5_mtp`, verified present) and an
  **embedder** (`mlx-community/LFM2.5-Embedding-350M-4bit`, in `EmbeddingService.embedderModelIds`) both flow
  `discoverReady → mergeLocalModels → localModels` into the chat picker / Models page as plainly selectable
  models. The wire faces refuse both at chat time — `EmbeddingService.generationRefusal` in ChatHandler /
  CompletionsHandler / ResponsesHandler / AnthropicMessagesHandler, and `permanentModelTypeRefusal` → 400
  `model_unsupported` for the drafter — but the GUI chat path (`DirectInferenceClient` → `ChatViewModel.chat`
  → `EnginePool.acquire`) has **zero** `generationRefusal` references, so an embedder selected in the GUI
  reaches the non-generating container the 10-06 live observation hung on (90 s no-return). Likelihood is low
  and that is why this is registered, not fixed: reaching it takes downloading a non-chat model (neither is
  recommended or default, so a stranger never has it cached) and then selecting it for chat. The fix has two
  rungs and a design choice between them: gate the GUI chat path (reuse `embedderModelIds`, but normalize
  first — `discoverReady` ids carry `mscope:`/`hf:` prefixes while `embedderModelIds` holds bare ids, so a raw
  `contains` would not fire) with GUI-appropriate copy, or keep non-chat models out of the chat picker (the
  Models page may still list them as artifacts). Drafters additionally need model_type knowledge the GUI does
  not have today. `ReadyModel` already reads config.json (`contextLength` / `hasVisionProcessor`), so a
  capability read is within the existing pattern.
  **12-14 landed — the embedder half closed at both rungs; the drafter half stays
  registered.** One fact home: `ModelManager.isEmbedderModel` (the wire's
  `embedderModelIds`, normalized by `ModelStore.normalizeModelId` — the prefix
  caveat red-sampled this round). Picker rung: `modelIdStrings` →
  `chatSelectableIds` keeps artifacts off the chat picker (the Models page reads
  `localModels` and keeps the full inventory); the picker's default selection is
  its first row, so the unfiltered list could select an artifact by default. Turn rung:
  `refuseTurnIfModelIsEmbedder` runs BEFORE the download gate at all four turn
  boundaries — the backstop for the routes the picker does not cover (the
  default-model fallback, a rerun, a stale selection), and the honest face for a
  model that is also absent. Gate: `ChatEmbedderGateTests` 9 arms, red-sampled
  ×3 (boundary call removed → scan + behavioral arm; normalization dropped →
  prefixed-id arms; picker delegation reverted → delegation scan). The drafter
  half: the GUI's load path already answers a drafter with
  `AppError.modelUnsupported` via `EnginePool.permanentModelTypeRefusal` (code
  read 12-14, not a live measurement) — honest but slow (the load attempt
  first); a pre-check would owe the model_type read `ReadyModel` does not carry.
  The picker still offers it; registered, not fixed.
  **12-15 — the drafter half closed at the picker rung, and with it the 12-14 "likelihood is low"
  premise.** Measured on the shipped bundle in this host's accessibility tree: the menu's second
  row read `mlx-community/Qwen3.6-35B-A3B-MTP-4bit` verbatim, and `/v1/models` listed that arm
  beside the chat arms as `state:"ready"` — so `scripts/e2e-gui-app.sh`'s own `data[0]` pick landed
  on it and reddened a healthy artifact. The read `ReadyModel` did not carry now exists:
  `ModelStore.drafterOnlyModelTypes` + `ModelStore.modelType(weightsDir:)`, classified at the one
  `add` site of `discoverReady`, carried by `ReadyModel.isDrafterOnly` → `ModelID` →
  `chatSelectableIds`. Deliberate scope: only the *offer* is cut. The turn boundary still refuses
  embedders alone, so a checkpoint this name table misjudges answers with the engine's own 400
  `model_unsupported` instead of a refusal this tree invented, and `/v1/models` keeps the 12-09
  rule (only an observed refusal may say `unsupported` — `EnginePool.unsupportedLoads`).
  **12-20 — the wire rung closed: `/v1/models` now says `capabilities:["drafter"]` on such a
  row.** The 12-15 measurement was about this face too (`data[0]` picks by clients on the wire),
  and the picker rung only fixed the GUI's own list. One fact, the same home
  (`ModelStore.isDrafterOnlyArtifact` at the row's `weightsDir`), published on the axis the
  embedder tag already opened, so a standard client skips the row without learning a
  `model_type` table. The 12-09 rule stands — `state` semantics untouched (only an observed
  refusal says `unsupported`); the disclosure rides a second axis. A plain checkpoint carries
  no `capabilities` key (absent = chat), pinned as an exact-value arm alongside. Gate
  `ModelsWireArtifactDisclosureTests`: in-process route over fake artifacts on a leased
  `OCOREAI_MODELS_DIR` root, red-sampled (route tag removed → the one named arm), and it
  convicted a latent race on first joint run — `ModelsWireShapeTests`' embed-fold arm evaluated
  the disk-reading `EmbeddingService.canonicalContextLength` (via `readyWeightsDir`, process-
  global root) twice and flipped to `nil == 128000` under a concurrent lease; the arm now uses
  a sentinel window (its subject is the fold decision), keeping the file's disk-free claim.
  Unchanged remainder, same kind: an artifact class neither the id table nor the type table knows
  still reaches the picker, pays one load attempt, and is then refused honestly.

- **The crash handler's signal path is not async-signal-safe — it can deadlock on exactly the crashes it exists for** (Security/). Convicted 12-04 by the full-repo review, site read at the object: the POSIX signal handler in `GlobalCrashHandler.swift` calls `writeCrash`, which builds Foundation strings, formats a date, walks `Thread.callStackSymbols` and writes a file atomically — none async-signal-safe. A SIGSEGV/SIGBUS landing inside malloc makes the handler allocate on the held lock: the process hangs, no crash log, no OS report, `abort()` never reached; and a SIGSEGV runs `writeCrash` twice (handler → `abort()` → the SIGABRT handler). The file's own comment claims "Thread-safe on macOS", conflating thread safety with signal safety. Registered at all three entries (GUI `Application.swift`, headless `HeadlessServer.swift`, ACP `ACPAgent.swift`). The corpus ships the counter-shape: Rapid-MLX's pure-C async-signal-safe handler (`apple-product-practice.md` practice 5). **Owner call, two options**: (a) minimal signal-safe handler — pre-opened fd + `write(2)` of a static string, zero allocation; (b) drop the POSIX signal handlers, keep `NSUncaughtExceptionHandler` (normal context) and let OS crash reports be the diagnosis. Either way the comment's claim goes. P7's "crash-handler reality check" row is this seat's delta home.
**Resolved 12-06 — option (b), landed**: the POSIX signal handler is removed (the deadlock class is gone), `NSUncaughtExceptionHandler` stays (normal context — Foundation safe there), and signal crashes are the OS's to report (richer: backtrace + registers + binary images in DiagnosticReports). macOS now matches the iOS path, which never installed signal handlers — alignment to a proven shape, not a new design. Nothing in the tree read the custom signal log and no gate pinned the handler, so the removal is lossless; the header's "thread-safe" claim is replaced with the why-there-is-none rationale. Gate `GlobalCrashHandlerTests` (red-sampled: re-adding a `signal(` install reddens it) pins both halves — no `signal(`/`sigaction(` in code, and `NSSetUncaughtExceptionHandler` still present. Full verdict in `closed-items-log.md`.
- **probe 27 (edited-history honesty) is 14 passed / 6 failed on the pinned LFM3 checkpoint; the red predates 12-09 and is the checkpoint's, not the engine's** (Engine/, scripts/probes/). Measured 12-09 in the same session that landed the tool-loop pooling fix: the fixed binary and a same-host worktree build of HEAD (pre-fix engine) produce **identical failure lists** (`rc=1`, arms: appended turn answers empty instead of MARLIN → the premise red; the SALMON rewrite cascade; `cached_tokens=905 > 821` — the probe's static premise "the edited resend never reuses more than the appended turn" broken by the token-level fork boundary over a degenerate empty answer; `prefixReuse.lastCached`/`historyDiverged` absent for the bypass section). What the run also proved green on the same pin: text-turn prefix reuse itself (767/821 cached on the premise turns) and probe 01 29/0/12. The red meets the probe's own purpose (a premise that does not hold must stop the edit test from certifying anything), so it is registered, not silenced; the fork is deciding which arms are checkpoint-shaped (report tier) and which name a real surface gap (the absent `lastCached`/`historyDiverged` reads in §5 deserve their own site read before that label moves). Owner call: none for the model-shaped arms; §5's absent-field read is engine work the wedge queue can take with probe 27 as its instrument.
  **12-09 evening site-read verdict — the fork is decided: one absence was a real gap and is
  fixed, the other is the empty ledger and is registered below, and the remaining reds stand as
  the checkpoint's fact.** The re-run (release binary, LFM3 pinned, server log kept) reproduced
  14/6 verbatim, and the log named the mechanism at the object. Shared root of the LFM3 shape:
  every turn answers with EMPTY content — 16 tokens generated, `finish=length`, nothing on the
  content channel (the checkpoint's template renders a thinking channel — the only one that
  spends tokens without emitting content) — so `StandardReasoningResult.accumulatedText`
  nullifies the empty accumulator, `stdAccumulated` stays nil, and every release lands through
  `releasePoolSlot` without an assistant key. The pool ledger stays empty; an empty ledger makes
  every later turn a divergence=0 HIT (`fed=N of N` in the StdTurn lines, session reused —
  `upstreamCached` 767/821/905 proves it), and the session's own token-level cache carries the
  reuse while the usage field reports it. **§4's absent `prefixReuse.lastCached` was a real
  surface gap, fixed this round**: `accountPrefixReuse` gated both the ledger record and the
  per-turn statement on `withheld > 0`, so reuse from any other route stayed silent — invariant
  2 running the wrong way (the endpoint said `not_observed` about a model that measurably
  reused). The predicate is now `PrefixReuseLedger.isWarm(withheld:cached:)` — withheld OR
  upstream-reported cached — the one home the record and `PrefixReuseStatement.decide` both
  consult. Re-run reads: §4 green (`cached=905, prefilled=86` — wire and usage agree digit for
  digit), three honest `withheld 0 message(s)` reuse lines in the log (totals 822/906/991 = the
  wire's own `prompt_tokens`), 15 passed / 5 failed. The test arm that pinned silence for
  `(withheld: 0, cached: 400)` is convicted by this measurement — its "cache restored from
  disk" example is not a producer of that pair (a restored pooled turn feeds the suffix and
  withholds) — flipped with the reason at the arm. Red sample: both halves reverted → 4 arms
  red, each naming its half (predicate body, speaks table, wiring scan ×2); restored → 14/14.
  Gates: `PrefixReuseLedgerTests` (isWarm table, the measured-shape record arm, the wiring
  scan) + probe 27 §4 live + probe 01 re-run **29/0/11 green** — its counting comment's "the
  divergence=0 HIT form … owes no line" premise is corrected the same turn (the shape cannot
  occur in probe 01's sessions: its turns answer with content, so the ledger describes the
  session; the `warmTurns stayed at 5` arm held through the fix). **§5's two absences are the
  empty ledger, not the refusal ledger**: with nothing booked the pool has no transcript to
  diverge from, so the guided turn HITs (the knob-override line in the log) instead of being
  refused — no refusal to record, no "building a clean session" line to write; the row below
  registers that question with the two facts its fix owes. **§1/§2/§3 stand as measured
  facts**: a 16-token budget cannot reach content on this checkpoint, and §3's message-level
  premise ("never reuses more than the appended turn") is not what a token-level cache promises
  — on a healthy ledger the fork boundary keeps it (718 ≤ 734, measured 10-21); the report-tier
  label is named here and no arm moves this round.
- **The pool ledger stays empty after a turn whose answer text is empty, so every later turn of
  that conversation is a divergence=0 HIT — withholding and refusal accounting run on a ledger
  that under-describes the session's own cache** (Engine/). Measured 12-09 evening (probe 27
  re-run, LFM3, server log kept): the empty-content turn's release carries no assistant key
  (`releasePoolSlot`, because `stdAccumulated` is nil from the nullified empty accumulator), the
  session's KV still holds the turn's rows (KV residency priced 784 tokens at that release), and
  the next turn acquires the empty ledger as reusable-against-anything — the `staleSamplingFields`
  comment names the shape ("an empty transcript reuses against anything"). What it costs,
  measured on that run: the pool withholds nothing (upstream's token cache compensates — the
  reuse lands and the turns stay fast), the refusal ledger records nothing (probe 27 §5's
  `historyDiverged` absence and the missing refusal line), and the opportunity count undercounts.
  What it is NOT: a correctness defect today — the full re-feed answers correctly, which is why
  this waited. The fix is not taken blind: booking an assistant key for an empty answer owes two
  facts this tree has no seam for — (1) whether upstream's `ChatSession` transcript retains the
  assistant message for a thinking-only turn (if it does not, a booked key is a false ledger and
  withholding on it skips text the cache does not hold: the 11-01 defect class, measured — a warm
  turn answering a fact its cache never held), and (2) what the wire carries for an empty answer
  (`""` vs null) and what an echoing caller sends back — the booked key must match the echo or
  the divergence moves. Mode: a reasoning-capable checkpoint at a budget boundary (thinking
  spends the budget, content stays empty) — the wedge's own LFM3 shape; likelihood: deterministic
  once a pooled-lane turn answers empty; cost: one release-site decision plus the two facts, then
  the ledger, refusal and snapshot halves move together. Registered, not fixed: probe 27 §5's two
  arms stay red until it lands, honestly.
  **12-10 landed — the booking decision is one pure home, and both owed facts read at the object.**
  `MLXSessionPool.ledgerAssistantKey(answeredText:runsOnPooledSession:recordedByUpstream:)`
  (SessionPool.swift) is the release site's only assistant-key origin: a turn that ran off the
  pooled session books nothing (`runsOnPooledSession: false → nil`, pinned by value), and a turn
  upstream rolled back books nothing — consumer-cancel, stop-sequence break, rejected tool call,
  raw `.cancelled` are upstream `shouldRecord`'s negative terms (ChatSession.swift at pin
  d8d2de27f), mirrored per-attempt at the release. Fact (1) read at the object: upstream DOES
  retain the thinking-only turn — `producedReasoning` is a positive `shouldRecord` term and
  `record()` appends it verbatim ("A turn that produced only reasoning appends an empty assistant
  message. That is deliberate", ChatSession.swift:313-315 at pin), so the booked empty-content
  key matches the transcript. Fact (2)'s tree-side half is pinned: `emptyAssistantKeyMatchesEcho`
  holds `MessageHistoryKey.from(assistant(""))` byte-identical to the booked key; the wire-shape
  half (`""` vs null) stays the caller's, decoded through the boundary that owns it. The positive
  reasoning term is the `.reasoning` event, not the processor's count: the count is the iterator's
  and nil when the processor does not track reasoning (upstream `SynchronousGenerationLoopResult`;
  the tools-lane miss is measured above, "Thinking is uncounted"). **LIVE probe 27 (LFM3 pinned,
  release binary): 18 passed / 2 failed / 6 measured** (was 15/5) — the three flipped arms are
  this fix's surface: the ledger describes the session, so the §3 accounting premise holds again
  on a healthy ledger (750 ≤ 797, the fork boundary's 10-21 behavior, no longer broken over a
  degenerate empty answer), and §5's two arms flip — `building a clean session` in the log
  (`cached history 4 exceeds common prefix 2`) and `historyDiverged=1` on the wire. The server
  log names the mechanism at the object: the pooled edit diverges at message 1/2 (the caller's
  echo of the codeword vs the booked empty key — probe-shaped; a real caller echoes `""` and
  continues direct), the pool offers the REWIND instead of the old empty-ledger HIT-against-
  anything. The two reds stand verbatim as the checkpoint's fact, registered above: LFM3 answers
  empty inside the probe's budget (§1 MARLIN premise, §2 SALMON cascade — both "the answer was: "
  empty). Gates: `ledgerAssistantBookingDecision` (six turn shapes, exact values) +
  `emptyAssistantKeyMatchesEcho` + the two re-anchored structural scans (`VideoDeliveryPathTests`
  release anchor now `await`-based — the old variable-name coupling reddened on this change's
  assistantKey→ledgerKey rename; `SessionRewindOnDivergenceTests` ledgerGated follows the key's
  origin), red-sampled synthetically (call removed→0, doubled→2, hand-built key reverted→0).

- **The worktree git call waits without a deadline** (SQLite/). `SessionWorkspace`'s private `git` helper ends in `proc.waitUntilExit()` — the last unbounded process wait outside the CLI design path (12-04 sweep: `ExecTools` deadline-kills before waiting, `ExecSessions` documents the avoidance, `HarnessConnect`'s wait IS the product). Mode: a hung `git worktree` operation parks the worktree-session task forever. Likelihood: low — local operations with `standardInput = nullDevice`. Cost of the fix: trivial (the `PostWriteSyntax`-shaped bounded poll + terminate). Speculative per § Working here: named here for the owner's buy-in, not fixed unasked.
  **Landed 12-24 — the owner's directive ("Bug fixes and reliability improvements") is the buy-in
  this row asked for.** `SessionWorkspace.waitBounded` polls to `gitTimeoutSeconds` (30 s; measured
  anchor: `git worktree add` on this repo is 0.16 s, so the bound separates a hang from a legitimate
  checkout on any larger session repo), then escalates through `ExecTools.terminateProc` (SIGTERM →
  2 s grace → SIGKILL — the ladder made internal rather than copied); the timeout throws `gitFailed`
  naming the step, and a failed read falls to the next rung through `gitOut`'s `try?` exactly as any
  other does. The helper's own doc already claimed the `ExecTools.runSync` pattern; it carried only
  the temp-file half — the deadline half now matches the claim. Gate:
  `SessionWorkspaceBoundedWaitTests` (fast child exits with status intact; hung `/bin/sleep 300` is
  terminated at a 0.3 s deadline — red-sampled: removing the `terminateProc` line reddens the hung
  arm at 0.328 s on `!proc.isRunning` with the fast arm green; restored → 2/2). CHANGELOG 12-24
  carries the round.

- **The outside-witness test ran for the first time, and it is RED** — closed; full record in `closed-items-log.md` (12-11 slimming).
- **not readable from the wire** — closed; full record in `closed-items-log.md` (12-11 slimming).
- **completion_tokens under-reported multi-step tool-loop turns — convicted and fixed 12-08** (Engine/, Models/). 12-04 consumer session, wire non-stream, default checkpoint: turn 1 reported `completion_tokens=39` against ~70+ visible tokens of assistant text (454 chars including the server's audit trailer); turn 2 reported 25 against ~40. Same family as the thinking-uncounted row, but about ordinary text; the count's source (engine generation count vs response serialization) needs an engine-side read before this becomes a claim. The numbers sit here so the next reader re-derives instead of re-estimates.
  **Convicted and fixed 12-08 — the count's source, exactly as the row suspected.** A two-step `curr_time` loop (registered tool, local dispatch) measured `completion_tokens: 53` against 77 tokens of delivered visible text (the server's own tokenizer, empty-baseline-corrected delta: 57 reasoning + 20 content; the generated call JSON is generated but never delivered text). Mechanism read at the site: one `.info` event fires per `generate()` call (upstream builds one `GenerateCompletionInfo` per call, `generationTokenCount = generatedTokenIds.count`), and the tool loop runs one call per step — the std lane took the FIRST count (`if actualTokenCount == nil`) and the MTP lane the LAST (unconditional overwrite), so every step after the first vanished from the wire number. Single-step turns were exact (a tools-less turn measured 83 = 76 reasoning + 7 answer; the tools-lane single step 59 ≈ its 55 delivered), which is why the consumer's tool loops read low while other lanes read right. The consumer's "ordinary text" instinct was correct: the missing tokens are step 2's ANSWER, not only its thinking — the thinking half stays the ruled thinking-uncounted row (`details` absent on the tools lane, disclosure accepted 12-03). Fix: both lanes SUM the per-step counts. Gates: `CompletionTokenSumWiringTests` (whitespace-normalized scans: both sums exactly once, both retired shapes zero; red-sampled — reverting the std line reddens both arms); live: post-fix two-step runs report 84 ≥ 72 and 79 ≥ 67 delivered (the margin is the undelivered call JSON), single-step unchanged (59 ≈ its delivered); the pre-fix 53 < 77 is the red. The MTP lane's live leg stays the escalation tier (drafter weights unfetched) — same mechanism, same one-line sum, scan-gated. Side observation, not convicted: `/v1/messages/count_tokens` measured "What is 2+2?" at 66 tokens while the same endpoint measures plain prose at 4-5 chars/token — a symbol-heavy string miscount on the budgeting surface deserves its own read before a harness trusts it on math text. **Read 12-08 — not a miscount; the read convicted the classifier underneath and that fix landed.** The pre-flight is exact: 731 counted == 731 `usage.input_tokens` charged by the real `/v1/messages` turn of the same body (a catalog-bearing server; the 66 is the same number without the 655-token agent-context block — 7 content + 59 scaffold). The "symbol-heavy" framing is disproved: "2+2" alone counts correctly and "What is two plus two?" gets no scaffold — the trigger was the `"what is 2"` keyword → `.math` → medium band → the 59-token Calculation Protocol, which is real prompt content the engine charges for. What the read did find: all seven keyword groups matched with bare `lower.contains`, so ordinary English words carried domain signals — "api" ⊂ capital/rapid bought the +82 code protocol for a geography question (measured 754 against a 672 clean baseline), "what is 2" ⊂ 2FA/2025 the +59 math protocol for a definition (730), "object" ⊂ prose the +42 json protocol (713), "how" ⊂ show reclassified "show me the list" as .analysis. Fixed at the one site (`ComplexityAnalyzer.classifyTaskType`): ASCII signals must start at a word boundary (CJK characters boundary on their own — "这个api怎么用" still fires .code; CJK signals stay substrings), "what is 2" became an arithmetic-expression pattern (digit-operator-digit, operators `+*×÷`; "/" deliberately out — slash-dates are not arithmetic and the two error directions are not symmetric), "object" left jsonSignals, "debug" joined codeSignals to keep the path the "bug" substring used to carry. Gate: `ComplexityAnalyzerWordBoundaryTests` — 6 hazard arms red-sampled against the unfixed code, 3 retention arms green through it; live re-measure and probe 02 (18/0/6, pre-flight 778 == wire 778) in CHANGELOG 12-08.
- **Landed 12-06 with the gate and red sample** — closed; full record in `closed-items-log.md` (12-11 slimming).
- **The ACP face ships what it proves; the model picker landed 11-26, two debts and one witness remain**
  (ACP/, long-horizon-goal rung 7). Shipped 11-24 (`65d8285e`), made v1-conformant 11-25 (request-shaped
  permission, negotiated `initialize`, no un-advertised notices), made durable the same day, against the
  open row's own convicted premise ("load/resume/list is mechanical against `SessionManager`" — the direct
  lane persisted nothing, so there was nothing to load): an answered turn lands in `SessionCompressor`
  before the response goes out, and `session/list` + `session/load` reopen a conversation the editor lost
  (`85f8952c`..`7f0a1893`, plus `2d0c5375`: `bindWorkspace` stamped nanoseconds into a microsecond
  `updated_at`, and rows so stamped pinned every `ORDER BY updated_at DESC`). `loadSession:true` and
  `sessionCapabilities.list` are promises kept, each gate red-sampled against the pre-fix shape; a refused
  or unknown `session/load` no longer moves the process-wide workspace anchor (`1f201c0c`, self-convicted
  from full-suite reds). 11-26 closed the model-choice debt: `session/new` and `session/load` publish one
  v1 `select` option (category `model`) whose list is the union `GET /v1/models` publishes — disk-ready ∪
  resident ∪ configured default, minus the embedder — and `session/set_config_option` moves it, answering
  the complete option state and refusing a value off the list, a boolean, an unknown configId or session
  by name. That round's own red find: one client key spans one row **per model** (`resolveSession`'s
  keying), so the pre-fix load replayed only the newest shard and silently deleted everything before a
  model switch (`199b0df6`, red-sampled: the split test saw only `["switch","on the second model"]`).
  Gated by probe 62 (48 live assertions; scripted lane plus the §2 checkpoint arm) and `ACP*Tests`
  (35 across 10 suites; the config suites inject their option list so no host disk enters an
  assertion). 11-29 closed the class' fifth seat: a `session/load` in a NEW process re-fed the engine
  only the text halves of stored exchanges — the replay showed the client every call and result the
  refeed dropped. Measured two-process: pre-fix the reopened conversation answered
  `tool_call:exec_command` (a fabricated call, probe 62 §2's red sample) to a question only the stored
  call could answer; post-fix it names `read_file` and the marker planted in the stored `tool_calls`
  column. Gates: `ACPRefeedHistoryTests` (7, weight-free) and probe 62 §2 (checkpoint tier, SKIP
  without weights). The same arm convicted, and 11-30 closed, the stop-word lie: every fully
  answered ACP turn on the real lane answered `stopReason: cancelled`, because `EngineHandle`
  raises the request's `InferenceCancellation` in `continuation.onTermination` — normal completion
  included — and the prompt result read that raised flag as a client cancel. The verdict now reads
  a per-turn client-intent token (`turnClientStops`) that `session/cancel` and EOF raise and the
  request never sees; probe 62 §2's stop arm holds the live leg (red-sampled: `stopReason
  'cancelled'` against the pre-fix HEAD), the suite's scan test the seat. What remains: caller-supplied MCP
  servers (await the MCP child confinement ruling below); `tool_call_update status:"completed"` on a live
  turn only once real dispatch runs inside the ACP turn (replay already closes stored calls by their
  `resultFailed` bit). The turn-side delivery of a chosen id rides the existing `DirectInferenceClient`
  seam the GUI shares — no ACP-side gate re-proves it. `session/resume` stays refused by design: a stdio
  agent's live session cannot outlive the connection, and `load` is the honest re-open. The one thing no
  probe can fake is a real editor driving a real turn. The registry listing stays unreachable by the
  registry's own three-OS + authMethod rules (read 11-24) and is not on anyone's queue.


- **The LSP diagnostics slice is ruled and unfunded; the loop still pays a whole build per edit** (Tools/,
  Engine/). Ruled 11-25, the day design authority moved into this thread: consume `sourcekit-lsp` (the host
  carries it, `xcrun --find sourcekit-lsp` → the Xcode toolchain binary, measured) and expose **one**
  agent-facing diagnostics op behind an opt-in flag. The DAP lane is refused, not deferred: nothing in the
  loop debugs, so it would be a surface with no consumer. Premise measured 11-25: word-boundary grep for
  `lsp`/`sourcekit` in `Sources/ocoreai/Tools/` returns 0 hits, and the case-insensitive sweep's 6 hits are
  `lSp` substrings, so that scan only means anything with `-w` (the lesson consensus § What the corpus did
  not know, bullet 5 already carries). Spend gate: one board arm against the two resident arms
  (`scripts/eval/`), because `ToolSurfaceReachability` is this repo's precedent for machinery that stayed
  dark for want of a priced arm. Evidence home: `references-problem-map.md` § Field-solved here 2 and
  § What this map changes.


- **The full-run reds in the MCP/steer/admission suites do not reproduce filtered; the convoy's two
  proven members are fixed, the timing trio is unproven** (Tests/, MCP/). Two full runs on this host lost
  issues in `MCPStderrDiagnosisTests`, `EngineBusyAdmission`, `SleepSteerWake` and `CountTokensEndpoint`;
  one filtered run over the six suites 11-24 passed 53/53, with the suite whose budget is 2.0 s finishing
  in 2.02 s. This row first claimed a fixed-port 8777 collision from a `FATAL: address already in use`
  log line and was convicted the same day: that line is the fixture's planted complaint inside
  `MCPStderrDiagnosisTests`' python heredoc and prints on green runs (an instrument's output read as a
  bind failure). 11-27 convicted and closed two members with mechanisms, both the convoy's READER half
  (a suite asserting a *default* process-global goes red while a leased holder legitimately moves it):
  `CountTokensEndpoint` (`ScriptedInference` set process-wide by a leased scripted suite turns the
  unknown-model 404 into a 200-heuristic) and `MessageBuilderTests` (a moved workspace anchor injects a
  non-empty system prompt and the empty-guard stops throwing). Both now hold `ProcessGlobalLease`, each
  red-sampled its own full-run red that day (round in `CHANGELOG.md`). What survives: timing-budget
  sensitivity for `MCPStderrDiagnosisTests`/`EngineBusyAdmission`/`SleepSteerWake`. Owner call: a serial
  lane or a raised budget for those suites, and only after a red-sampled reproduction — an unproven flake
  is not a gate, and raising a budget without one is hiding a claim.
  12-01 added a red-sampled timing member: a full run lost both wall-clock arms of `EnginePoolLoadingGateTests`
  (6.271 s and 6.422 s wakes against their `elapsed < 5.0` bound — the arm's own comment claims the loose bound
  survives a loaded box, and the run pierced it), filtered 5/5 green, and green again in the very next full run
  the same day — convoy character, intermittent under suite-wide load; its sibling `ModelLoadProgressHonestyTests`
  fixture (same species: throughput needs two samples inside the store's 5 s window, one starved sleep pruned
  the pair) was reseeded the same day and its arm went green in the next full run (round in `CHANGELOG.md`).
  The family's shape: a wall-clock bound asserts wake latency, and full-run starvation passes any fixed bound —
  these arms assert release-vs-deadline ORDER, so their fix rung must keep the order claim (a clock seam or a
  reseed like the fixture's), not a wider number.
  **12-20 landed for the two convicted suites at the prescribed rung.** Third red sample (MCP arm
  6.387 s vs its widened `< 6.0`). `EnginePoolLoadingGateTests` + `MCPStderrDiagnosisTests` now assert
  the ORDER structurally — a normal return means the deadline never fired; the deadline's own error
  arriving is the at-the-window claim — keeping every starvation-safe lower bound (early-fire guard)
  and dropping every wall-clock upper bound; never-cut is caught by the native `.timeLimit` hang
  ceiling (2–3 min, above the worst wake tail measured, product-reds-first where the product has its
  own window). All three claims red-sampled (early-fire and never-cut surgeries, receipts in the
  12-20 CHANGELOG round); full 3939-run green under the load that used to pierce. Not touched per
  the ruling: `SleepSteerWake`/`EngineBusyAdmission` stay registered until each earns its own red
  sample; the serial-lane option is moot — the surviving claims need no quiet environment.


- **The nameless `tool_reference` still exits by silent drop; the availability claim closed 11-26**
  (Models/). The billed-but-invisible defect (`111c120f` shipped the instrument, its nonce-isolated WHOLE
  arms landed 905/908/905) closed 11-11: references render as naming text at the ONE accessor the guard and
  the prompt share (`AnthropicToolResultContent/text`), live 15/15 on probe 07 §2c with the name echoed like
  the TEXT control; the closed-log row carries the numbers and the splash precedent. 11-26 closed the face
  that row had named unmeasured: `Available tool:` renders only for a name the request's `tools[]` declares
  (`AnthropicMessageRequest.declaredToolNames` threaded through both readers — one reference, one
  availability answer), every other reference names itself `Tool reference: <name>` without the claim.
  sglang's refuse-by-name is a REQUEST exit and history never requests (ruled 11-26); vllm and sglang's
  carry-the-name cites stay at the `07 §2c` header. Gates: `AnthropicBlockHonestyTests` (the
  declared/undeclared/mixed arms, the guard↔prompt agreement test, and the wiring test through
  `toChatCompletionRequest` — if the set ever stops being threaded, the declared arm drops to the neutral
  wording and that goes red). What stays open is an exit chosen without a decision: a reference with no
  `tool_name` contributes nothing (the `toolName` guard in `AnthropicToolResultContent/text`). Strata's
  documented drop (a gone MCP server must not fail the session,
  `../references/Strata/serve/frontend.py:664-673`) is the shipped shape, but nothing ruled it. Owner call:
  keep the drop or refuse by name.
- **Sessions carry a TTL promise nobody enforces** (SQLite/, Scheduler/). Every `INSERT INTO sessions`
  writes `ttl_days` (default 180, configurable: `SessionCompressor.swift:114,120,72`; read back at
  `:1073`), and no code enforces it: the enforcer `purgeExpired()` had **zero callers** repo-wide
  (measured 11-09; it, its DTO `ExpiryTask` and the never-read helper `SessionModel.expired` were deleted
  same-round. The sweep that removed the genuinely-dead `MCPCallCache.purgeExpired` uncollided the name
  and `unreferenced_decls_ours` went 0→1, which is the claim catching what three files hiding one name had
  masked). Expired sessions accumulate
  forever. The promise itself (column + config) stays; deleting the never-run enforcer deleted no
  behaviour. Revival is cheap. The TTL SQL is in `git log -S purgeExpired`; the wiring call is
  destructive (it DELETEs messages and sessions) and needs the owner's route: sweep on a tick (which
  seam), on boot, or retire `ttl_days` from schema and config (also a promise change). Until then every
  "retention" claim about sessions reads as unenforced.

- **A tool result billed 5 tokens on the default checkpoint. Closed 11-16; three residuals beside it** (Engine/),
  convicted and fixed: the std-reasoning lane (the unconstrained no-tools route) snapshots history
  as `(role, content)` pairs and rebuilds `Chat.Message(role:content:)`, erasing `tool_calls` and
  the result pairing before the template. Whose main loop skips `role:"tool"`. Ever sees them.
  Discriminator: declaring `tools[]` billed the full block; an assistant with `tool_calls` on the
  no-tools route billed zero. Two sites: `mayRunReasoning` now refuses tool-metadata history (the
  media precedent. Refuse the flat lane), and the DTO conversion keeps the assistant's content
  beside its calls. Probe 57 promoted, green: three faces +2 307, control +2 488. The dig also
  convicted a shipped pool belief. A filled tool/media turn returned to the pool behind an empty
  ledger on the word that "ChatSession reconciles it against its own transcript"; it APPENDS, so
  the next `anon:`-key conversation inherited the old KV (measured 3 092 vs a true 736). The
  release site now discards a turn that cannot account for its own KV; probe 57 arm 5 pins it
  (+15). Residuals: (a) closed 11-29, quoted the same day: the guided lane flattened its
  history to `(role, content)` pairs, and one legal tool-loop turn billed 892 through
  GuidedGenerationLoop against the engine's own 2 781, with the constrained answer blind to
  the block (a value planted inside it never came back). The lane now builds its history from
  the wire DTO (`guidedGenPairs`/`guidedChatMessages`, `GuidedHistoryPairingTests`) and every
  `.done` carries the prepared prompt's size, so the lane cannot bill a smaller number than
  it prefilled; probe 57 §7 holds the parity arm and the planted-value arm live;
  (b) the MTP loop still never re-appends its own assistant tool-call turn;
  (c) a tool loop pays cold prefills from turn two, bought against warm-and-wrong (the append is
  measured; the duplicate-loop shape is inference). (b) closed 11-17: the MTP tool loop now enters the
  calling assistant turn before any result (upstream `ChatSession.swift:1959` shape), the boundary
  records an unpaired history loudly, and `MTPToolLoopHistoryTests` gates the pair (incl. the exact
  pre-fix orphan shape); the live arm on a serve with a drafter checkpoint stays the escalation tier,
  this host serves the owner's session and loading a 12B+ mtp checkpoint would contend with it.
  Gate: probe 57 (seven real arms since 11-29), plus `MTPToolLoopHistoryTests`,
  `GuidedHistoryPairingTests`, and the class' fifth seat — the ACP resume refeed, since
  11-29 — by `ACPRefeedHistoryTests` and probe 62 §2 (row above).

- **The entry count seam flattened tool history too. Closed 11-29, same day as it was booked** — closed; full record in `closed-items-log.md` (12-11 slimming).
- **Durability is priced twice, and the second price indicts the mechanism, not the message** (Tools/, eval/),
  the pre-write gate (refuses valid→broken syntax, keeps old bytes: **110/110 corruptions stopped, zero silent
  damage**) cost the frozen set **2.17 tasks/52 (p=0.0146)** at bare reason, and still **1.83 (p=0.0266)** with the
  field's best payload. Stated line (codex `lib.rs:353`), the caller's own failing bytes quoted verbatim
  (openclaw `edit-diff.ts` shape), the recovery-proven ordered retry. **Pooled b=35 c=11, p=0.00054**. At this
  checkpoint repair is rewrite-through-broken-states and the refusal, whatever it says, removes the stepping stone;
  this is also why no comparator tree gates writes (11-09 survey). Owner's remaining question, sharpened: pay the
  ~2-task fixed price for zero-corruption anyway (a stranger's script survives), re-measure the same patch on a
  larger checkpoint where repair-by-rewrite may not be load-bearing, or close the trade. Patches + both verdicts +
  the 15-test suite: `scripts/eval/proposals/syntax-regression-gate{,-v2}.patch|.md`; ledgers `20261108-230722`,
  `20261109-001350`.
- **The board's largest measured gain sits reverted, and the veto that killed it was itself convicted by trace**
  (scripts/eval/), `verify-order-before-done` ("before you call a change finished, run it with `exec_command`"):
  ledger `20261114-162118` is void (the variant arm was a CLT-debug binary, 174 MB vs a 95 MB release base), and the
  one clean k=6 pair `20261114-170902` moved **27.83 → 34 of 52, McNemar b=11 c=45, p≈0** — then reverted on the
  strict veto (`make-failing-test-pass` 6/6→2/6, `edit-rename-key-keep-value` 6/6→3/6). The veto's stated mechanism
  ("an unbounded run invites exec storms") is false on the trace: `edit-rename-key-keep-value` dispatched **exec=0
  in every run, pass and fail alike**, and the two flips trace to `python` not existing on this host — the named
  remedy `exec-notfound-path-hint` then measured p=0.66 (`20261115-123645`), and the narrowed
  `verify-rerun-command` lost the gain outright (p=1.0, `20261114-205247`). So: one clean +6-class result, n=1 run
  at k=6, killed by an explanation the same round disproved, tracked nowhere until this row. Next rung is a re-run
  on the current binary with the `python`/`python3` confound closed — and under the LFM3 baseline (owner, 11-30)
  every figure above is a different checkpoint anyway, so it is re-measurement, not resumption.
  **Resolved 12-18 — re-measured on the current binary; the change is obsolete, not landed.** Fresh board run on
  HEAD `ef758664` (release binary, LFM3 baseline, k=1): **42/45 (93.3%)**, identical to the 12-16 `fbe8a773`
  baseline, so the since-landed embedder/build/contract commits did not regress it. Every task on the targeted
  face passes — `fix-off-by-one`, `fix-wrong-key-decoy`, `fix-off-by-one-slice`,
  `multi-step-two-derived-writes` — and the veto's two regression tasks (`make-failing-test-pass`,
  `edit-rename-key-keep-value`) pass too, so the python/python3 confound is moot. The only stable-fails are the
  json grounding trio (`json-object-closes`/`json-schema-report`/`json-two-integers-closes`) — a *different* class
  (response_format×tools grammar conflict, ruled disclosed gap, model-independent) that an ordering clause cannot
  fix. Verdict: safe to land (the veto stays disproved) but **obsolete** — the claim-without-verify face was
  resolved by the work since 11-14, and landing it would grow `toolActionDirective` for zero measurable board
  gain. Not landed.
- **The loop can now price a build; the base it trusts is still the operator's** (scripts/eval/),
  `HYPOTHESIS_AXIS = ("binary",)` is granted only when both arms state the same commit (gates: `_autoab_selftest.py`
  scenario 14, 18/18 mutations), so a base root written before 11-09 is refused, not trusted; the loop still takes
  its base from `OCOREAI_AUTOAB_BASE` rather than measuring one per invocation. Self-baselining costs +k board
  runs per loop and is the owner's call. `edit-noop-split-strip`'s McNemar row (`20261109-213417` refused on the
  old rule) is next round's claim, not this one's. Verify's next rung is harness-side. Owner's
  call (touches the approval promise); three 11-14/15 adjudications pinned the prompt side (`autoloop.tsv`).
- **The frozen board cannot seed a CRLF file, so no byte-fidelity class is priceable there**
  (scripts/eval/), `grep -c '\\r'` is 0 across `tasks.json` (45) and `tasks-edit-repair.json` (52), so
  `edit_file`'s line-ending rung (`FileTools.Endings`, 11-10) has no task that can move: a
  strip-proposal would return "inside noise" because the instrument is blind, not because the change is
  free. Seeding a CRLF fixture means editing a path `autoloop-protected.txt` names a human act, so the
  call is the owner's. Gate meanwhile, and byte-exact: `LineEndingFidelityTests`.
- **A `response_format` turn could not ground itself — grammar FIXED 12-31, the judgment gap stays open**
  (Engine/, Handlers/). Historical: with `tools[]` declared beside `response_format` the answer grammar won
  (`OpenAIModels.swift` "the JSON wins", four orderings measured there) and the turn could not emit a tool call
  first, so it fabricated instead of reading (board structured tasks, both arms 11-08, deterministic at temp 0,
  3/45 tasks priced). The disclosure shipped same day: tier row `structured_output` + probe 54 pins
  disclosure↔behaviour.
  **12-31 the veto is gone (landed, CHANGELOG 12-31 or-form entry)**: both channels + `tool_choice` auto now
  compile one structural tag, `or[caller-schema, tool-envelope]` (`grammarTagString`), the same composition sglang
  ships for auto at its current HEAD (`~/references/sglang serving_chat.py:3285`, `function_call_parser.py:714`)
  — which OVERTURNS the 12-14 hand-read below (the parity premise aged out; sglang moved). Compiles and drives
  generation on this host's vendored xgrammar (unit + probe 54 §2c: demanded arm fires 2/2).
  **What remains is the checkpoint, not the grammar**: LFM3 temp 0 answers the tag turn ungrounded 3/3
  (probe 12 §7 xfail-open) while the same model calls `read_file` 2/2 under `tool_choice:"required"` —
  competence measured present, choice measured absent. The board's json trio stays red on LFM3 (42/45).
  Two honest closes, neither taken yet: (a) a stronger checkpoint takes the call arm on its own (xfail promotes
  on 3/3); (b) per-iteration enforcement — iteration 1 envelope-only, caller schema only on the answer
  iteration — engine-side surgery inside the guided turn that FORCES one tool round on every combination turn,
  a latency and §6-shape cost, owner call. Arm order is not a lever: an or-format's first-token mask is the
  union of its arms (inference from the mask algebra; arm-order A/B would prove nothing worth a round).
  **12-12 re-measured on the designated baseline (LFM3, today's release binary), four arms by curl**: schema
  WITHOUT tools 3/3 clean and truthful; WITH tools the turn answers immediately — no tool call can pass the
  winning answer grammar — so it fabricates: `"chars": "??"`, `"first": "The user says: "`. The log confirms
  the guided loop engaged (`Routing through GuidedGenerationLoop`); nothing is corrupted (`json.loads` accepts
  every arm), so this row's mechanism is the whole story. Board cost now **2/45 stable** (the two `json-*`
  tasks of the 12-12 repeat row). Disclosure↔behaviour still agrees (probe 54). The ruling stands: the fix
  waits its consumer.
  **12-13 corpus precedent registered (read, not adopted)**: OpenClaw solves the *visible* half of this gap —
  a format the turn cannot ground from its own wire field is rendered into the prompt text instead
  (`~/references/openclaw/src/infra/outbound/delivery-format-prompt.ts:9-11,44-56`: lead "The JSON below is
  generated by OpenClaw … follow its response_format" + fenced JSON block, attributed to the harness, not the
  model), and its `via: "message_tool"` variant (`:12-13`) is exactly the format-beside-tools coexistence: the
  lead tells the model the delivered text rides a tool call, so grammar and format stop fighting for the same
  token stream. Boundary kept honest: theirs is a prompt-side channel contract, not a `response_format` wire
  answer, and it does not remove the fabrication when the answer grammar wins — it only stops the model being
  blind to the contract. If this open item ever gets its consumer, this is a cheaper first rung than the
  per-iteration grammar surgery.
  **12-14 comparator hand-read at HEAD — the parity premise is verified, not cited.** Both comparators
  root names were hand-read at their trees' current HEAD (sglang `802d54ca3c`, vllm `bded28aa06`),
  replacing the old `serving_chat.py:1130` cite (the line moved; the mechanism is confirmed). General
  case (`response_format` + `tools[]`, `tool_choice` auto/none): both let the response grammar win and
  block the tool call, exactly as this tree does. sglang: `_tool_call_parsing_active` returns False
  whenever `_response_parser_json_response_format` is set (`serving_chat.py:1382`), and that flag is
  `json_answer and grammar_start != GRAMMAR_AT_ANSWER` (`:2028`), the general case landing
  `GRAMMAR_FROM_START` (`:1999`) — the JSON grammar frames the turn, no tool call is parsed. vllm:
  `adjust_request` overrides the grammar with a tool schema only when `tool_choice` is required/named
  (`abstract_tool_parser.py:147-160`); under auto + `response_format`, `get_json_schema_from_tools`
  returns None and the caller's schema is the grammar. The one call-admitting shape in either tree —
  sglang's `GRAMMAR_AT_ANSWER`, whose JSON-answer grammar "admits native calls instead of the answer"
  (`response_template.py:192-195`, built at `serving_chat.py:2010-2026`) — is gated on
  `reasoning_gated`: a `response_template` checkpoint with think-end tokens plus `require_reasoning`.
  It is not the general case, and the board's three structured tasks carry no reasoning template. So
  the per-iteration fix would still DIVERGE from both field leaders for the request shape that fails
  here; the ruling stands on hand-read ground, and sglang's answer-frame is the field's reference
  shape for the day a consumer needs a grounded structured answer.
- **A stall stops MTP hard, the std lane only by consent** (Tools/, Engine/). The ladder and
  `LoopStallTerminationTests` landed; upstream `mlx-swift-lm`'s `restart:` loop (ChatSession.swift:1164) still has no
  cap, and a std-lane hard stop throws out of `toolDispatch` (:1632) reaching the wire as an error, not a
  finished turn. The terminal word for four faces is the owner call; field constraints mined
  11-03: `CHANGELOG` 11-03(1).
  11-29 read narrows it to picking a word, because both directions already agree on the shape. Ours, shipped and
  gated: `AppError.contextWindowExhausted` answers 400 with `error_code: "context_window_exhausted"` plus the two
  numbers the client needs (`post_tokens`, `cap`), measured live 11-28 (`post_tokens: 15077, cap: 4096`). The
  field's minimal baseline, read 11-29: `mini-swe-agent` never guesses either — every exit is a named
  `exit_status` the judge reads off the trajectory (`agents/default.py:122-147`: `LimitsExceeded`, `TimeExceeded`,
  `RepeatedFormatError`), and the limits are checked before the spend, not after. So a stalled turn wants the same
  pair the wall already has: one `error_code` naming the stall, carrying the ladder's own counters (zero-gain
  count, the repeated call identity), instead of the std lane's current error-out of `toolDispatch`.
  Note what the comparison also says: the zero-gain ladder is a mechanism the minimal baseline does **not** have
  (a stalled model there just burns budget until the step or cost limit fires), so this is one place our loop is
  ahead of the shipped field practice and the gap is disclosure, not detection.
- **CoreAI / macOS 27 items unverifiable on this host** (Engine/). Three `@available(macOS 27.0, *)` or
  SDK-gated sites (detail: `docs/agent/build-gate-reality.md`) ⇒ no blind fix and no claim of one; their
  suites now skip on this OS through `PlatformPremise.hasMacOS27` instead of reporting a red.
- **The coreai fork's debt is named open verdicts, not a drift window** (Engine/). The drift window is
  now closed: the full `0bfb548..ca2aecf` (+46) read (§ Window read 11-23 (b) of
  `docs/agent/coreai-fork-window-log.md`) ported three live bugs (#537 sampler cache, #533 gate/span
  leak, #522 grammar-session key + padded mask, plus #524's +inf half), stamped every mirror whose
  window was adjudicated, and adopted the axis. `make drift` reports `coreai-models 0 new`. What
  remains is the verdict debt, one row each with its action in that log: #412's GPU-error stop and
  #490's repetition-penalty carry-in (ports landed 11-12, runtime pending the macOS 27 window), #368's
  whitespace damping (CoreAI-only, unverifiable here), and three names this read surfaced:
  1. **#294 additive penalties are on the wire but off the engine**, `/v1` accepts
     `frequency_penalty`/`presence_penalty`, the CoreAI pipelined GPU sampler never compiled them
     (upstream's additive stage is the missing piece) and the CPU fallback applies neither; the MLX
     lane honors them. Invariant 2 exposure. The wire promises, the engine silently drops. Waiting
     the same host.
  2. **#530 bundle-declared `eos_token_ids`** (Gemma 4's `<|tool_response|>` = 50). The CoreAI lane
     reads no bundle stop-ids (0 hits in `Sources/`); stop semantics ride the wire `stop` field alone.
  3. **#509's `maxConsecutiveUnknownIds`**. Their decoder trips when sampling repeatedly lands in a
     padded vocabulary; our decoder has no such guard, so a stuck sampler runs silently to maxTokens.
  The ledger's other face, re-measured after the adopt: of 57 candidates **15** remain no-baseline
  (was 25). Files this window never touched, whose full absorption history stays unverified rather
  than stamped into a false green; `Handlers/DecisionsHandler.swift` is honestly one of them (an MIT
  in-tree file whose only sha is another mirror's cite). One of them is a rename blind spot, because
  upstream `Samplers/CompositeSampler.swift` became `ReferenceSampler.swift` (#545) and the ledger
  maps by the cited path, so our CPU-sampler copy tracks a dead path. The manual instrument is in
  the window log. `make drift` prints both counts every round.
- **Three named follow-ups from the coreai `+38` window read** (Engine/; full evidence
  `docs/agent/coreai-fork-window-log.md` § Window read 12-21). Each row owes the address only here.
  1. **#628 Qwen4-bundle runtime unported** — the CoreAI lanes refuse an n-gram graph at load (named
     guards, see the log); consuming it needs the n-gram input path ported and a Qwen4 CoreAI bundle
     to verify against. Waits: a CoreAI Qwen4 n-gram bundle, owner's lane choice.
  2. **#601 prefill-graph auto policy DEFERRED** — upstream sizes the graph against weight bytes; the
     fork has no `weightBytes` surface at the `loadPrefillGraph` call sites, so the honest port needs
     that plumbing first. Waits: my hand when a round costs the memory-pressure path.
  3. **#580 tool calls written before the closing `</think>` PENDING** — the fix rides 273 upstream
     lines against this fork; closing needs a live repro from a reasoning model that emits the call
     before the closing marker, plus upstream's `ReasoningExitMarker` corpus. Waits: the repro.
- **The mlx-swift-lm window (+15 at 11-28; the `+9` and `+6` below are the 11-23 and 11-05 readings) hands us a
  truth we cannot read until the bump** (Engine/). Read 11-05 in
  a local clone at `c8dabc6`: `GenerateCompletionInfo` gains `speculativeDecodingFallbackReason`
  (`Evaluate.swift:3083`) naming the five reasons a session with speculation configured ran plain
  generation. We already consume that struct's siblings (`passthroughReason`,
  `speculativeDecodingTelemetry` → `EngineEvents.swift:88`), so the traditional-SDC lane's silent fallback
  is the one face still unnamed. Same window: #747's `RotatingKVCache` mask fix is **inert here** while
  `keep == 0`, which is every path we reach, `makeKVCacheConfiguration` (`MLXBridge.swift:896`) passes
  `strategy` + `rewind` only, and `Capacity.init` is the sole route to `keep > 0`, defaulting to 4, so
  setting a capacity silently pins 4 tokens. Upstream `mlx-swift-lm`'s `restart:` tool loop is still
  uncapped (`ChatSession.swift:1226`), so the stall item above keeps its premise. Instrument: `make drift` prints
  the axis; the markers for the files #581 touched live in `docs/agent/engine-line-cites.md` (the anchor gate retired 11-16), 13 per
  `api.github.com` pulls/581, of which our cites reach two: 27 markers into `ChatSession.swift`, 9 into
  `Evaluate.swift` (re-grepped 11-06; re-grep before repeating).
  Premise flipped 11-06, the same day it was written: Metal is restored (that day's `toolchain-check` →
  `metal=ok-probed`), and git-over-https. Read dead (curl 28/HTTP2 framing) earlier the same day. Answered
  again that evening (`git ls-remote --heads https://github.com/ml-explore/mlx-swift-lm` exit 0, refs listed).
  A flapping host premise, so re-test that one line before the hand; nothing was re-resolved blind. Owner call
  unchanged: the bump is a hand, not a gate.

  **The header's "+9 at 11-23" is a stale count, convicted 11-26 against the instrument.** `make drift` now
  reads `mlx-swift-lm HEAD=6759555f2 +9 vs base=bf5a5d438` (mirror `~/references/mlx-swift-lm` is AT
  `6759555f2`, 11-19; `git merge-base --is-ancestor` says the pin is 9 behind main), and that live +9 is a
  *different* set than the one this row read 11-23 — re-enumerated `pin..HEAD` oldest→newest:
  `#733 7517abc, #800/#803 5a14024, #802 ca661dc, #772 cb59e9a, #812 4c21c84, #809 5a4418c, #716 4daac23,
  #817 f764e2b, #813 6759555` (11-17→11-19), **none of them an ancestor of the pin** (all pending). #747
  (`2775ddd`) IS an ancestor of `bf5a5d438`, so this row's "#747 inert here at keep==0" stays true — it is
  consumed, just inert; the stale number was the header, not that finding. Two of the live +9 are ours-shaped,
  both read at the mirror this round, both **consume-at-bump** (owner push window, § Upstream 1), not local
  defects: **#733** adds optional `logitSampler:`/`logitProcessor:` to `GuidedGenerationLoop.run` (nil keeps
  greedy; a sampler picking a grammar-excluded token throws) — the guided-gen primitive the "thinking is
  uncounted on the tools lane" row and the per-iteration-grammar shape would ride, once the pin carries it;
  **#812** first half fixes the Qwen XML `<parameter>` scan — a value left unclosed is now ended by the next
  line-initial `<parameter=` (Qwen's own reference-parser shape; the shipped bug swallowed every later
  parameter into the first argument and replayed four times in a live multi-turn run), second half reclassifies
  a well-formed call to an undeclared tool from `malformedSyntax` to `undeclaredTool` **naming it** — the same
  refuse-by-name shape our `settings.toolsSurface.enforce` row wants, so the undeclared-tool face should read
  this parser's behavior at the bump, not re-derive it.

  **The window moved again: `make drift` reads `mlx-swift-lm HEAD=026d599e5 +15 commits vs base=bf5a5d438` (11-28).**
  Six commits over the 11-26 reading — #773 (per-row rotary/scaling in batched LLM+VLM), #830 (LFM2-MoE expert
  order), #829 (segsum batch mask), #822 (full-vocabulary entropy beside token log probabilities, in
  `Evaluate.swift`), #727 (the reserve's decode cost, below), #835 (Bonsai 2.5 Hadamard rotation in one Metal pass).
  Read so far, by consumption surface: **#727 read in full** (it is ours-shaped, see the rewind row: our pin pays
  the concatenation the commit removes, measured flat on this host's shapes), **#822 read at its diff** (it adds a
  field to the logprob result; `grep -rn entropy Sources/` finds no consumer, so it is consumption-at-bump, not a
  local gap), **#773/#830/#829/#835 read at title and file list only** — they touch `MLXLLM`/`MLXVLM` model
  internals and one Metal kernel, none of them a symbol this tree names, and they are named here rather than
  stamped clean: the bump's own read owes each of them a verdict (`scripts/upstream-drift.sh`'s ledger is the
  instrument that refuses a silent skip). Bump still the owner's push window (§ Upstream 1: a hand, not a gate).
- **A rejected-tool-call streak surfaces as a 500, not a usable turn** — closed; full record in `closed-items-log.md` (12-11 slimming).
- **A no-tool turn steers and stops, both halves flag-staged** (Engine/). Upstream #608/#798 at the
  `bf5a5d438` pin owns mid-turn input: `steer(_:policy:)` ends a step at the next safe point *inside a
  thought* (upstream-app measured 0.22-0.30 s steer-to-new-text vs 6.9-8.1 s pre-#798), and
  `interrupt(response:)` ends a response there with the reply recorded, no rollback,
  `GenerateStopReason.interrupted`. Both halves reached the std `ChatSession` lane behind one opt-in
  (`InferenceOptions.midTurnSteer`): steers submit at any generation boundary (11-18), and a user stop
  calls `interrupt()` from the consuming loop and drains to the stream's normal end (11-20), so the
  retain-vs-rollback split landed as **retain**. The pooled release books a turn whose KV matches the
  transcript upstream recorded, where consumer-cancel had rolled the transcript back under a pool
  history the release had already extended (shape read of both sites, not a live number). Still open,
  none of it decision: the flip-to-default is the owner's (paired board verdict + probe 21 `chat`-arm
  green, loser deleted whole. The 11-11 adopt ruling); the wire lane has no `midTurnSteer` caller
  (GUI only today); the queued-input guard (codex's second tier) stays ours to design; and the lanes
  that bypass `ChatSession` (MTP, the flat token route) keep consumer-cancel's rollback. Their
  `.interrupted` arms are permanent shape, not unwired. The stall row's terminal word stays the owner's.
- **Thinking is uncounted on the tools lane** (Engine/). Probe 44 §2: 550 chars, no
  `reasoning_tokens`. Upstream counts only via the processor that also bounds the thought, and a
  bound there starves the tool call (§2b: 200→500 at 64 tokens). A count-only processor waits
  upstream. Owner call. Datum 11-07 (the wedge's own task prices it): of 4 §2 runs on the shipping
  tree at Qwen3.6-35B, **1 died `finish=length` mid-work**. First-person narration ate the harness's
  900 tokens after 4 executed `exec_command` calls, and 3 passed (`finish=stop`); the pre-bump
  v0.1.14 artefact went red on its own k=1 with a different mechanism, so the flip is at the budget
  boundary and predates the +13 window, not a regression from it. The pass rate is unmeasured; the
  flip is. Sample lines: CHANGELOG 11-07 (wedge re-check). Datum 11-04: the model family ships a wire word for this cost,
  `preserve_thinking` retains "reasoning context from historical messages"
  (`../references/Qwen3.8/README.md:25`), so a caller that retains thinking pays tokens we cannot price
  for it (inference from a README, not a measured interaction).
  **12-13 re-measured on the designated baseline (LFM3, today's binary) — the uncapped half now has its consumer.**
  Three controls on one server: plain lane `max_tokens:64` → `completion_tokens=64` with `reasoning_tokens:33` inside
  the cap (`details` present); tools lane `max_tokens:64` → StdTurn `tokens=117 reason=maxTokens` (reasoning runs
  free, the CONTENT segment hits 64); board replay byte-exact at `max_tokens:3000` → StdTurn `tokens=10487
  reason=eos` with 372 chars of content — the thought stream answered itself 10k tokens past the declared budget,
  uncapped. Same mechanism explains every `copy-with-suffix` board fail: the morning's 2415/2584/2545 on a 2000
  budget and tonight's 3403 on 3000 are content-cap hits + free reasoning overrun, so raising the task budget only
  pays the overrun, it does not cap it. The wire stays honest (usage reports the true spend; invariant 2 holds on
  the count) — what is NOT delivered is the requested ceiling. Board cost of this row: 1/45.
  **12-13 evening, same session — CONVICTED by reading our own site: neither surviving shape was right.**
  `EngineInference.swift:4649-4651` (the 12-08 sum-fix) states the shipped shape: the server-internal tool loop
  runs one `generate()` per step, each step receives the FULL `genParams.maxTokens`, and the turn's usage line is
  the sum. Every measurement fits with no thinking-escape at all: knobcal 117 = 2 steps (64-cap + 53-eos),
  copycal 10487 ≈ 4 steps (three 3000-caps + a 487-eos tail) and its `copy.txt` exists on disk — the turn was a
  multi-step tool loop, `fed=1 of 1` counts message feeds, not generates. Single-call turns cap exactly (64/64).
  The `copy-with-suffix` fix is therefore real budget sizing for the final copy STEP (~3400 content tokens
  measured; task raised to 4000), not a lost cause. What remains is a SEMANTICS decision, ruled this session and
  held here for override: keep per-step budgets (a shared per-turn cap starves the terminal tool-call step — the
  §2b measurement is exactly this failure), and surface the semantics where clients discover contracts
  (`/v1/capabilities` prose), because the OpenAI spec words `max_tokens` as per-request and our server-internal
  loop (which vllm/sglang don't have — their loops are client-side) delivers per-step. The earlier wording in
  this entry — "reasoning escapes the cap" — was inference that the site read convicted; its discriminants were
  real, the extrapolation was wrong.
- **Pin 1's window is taken, so the two ours-shaped commits are now unconsumed, not pending** — closed; full record in `closed-items-log.md` (12-11 slimming).
- **MTP acceptance is threaded and unused as a signal; its sounding suites are deleted** (Engine/, Tests/),
  found by reading, not by a scan. ① The counters are real: `proposedDraftTokens`/`acceptedDraftTokens`
  (`EngineEvents.swift:105`) are threaded at `EngineInference.swift:3432`, `:4229` and read by
  `ChatViewModel.swift:1189`. ② Resolved 11-11: `b1cfb64`'s two "behavioral" suites (14+13), which
  *sounded* like this gate, were independently re-read and deleted. Every assertion judged its own
  literals, none called production; the closed-log row carries that proof plus the real guided-gen gates
  that stand. The threading's one emit + one read landed 11-19 weight-free: the script may declare
  `proposedDraftTokens`/`acceptedDraftTokens`/`passthroughReason` and `ScriptedInference.stream()`
  rides them as-is into the same three `.done` slots the real engine fills and `DirectInferenceClient`
  destructures; `ScriptedEngineTests` pins both boundaries (declared arrives verbatim, undeclared
  stays nil. A script that names no drafter owns no acceptance). Measured, still ungated: the REAL
  engine's fill of those slots (it needs the live drafter named below); what stays open is lane policy
  on acceptance, which the ruling keeps with the loop-flag flip.
  ③ The field spends that same counter as lane *policy*, not a published number: `mlx-serve` stops speculation
  mid-decode once per-draft acceptance falls under break-even and stays off for the request
  (`../references/mlx-serve/docs/performance.md:20`, re-read at site 11-26 — the gate is there, sticky per
  request, plus a prompt-time repetition gate ahead of it). `MTPLX`, the tree our own lane is measured
  against, was carried here as "32 d quiet, no new drafter behaviour pending" — **the quiet-month is dead;
  it came from a stale window count, not from the tree** (this file's own registry row read the live product
  on 11-20). Re-measured 11-26 at `b16e30ee` (11-24): 490 commits/30 d, tags `v2.12.3`→`v2.13.3`, the 2.13.x
  run 11-22→11-24, and the releases are MTP-lane movement: `2.13.2` makes three draft proposals the
  Inkling-2-Mini default depth, `2.12.3` resumes a saved prompt after the last committed token and answers an
  uncovered restore by name (`no_snapshot_coverage`), and the tree ships a **demotion ledger**
  (`mtplx/demotions.py`, "Nothing goes slow in silence": every exit from the lane the engine was built to run
  records a count and one plain line, read by `/health`, the request log and `doctor --explain`). What was
  NOT read today: whether its lane stops speculation on per-draft acceptance — the three-proposal default is
  a depth choice read off a release note, not a cutoff. **Ruled 11-11:** the 27 are
  deleted (②); whether the lane acts on acceptance *at all* rides the loop-flag flip. Lane policy written
  for a loop being retired pays twice, and the scripted engine makes the real gate one emit and one read
  on the surviving seam, not a new surface. Why no scan owns this: two attempts on 11-04 failed in opposite directions (one flagged 233 tests,
  the other zero) because `extension String` in `Sources` makes a plain `String?` annotation look like a
  production reach, only reading, or a mutation that must go red, decides it.
- **Rewind is landed; the reserve is visible, overridable, untuned — and its cost is now measured** (Engine/), 1024 rows measured on
  one checkpoint, not tuned to model or memory pressure, so an edit further back than the reserve still pays its
  full prefix. Since 11-11 the number is not hidden: the kv-cache endpoint publishes `rewindReserve` with its
  `basis`, and `OCOREAI_KV_REWIND_RESERVE_TOKENS` overrides once at boot (0=off; a negative or unparseable value
  keeps the default and says so on the wire). Tuning can now be priced against a number the operator can set.
  `SessionRewindOnDivergenceTests` + `KVCacheRewindReserveTests` + probe 27 hold the wiring and the number.
  **What the reserve costs, measured 11-28 on this host** (`gemma-4-e2b-it-4bit`, marginal ms/token by differencing
  two lengths over one prompt, medians of 3): reserve 1024 vs 0 reads 10.84/10.98 ms/tok unbounded and
  11.22-11.49/11.20-11.57 ms/tok with `max_kv_size: 2048` — flat inside run-to-run noise across prompt lengths 1.5 k-2.2 k.
  The reason is structural, not luck: at `keep == 0` the pin's `RotatingKVCache.retainedView` returns a slice, so
  the concatenation upstream measured fires only with a pinned prefix (`keep > 0`, i.e. a requested capacity) and a
  window big enough that the copy dwarfs one layer's attention. Upstream #727 measured that shape at 12.0 → 8.8 tok/s
  (granite-4.1-8b, 8 192-row window, 1 024 reserve, ~1.3 GB copied per token) and fixed it on 11-26; our pin
  `bf5a5d438` predates it (`git merge-base --is-ancestor fa4c14a bf5a5d438` → exit 1), so the pairing is exposed, not
  free: `max_kv_size` now sets `preservedPrefixTokens = min(4, n-1)`, which is the concatenating shape, and the copy
  is bounded by the caller's own window. Owner call stays the tuning one; the #727 half arrives with the bump.
- **A bounded cache and a compressed cache cannot compose; the trade is stated only on one face** (Engine/, UI/).
  `max_kv_size` (a wire field on the OpenAI chat face, and the GUI's per-model "Max KV" box) now reaches the engine
  as a typed capacity (`MLXBridge.makeKVCacheCapacity`). Bounding the cache turns every attention layer into a
  rotating one, and a rotating leaf satisfies no compression strategy (`KVCacheLeaf.supports`, read at pin
  `bf5a5d438`), so a bounded request runs uncompressed — and `EngineConfig.kvCacheQuantization` defaults to enabled
  with `kvScheme: "turbo4"`, which makes that every bounded request, not a corner. Measured 11-28 on
  `gemma-4-e2b-it-4bit` with the capacity stored on the model: `capacityDisposition: fully_applied`,
  `capacityAppliedLayerCount: 3`, `compressedLayerCount: 0`, `skippedLayerCount: 15`. The choice is upstream's own
  legacy shape (`.allowPartial`, the policy `KVCachePlan` used for this pair before our typed path existed), so the
  strict `noCompatibleLayers` refusal — a 500 naming neither knob — is what the alternative shipped as.
  Owner call (a promise, so not root's to make): refuse the pair per request naming both exits, disclose it on the
  turn, or say it in the "Max KV" hint copy (`Localization` `Models.ParamMaxKVHint`, both locales), which today
  reads "Max KV cache size (enables rotating cache)" and mentions no trade. What is honest today: the turn claims no
  compression it did not deliver, and the one face built to answer "what did the cache actually do" says so.
  `KVCapacityDeliveryTests` pins the policy split (bounded → partial, unbounded → demand it), so a silent flip of
  either half goes red.

- **Reasoning-lane traffic is priced, still not warm** (Engine/). The no-tools lane pays its own
  turn into `KVCachePriceLedger` (never the never-fed session); residency honestly stays
  `not_observed`. Probe 35 §2-3. The owner's pooling call covers the rest: the lane frees its
  cache, so no-tools traffic cold-prefills every turn (probe 19 red) and writes none of the
  pooled branch's per-turn lines. Probe 31's `StdTurn` control and probe 32's `promptHash`
  read exactly those. Probe 29 is green since 11-14: its two reds were the instrument's own
  blindness (header read off the wrong response, a busy turn that was a token budget not physical
  work), not the wire. guided/MTP lanes log `not priced`, not a price.
- **The video record still trusts the processor consumed the frames** (Multimodal/). The 11-07 over-report
  is closed at its root (media turns had been routed onto the std-reasoning lane, whose `(role, content)`
  rebuild drops `Chat.Message.media`; probes 08/17 flipped green with the routing fix). Residual: the rule
  itself. Decodable parts in a completed turn, not tokens received. Can still over-publish on a
  checkpoint whose `processor_class` ignores `input.videos`; the color-naming gate covers only the probe
  checkpoints (next row; `VideoDeliveryLedger`).
- **Video publishing is per-checkpoint** (Multimodal/). One processor reads `input.videos`, the other does
  not, so it is never inferred from architecture; a turn that got frames but never answered is not
  counted; relaxing that is untested (`VideoDeliveryLedger`).
- **Screen capture cannot start a stream headlessly** (Multimodal/). Authorized, display attached, still
  "cannot start stream", while the camera on the same box delivers: an SCStream-in-no-GUI-session limit,
  not TCC. `screenStatus` is `ready` only after a delivered frame.
- **GUI e2e proves the window, not the driving — driving now measured, still ungated**. The completion
  leg stays the escalation tier's: the field ships model-backed agent gates on self-hosted silicon only
  (Rapid-MLX's `agent-gate.yml`). Accessibility control was unverified until 12-15, when this host drove
  the installed bundle end to end with `AXUIElement` + `CGEvent` (a throwaway probe, not a gate — new
  gates are frozen): it read the sidebar nav, opened the model menu and read its rows verbatim, picked an
  arm, typed into the composer and read the reply out of the tree (`ocoreai: GUI_AX_OK` on the LFM3 arm).
  Two instrument facts a future driver owes: a `List` row exposes no `AXPress` (only
  `AXShowDefaultUI`/`AXShowAlternateUI`), so selection needs a posted mouse click or `AXPick` on a menu
  item; and a `CGEvent` Return does not fire the composer's `onSubmit` while System Events'
  `keystroke return` does — the product's plain-Return-to-send was proven that way, so the missed submit
  is the driver's shape, not the app's. The row stays open because nothing gates this: the driving
  harness the tool-surface flip waits on (§ "A turn's tool surface costs 19 points") still does not exist
  as a gate. Scope: `UI/AGENTS.md` § GUI end-to-end.
  **12-18 round 2 re-measured the driving route itself** (direct binary launch, same day): the
  zero-window System Events read did NOT reproduce (`count of windows = 1`, tree resolvable by
  role+path), so treat it as launch-timing shape; what reproduces: the content tree is label-blind
  (static text and buttons carry `missing value` titles — VoiceOver hears "button", nothing else),
  synthetic clicks fire buttons yet never focus the composer (`AXFocused=false` after click; System
  Events `keystroke` inserts nowhere in the app), sidebar rows select only via
  `set value of attribute "AXSelected" of row N`, and a text field's `AXValue` displays without
  reaching the SwiftUI binding (send then no-ops) while chip actions that set the binding do send.
  The one end-to-end turn this session drove went chip → send → `StdTurn reason=eos`; the composer
  still owes a human hand, and the row stays open for the same reason: nothing gates it.
  **12-18 round 3 drove another full turn and closed the label-blind half** (same day): the two
  instrument facts the driving memory carried and this file did not — the app must be **frontmost**
  before synthetic clicks do anything (the click is not the failure, the focus is), and CJK typed via
  `CGEventKeyboardSetUnicodeString` is swallowed by an active CJK input source (drive ASCII or paste;
  CJK is also unsafe inside AppleScript source — pass it to Swift helpers by argv instead). The send
  route that works without focus: a suggestion chip fills the field's binding, then `AXPress` on the
  last button in the field's parent row — send reaches the engine (`StdTurn reason=eos tokens=679`)
  with zero synthetic typing. The label-blind content tree is fixed the same round: the mechanism is
  `.accessibilityLabel` without `.accessibilityElement` — it replaces every leaf text's content with
  the label and emits one element per leaf (pin: a minimal SwiftUI repro with the tile/section/chip
  shapes), so the dashboard announced each tile 2–3× and the system-info badges 6× as "系统信息", the
  composer's four controls all announced "聊天 ocoreai", and the typing indicator announced 3×.
  Re-measured after the fix: one element per tile/badge/nav-row, each composer control with its own
  label, the message bubble readable as a group. **12-18 round 4 convicts round 3's "composer keeps
  owing a human hand" as an artifact of the degraded AX tree, not an app defect:** with a healthy tree
  (`AXWindows` returns a real `AXWindow`), a synthetic click at the field's center DOES focus the
  composer (`AXFocusedUIElement` becomes the `AXTextField`, its `AXFocused=true`) and System Events
  `keystroke` DOES reach the SwiftUI binding (`AXValue` reads back the typed text). The full
  free-text turn then ran headless end to end: type a task naming an artifact + `keystroke return` →
  approval banner with three acts → `AXPress` 「允许本次」 → `exec_command` wrote the file (byte-exact
  contents on disk) → assistant answered `DONE`, engine `reason=eos`. The earlier "synthetic clicks
  never focus / `AXValue` bypasses the binding" reading only held while `AXWindows` was the
  self-proxy shape (row below) — the driver was blind, not the app. A `CGEvent` Return still does not
  fire `onSubmit` (System Events `keystroke return` does) — that instrument fact stands.
- **The app's window can be absent from the Accessibility tree while on screen — VoiceOver and any AX
  driver are blind to it** (UI/). Reproduced 12-18 with three instruments in one session: CGWindowList
  shows the window (name follows the tab, layer 0, alpha 1, real bounds) while `AXUIElementCopyAttributeValue(app,
  "AXWindows")` returns exactly one element of role **AXApplication** whose children include itself
  (a self-referential proxy, recursing to any depth) plus the menu bar — no AXWindow at all — and System
  Events reads `count of windows = 0` on a frontmost, visible process. Distribution measured same day:
  `open`-activated launch → 0 from boot; a direct-binary launch → windows listed normally (fully drivable
  for minutes), then mid-session the tree flipped to the same self-proxy shape; the next direct launch →
  0 from boot. Not launch shape, not tree shape — it flips at runtime, so every AX number this session
  read must carry the window-count probe with it. Consequence: VoiceOver hears nothing, `scripts/e2e-gui-app.sh`'s
  driving half and any future harness intermittently see no window at all. Attribution is open, and the
  first data point cuts against a pure app bug: the same session's minimal two-file SwiftUI repro app —
  no ocoreai code — read out its full tree before 10:30 and showed the identical self-proxy shape in
  every launch after ~11:00, so part of this is the host session's AX state degrading over the morning,
  not (only) this app's configuration. Before pricing any app-side fix (candidates: the activation shape
  around `AppDelegate.applicationDidFinishLaunching`, the hosting-view swap on tab change), re-read the
  shape in a fresh login session: if a fresh session boots clean and only degrades under load, the row
  belongs to the host, not the binary. Whose call: nobody's yet — the three-instrument recipe above is
  the instrument. **12-18 afternoon re-measure strengthens host attribution:** two directly-launched
  instances booted with healthy trees and stayed fully drivable for ~10 min each (15:01: focused the
  composer, drove a complete turn with an on-disk artifact; 16:58: same, tool cards + exec dispatch
  read in the tree), then by ~17:12 a fresh instance read the identical self-proxy shape from boot —
  with the app's own code path unchanged between the healthy and blind launches. The flip clock is the
  host session's, not the binary's; a fresh-login re-read stays the next act before any app-side fix.
  **12-21 adds a second, distinct blind shape — app-side, found and fixed the same round.** The first-run
  screen had a real `AXWindow` whose leaf texts all announced the app name: a bare `.accessibilityLabel`
  on `OcoreaiShellView`'s root without `.accessibilityElement` — the 12-18 round-3 mechanism — had been
  replacing every welcome-screen leaf with "ocoreai" (System Events: 3 buttons/1 static text = window
  chrome only). Fixed with `.accessibilityElement(children: .contain)` on the root; re-measured through
  `scripts/drive-gui.sh`: the screen reads verbatim and `AXPress` fires 「选择其他模型」 (`PRESS_OK`) —
  the first-run flow is now AX-drivable end to end. The CGEvent coordinate clicks that failed on the blind
  screen are not re-tried against the healthy tree (open instrument fact: `drive-gui.sh` still has no
  `click` command, and gates/tooling stay frozen); 12-18's "frontmost is the failure, not the click"
  reading is unconvicted here.
- **A turn that produced nothing now says so, keeps its record, and keeps the feed invariant** (UI/). The
  three dishonesties of the D1 shape (probe 40 LFM3 arm: 8 successful `exec_command` calls, 4119 tokens,
  died on the per-step budget, wire `finish=length tool_calls_echoed=0 answer=''`) are fixed: a turn with
  no text and no budget badge carries the always-visible `TranscriptPart.emptyTurn` word (both
  locale tables, neutral tint — silence is not an error). **12-19: the word rule widened — cards no longer
  count as an answer body.** Measured on the installed copy: a write the user denied ended the turn with the
  `write_file` card as its last part and no answer behind it (session row = card only, no word, no way out);
  a card names an intent, not an outcome, so a card-only closer now gets the word too. The persist gate
  (`ChatState.assistantTurnIsPersistable`: text OR cards OR reasoning OR the word) stores a tool-card-only
  or badge-only turn instead of vanishing it on reload; `fromMessageModel` re-opens a stored empty row with
  the word and a reasoning-only row keeps it after the thinking. The replay-shape verdict this row owed is
  the feed predicate left untouched: an empty-content assistant row never reaches the model feed today and
  `cleanMessages` stays that way — the word lives in parts and contributes nothing to flat text, so the
  feed sees exactly what it saw before. Gates: `EmptyTurnTerminalStateTests` (predicate table, word rule,
  restore arms; red-sampled by reverting the gate). Still open on this lane: no scripted `chat()` harness
  exists, so the live lane owes the owner's own run; and a mid-loop budget death still shows
  `tool_calls_echoed=0` on the wire while the GUI streams the cards.
- **A completed turn could announce itself 「已中断」 and render its answer twice — `EngineHandle.onTermination`
  raised the caller's cancellation token on `.finished` too, and `chat()` never cleared `responseText` on
  the success path. Fixed 12-18** (Engine/, UI/). Measured live: engine log `StdTurn … reason=eos`, transcript
  bubble "answer …[已中断]", plus the answer rendered a second time below its own bubble as a lingering
  streaming preview — the ACP lane's stop-word lie living at the mechanism home. `continuation.onTermination`
  fires on the consumer's normal end-of-iteration too, and the unconditional `cancellation.cancel()` lit the
  GUI's own token at stream end; `chat()`'s finalization reads it as a cancel. Separately, `chat()` cleared
  `responseText` only on the error branch and the UI-initiated `cancelInference()` — never on success — so the
  live preview (`ChatView` keyed on `responseTextDisplay`) kept the finished answer on screen. Fix: the raise
  is decided by the pure `EngineHandle.cancelsCallerToken(on:)` — `.cancelled` only — at both generate routes;
  `chat()`'s common exit clears `responseText` (covers success/cancel/throw), and the two streaming-preview
  container labels got their missing fold. Gate: `EngineHandleTerminationTests` (predicate table + both-site
  wiring scan + common-exit-clear scan; red-sampled on the pre-fix shape, each arm naming its half). Live:
  probe 31 5/0 (abandon stops the work ~1.6 s, `.cancelled` half intact), and a driven GUI turn
  ("Reply with exactly: GHOST-TEST" → `StdTurn reason=eos`) re-read in a healthy AX tree: transcript shows
  exactly one answer bubble, no 「助手正在输入」 residue, no 「已中断」 — pre-fix the same path left 3 texts + 3
  typing copies. Nothing owed.
- **The GUI's persist hop for the truncation marker is read, not gated**. `TruncationPersistenceSQLiteTests`
  pins the store→restore legs against a real file DB; the one line inside `chat()` that hands
  `truncated:` to `addMessage` has no gate, because `chat()` has no scripted-engine test harness (every
  `finishReason` hit in `Tests/` is a wire DTO, not the GUI lane) and GUI driving is not a gate while new
  gates are frozen. It rides the same door as the row above: a scripted `chat()` harness would pin both.
- **`/v1/models` advertises checkpoints the engine can never serve**. Measured 12-15 on the installed app's
  own API (`curl 127.0.0.1:8080/v1/models`, loopback, no env in the launching shell):
  `ready mlx-community/Qwen3.6-35B-A3B-MTP-4bit` and `ready mlx-community/LFM2.5-Embedding-350M-4bit` — the
  drafter-only and embedder rows sit beside the servable ones with no distinction. Not a lie in the field's
  own terms (`state` is load-state — `OpenAIModels.swift` defines it as `loading → ready`, and `unsupported`
  is reserved for a refusal the engine actually gave, `EnginePool.unsupportedLoads`), and the request path is
  honest: a drafter request answers 400 `model_unsupported` naming the cause (measured 12-09, probe 66). It is
  a discovery trap for exactly the external consumers the API exists to serve — openclaw paid an 8-retry
  "overloaded" storm there before the 400-family was classified fatal. Fix shape (needs an owner-sightable
  contract, so it is not taken unilaterally): a **separate** axis on the row sourced from
  `ModelStore.isDrafterOnlyArtifact` / `isEmbedderModel` — e.g. `servable: false` or a `role` enum — leaving
  `state` meaning load-state. A new wire field is a promise to third-party harnesses; that class is
  owner-held, so this row carries the candidate shapes and the instrument line, not a decision.
  Downstream cost measured 12-18: `scripts/probes/_lib.sh`'s default model pick is
  `data.0.id`, so probe 31 ran its control leg against this drafter row and honest-failed
  "long turns do not complete" until re-run with `OCOREAI_PROBE_MODEL`; any `data[0]` consumer
  pays this until the row distinction lands.
- **The inference API is on by default in the shipped app and no face says so**. Since the DMG stopped
  carrying the `appStore` trait, the installed app binds `127.0.0.1:8080` at launch with no setting, no
  status line and no way to switch it off (`grep -n '8080\|Bridge\|HTTP' Sources/ocoreai/UI/Views/SettingsView.swift`
  → nothing; the only UI-side mention of the var is `SettingsStore`'s precedence ladder). A port conflict sets
  `lifecycleState = .degraded` and leaves only a log line (`App.swift` `startHTTPServer`), so a user whose 8080
  is taken by another engine gets a silently absent API. What the next round owes: one Settings line naming the
  resolved host:port, the on/off lever, and honest copy for the busy-port case — the boundary stays as measured
  (loopback bind, `interactive` approval default, CORS/browser write off, rate limits on). New surfaces are
  frozen while the adoption line is flat, so this is a named debt, not a free pass.
- **`/v1/responses` collision ownership was the remaining wire defect — resolved 12-31.** Before
  the fix, a registry-colliding declared name ran in OUR registry (the caller's own sandbox bypassed),
  while a caller-only name hands back per the OpenAI contract. Measured 12-16 round 1 (serve lane, `OCOREAI_APPROVAL_POLICY=auto`, codex-cli
  0.162.1, 35B arm): the seeded fix completed (`git diff` carried the one-line fix,
  `python3 test_discount.py` printed `OK` at exit 0), but the engine executed it server-side
  (`Tool 'exec_command' auto-approved (policy: auto)` ×7; the face's own
  `error_code=tool_results_unpublished` warning names the missing verdict field — measured on the
  **streamed** face too, 12-16 round 2), and codex's session recorded zero `function_call` items —
  because the model had called only collision names. **Round 2 (12-16, three unattended runs:
  installed app :8080×35B, serve :8100×LFM3, serve :8100×35B) refined that and convicted one
  claim.** (a) "The caller never receives a structured call" is not exact: ownership follows the
  collision — caller-only names hand back through the existing seam (`Tool call returned to caller
  (declared here, owned by the client)`; codex's rollout jsonl recorded 3 `function_call` items:
  `list_mcp_resources`, `read_mcp_resource`×2), while the 3 registry-colliding names of codex's
  declared 12 (`exec_command`/`write_stdin`/`view_image`) execute in our registry — codex's own
  `--sandbox workspace-write` bypassed by a name collision. That is the contract gap's precise
  shape. (b) "Waits on a GUI approval dialog" is **convicted**: every wire face marks its dispatch
  headless (`ResponsesHandler.swift`'s own comment: "fail closed rather than park on the broker";
  `ChatHandler`/`AnthropicMessagesHandler` likewise), so the shipped `interactive` default
  fail-closes a wire caller's destructive call and surfaces the reason to the model for recovery —
  measured: `Tool 'exec_command' requires approval but caller is headless — denying fail-closed` ×2
  + `Tool call failed — surfacing to model for recovery: denied(reason: "denied: interactive
  approval is not available on this (headless) channel")`; the turn then completes at `eos`, the
  model narrates the restriction honestly, the fixture stayed seeded across all three runs, codex
  exits 0. A parked dispatch cannot produce a completed turn — the completion shape itself
  convicts the park claim; the banner belongs to the GUI lane (headless=false), which a wire caller
  never reaches. Unattended green still needs the operator-configured `approvalPolicy: auto` (the
  effect-level advice stands; its stated mechanism was wrong). (c) The LFM3 arm fails differently to
  the same place: it hallucinates `read_file` (a registry tool codex never declared → rejected by
  name `undeclared_tool`, the upstream #812 shape working) and the handed-back `request_user_input`
  meets codex exec mode's own wall (`request_user_input is unavailable in Default mode`) → a
  confused "still waiting for your response" turn. Whose call: the owner's — for a colliding name,
  one of three: execute-on-collision (today; the caller's sandbox bypassed), hand back like a
  caller-only name (the existing seam; the pure OpenAI shape), or refuse the collision by name.
  Either way the verdict field (`tool_results_unpublished`) is a wire promise. Instrument: the
  runbook's codex wedge recipe + the rollout jsonl read.
  **Resolved 12-31:** external wire declarations use `callerOwnsDeclaredTools`; native
  `DirectInferenceClient` keeps the registry-owned default. The fixed-seed 35B A/B convicted the old
  arm (`calls=0 outputs=0 server_tools=2 unpublished=1`) and proved hand-back (`calls=2 outputs=2
  paired=2 token_outputs=1 server_tools=0 unpublished=0`). The scoped implementation then passed
  formal probe 64 with the same round-trip shape and `10 passed, 0 failed, 6 measured, 0 known-open`.
  Artifact success alone is still not accepted as wire proof. Chat and Anthropic share the wiring
  and are now covered by probe 67: its real-checkpoint run produced caller-facing calls on both
  faces, with `routes=2 server_tools=0 unpublished=0` and `7 passed, 0 failed`.
- **The on-disk embedder cannot load at all — yet every wire turn still indexes it, and
  `/v1/embeddings` answers the retry-baiting 503**. Measured 12-16 (two wedge runs + a direct
  curl): both embedder checkpoints on disk fail against the pin's `LFM2BidirectionalModel` —
  `LFM2.5-Embedding-350M-4bit` (snapshot 3ba909f5…, dir mtime Nov 21, so not recent churn) misses
  `embed_tokens.weight`/`embedding_norm.weight`/`operator_norm.weight`/`layers.*` keys; `-bf16`
  (snapshot 14f29539…) fails the same class. Two surfaces trip on it: the post-turn `SemanticSearch`
  per-message indexing (wired unconditionally at `App.swift:361` — every wire turn logs the failure)
  and the wire face itself. The log names the permanent cause (`Embedding unavailable: All embedding
  model candidates failed to load`; breaker: `load attempts throttled, retry in 228s`) while the wire
  answers `503 "Engine unavailable" / overloaded_error` — the retry-storm shape that cost openclaw 8
  retries on 12-09 (the `OpenAIModels.swift:2539` comment names that incident) — and `/v1/models`
  keeps listing both ids `ready` (disk scan). Last live green: probe 51 (11-05, "cached canonical
  embedder"), which predates the Nov 21 dir. Whose call: the error-taxonomy half (a permanent load
  failure must not wear the retryable overloaded shape) is a wire promise — owner's; the weights
  half is a dedicated read (on-disk revision vs pin expectation: one safetensors-index grep + the
  HF revision history). Registered, not fixed. Instrument: live `/v1/embeddings` + the server log's
  key names.
  **12-18 weights-half read — the "missing keys" mechanism is convicted; the weights are whole and
  the failure is resolution, not weights.** The 12-16 read cited HF snapshot `3ba909f5…`, which is
  metadata-only: six config/tokenizer symlinks, zero weight files (every blob ≤ 4.7 MB) — a key grep
  of it misses every key by construction. The whole weights sit in the ModelScope store copy
  (`~/.ocoreai/models/mlx-community/LFM2.5-Embedding-350M-4bit/model.safetensors`, 199 MB): a
  complete consistent LFM2-bidirectional set — 334 tensors, `model.`-prefixed (which the pin's
  `LFM2Bidirectional.sanitize` normalizes), 16 blocks × {`operator_norm`, `feed_forward` w1/w2/w3,
  `ffn_norm`} + conv×10 / self_attn×6 + `embed_tokens` + `embedding_norm`. So "fetch different
  weights" is dead as a next step. The divergence (metadata-only snapshot trusted `ready`, the
  store copy invisible to the loader) is exactly what `EmbeddingService.isLocallyCached` records
  "Measured 12-17", and the one resolver is `MLXModelLoader.readyWeightsDir`.
  **Live-verified 12-18 — the gap closes: the embedder loads and infers under the one resolver.**
  Release binary at HEAD `ef758664` (built 12-17 06:40, after the resolver comment), headless `serve`
  on a free :8100 (the unrelated :8080 listener untouched): the resolver located the store copy
  (`Embedding weights resolved from the model store (no network)` — no download), the model loaded
  (`Embedding model loaded: id("mlx-community/LFM2.5-Embedding-350M-4bit", revision: "main")`,
  `embeddingDim=1024`), and inference is real not cached: 1024-dim valid floats, cosine 0.018 between
  unrelated inputs, the model loaded exactly once and reused. The "cannot load at all" premise is
  resolved on the current binary; the 12-16 failure was the pre-fix resolver. **Still unverified:**
  the per-turn `SemanticSearch` indexing path and the installed app (v0.1.19, which predates the fix)
  — this read exercised the `/v1/embeddings` wire path only. The error-taxonomy half (a permanent load
  failure must not wear the retryable 503) stays the owner's, now latent.
  **12-22 measured — the indexing half closes; the same log names the next fact, and it is not weights.**
  The row's "still unverified" half was the per-turn `SemanticSearch` path. Current debug binary, headless
  `serve` + one streamed chat turn: the log carries `Embedding weights resolved from the model store (no
  network)` and `Embedding model loaded: … embeddingDim=1024`, with no load failure and no breaker line —
  the post-turn indexing no longer trips the 12-16 shape. The same log also carries **two** `resolved` lines
  and **two** `loaded` lines for that one turn (`grep -c 'Embedding model loaded'` → 2). The mechanism is
  readable, not inferred: `SemanticSearch.embedMessage` spawns one `Task` per message, and
  `EmbeddingService` — an actor — opens `ensureContainer()` with `if let container { return container }`,
  so every task that enters before the first `await loadContainer` resumes passes the guard and loads; the
  last assignment drops the earlier containers. Mode: duplicate concurrent load on the cold post-turn path.
  Likelihood: one occurrence, the first cold turn measured here — not counted across boots. Cost: a second
  ~350M container resident until the first is released, and the load work paid per message. **Not fixed
  here, and the reason is the gate, not the effort**: proving a coalescing latch needs two concurrent
  `ensureContainer()` calls against a real embedder load, and no scripted-embedder seam or live-load seat
  exists — an ungated loader change is a claim, not a fix (invariant 1). Whose call: engine, next round
  that can seat the load. Instrument: `serve` + one turn, then the two `grep -c` counts above.
  **Closed 12-23 — the seat was built, and it needs no weights.** The blocker named above was
  "no scripted-embedder seam": `EmbeddingService.loadAttemptOverride` replaces one whole load
  *attempt*, which is the smallest thing a test can substitute and still observe, because
  `EmbedderModelContainer` cannot be constructed without real tensors. `EmbeddingLoadCoalescingTests`
  races 20 callers at one in-flight attempt and was red-sampled by removing the latch (20 callers →
  20 attempts, every answer `"attempt 20"`). The live count moved 5 → 1 on the same request. What is
  **not** closed is the caller's fan-out; see the 12-23 batch below.
- **Prefix questions ruled by the field's shipped shape**. Sglang keys identity in, so a cross-
  conversation share misses, never collides (`hicache_key_scheme.py:34`), and no serving tree refuses
  a changed instruction. Vllm logs and degrades to a standard completion (`message_assembly.py:99`).

- **A turn's tool surface costs 19 points; one knob is gated, the surface is not.** Measured on
  `gemma-4-e2b-it-4bit`: 6 tools against all 40 ⇒ **−18.8 pp, McNemar exact p < 0.0001**. Read it as *what a
  turn is handed*, not "fewer tools everywhere" (two exec faces improved full-surface, every edit/fix face
  collapsed); per-arm rows, the noise floor and the recipe: `scripts/eval/README.md` § the repeat recipe. The
  open half is a product call: the wire is caller-scoped (`Tools/ToolRegistry.swift:135`, no `tools[]`
  declared ⇒ no tools), while the app hands the whole registry over every turn
  (`UI/ViewModels/ChatViewModel.swift` `toToolDefs()`: 40 declarations, 25,092 B, to a 4-bit checkpoint); no comparator
  does that (cites: `comparator-repos.md`). Wiring read 11-19: `ToolSurfaceCuration.apply` has one caller, the GUI view
  model, and the board drives the wire lane (`GET /v1/tools`), never `SettingsStore`. A paired board verdict on the
  flag is structurally unreachable, so the flip waits on the owner accepting the wire-lane arms (same checkpoint, same
  six names) as evidence, or on the GUI-driving harness the repo does not have (§ "GUI e2e proves the window, not the
  driving"). The field's answer, read 11-04, is not a smarter shortlist but a
  surface that is **reachable rather than resident**, and three trees reached for it independently. That next
  unit landed 11-25 behind `settings.toolSurface.reachable.enabled` (default OFF): `tool_search` registers at
  boot only while the flag was on (the `update_plan` route), `ToolSurfaceDiscovery` keys the discovered set by
  the dispatch's conversation key (GUI: `inferenceSessionId`; ACP: its session id), and both registry-building
  seams compose core ∪ search ∪ discovered through `ToolSurfaceCuration.apply(reachable:discovered:)`, so a
  hit declares itself on the next turn; an off build differs by exactly the absent tool name
  (`ToolSearchWiringTests`, incl. the scan of one flag seat per lane). The rank's byte-determinism promise was
  funded the same day: its query dedup iterated a per-instance-salted `Set`, so scores drifted in the last
  bits between identical calls (the committed equality assertion read 3/5 red); dedup now runs in
  first-occurrence order. What the flag still does not do: inject the deferred tools' `compactListing` into
  any prompt (that text is an agent-facing behaviour verdict the board arm owns). **Default flipped ON
  12-12** with three prices in hand: 40-resident −18.8 pp (p<0.0001, gemma), core+`tool_search` vs the
  6-tool arm paired **p=0.79** (LFM3 k=3, same binary `1796995499`, roots `/tmp/board-lfm3-1212-base6b`
  vs `-tools7`; cost color: tokens/success 4857 vs 4262 run-1 — the `tool_search` rent), and reachable
  ⊇ core with a route to the rest; owner delegated the call 12-12. The base re-run read 39/35/34 against
  the morning's 37/37/37 at byte-identical conditions: window SD, not drift (`stability is a property of
  n`, again). Still open here: the `compactListing` injection arm, the per-turn shortlist (whose score,
  who pays a wrong pick), and the composer half. Three trees reached for it independently: hermes
  ships 142 skills in `optional-skills/` that "are not copied to `~/.hermes/skills/` during setup" and are
  installed by a `hermes skills install` verb
  (`../references/hermes-agent/optional-skills/DESCRIPTION.md`; row: `comparator-repos.md`),
  goose's emulator asks for one schema at a time (`tool_emulation.rs:62`), `pi` ranks deferred tools with BM25
  and keeps them offered across compaction. Three trees, one shape, which changes the owner question from
  "what shortlist" to "what is installed, and who pays for the fetch". Wants a per-turn shortlist (whose
  score, who pays a wrong pick) plus the composer half. **Fetch cost, measured 11-24 against a live
  `GET /v1/tools`** (the 25 092 B figure above is the rendered GUI surface; the wire document is 24 130 B):
  40 declarations = 23 997 B, the measured 6-tool arm = 4 302 B, the 34 deferred tools as
  `name: description` = 9 060 B; all 40 compacted that way would be 10 380 B, 43.3 % of full (the shape
  read at goose's `tool_parsing.rs:4`). The
  pure half of the mechanism landed 11-24 dark: `ToolSurfaceReachability` (tokenizer, BM25 rank with a
  name-ascending tie-break, `residentSurface` = core ∪ discovered, `compactListing`) with
  `ToolSurfaceReachabilityTests` (8, exact ranks) — landed with zero call sites, so it changed no turn;
  the `tool_search` entry, its opt-in flag and the per-session discovered set joined them 11-25; the
  board arm priced it against the two resident arms 12-12 (p=0.79 vs the 6; see the flip record above)
  and the default is ON. The wiring decision was
  measured, not picked: 11-24 against a live scripted-lane serve, a call for a name the request never
  declared still comes back on the wire (the lane hands calls to the caller, so declaration is the
  contract there), and on a native lane a real model cannot emit what its template never carried. So a
  hit must become a **declaration** on the next turn (pi's load), and because `ToolEntry.handler` takes
  only its argument string, the discovered set belongs to the lane that builds the defs (GUI:
  `inferenceSessionId`; ACP: its own session id), not to the tool. The pattern to extend is the knob already gated: render the checkpoint's template
  with a sentinel at load, record it (`ReasoningEffortLedger`), publish on `/v1/models`, refuse a demanded
  word 400 naming the knob and both exits. Codex's `code_mode_warning.rs:6-24` shape, fail-open pinned.
  `ReasoningEffortHonestyTests` + probe 38. Refusal half built 11-21 behind `settings.toolsSurface.enforce`
  (default OFF), asked from all three declaring lanes (both `/v1/chat/completions` routes and `/v1/messages`,
  the face whose turns feed the same ledger) at one home: a declaring request against a model this server
  measured `prose_only` gets the 400 naming both exits; the flag flip and the shortlist question above stay
  the owner's (`ToolSurfaceHonestyTests`).
- **Weight-free probes exist; only three hold a CI seat, and no checkpoint tier does.** The scripted lane
  holds 37 (wire contract), 38 §1 (a refusal) and 39 §1/§1b (the skill's markers); §2 of 38/39/40 needs
  weights, so on a runner it takes its skip branch.
  Owner call: which tier the scripted lane may run in, and whether a nightly takes the checkpoint tiers.

- **The chain ceiling, now that the drop speaks** (Skills/, docs/). The disclosure half closed
  10-28 (`closed-items-log.md`); the gate that printed `deepest-chain=N/CAP` retired 11-16 and the cap
  now reports itself at runtime, `WorkspaceContext` names every cut. Open: (a) whether injection should be **gated by
  capacity**. Owner call; (b) the disclosure's own **behaviour verdict** (telling a 2B model its
  instructions were cut may itself cost points; the board has not priced that arm); (c) no UI surface
  reports it yet. The next rule written into `Sources/ocoreai/Engine/AGENTS.md` truncates its own tail
  unless something else leaves: settled by a trim, not a raise, with § *Known defect* and the lane map
  as the candidates.
- **The corpus's cost is injection, and the curve is one checkpoint wide.** Four arms, 39 tasks,
  `gemma-4-e2b-it-4bit`, k=3 (all four rows: 10-27(25)): presence is free (absent vs present-but-uninjected,
  p = 0.51), injection is what is paid for (2,442 B: 24.00 → **19.00**, p = 0.0003), and volume beyond that
  is not resolvable at this n. Unanswered, in spending order: does capacity buy context tolerance (needs a
  default-model knob, `EngineConfig.defaultModelId` is hard-defaulted, no `OCOREAI_*` override), and does a
  short per-turn corpus beat a long one on the faces that collapsed? Owner call either way. Gate injection
  by capacity, or move the doc behind the base prompt (`MessageBuilder`). The direction this curve widens
  toward is measured (11-03, the model axis: `comparator-repos.md`. Hybrid-GDN + native-MTP + 256K; the
  prerequisite is an owner download decision, not gate work).

- **The gate layer is frozen; the tag moved** — closed; full record in `closed-items-log.md` (12-11 slimming).
- **The release job holds the publish credential while it runs repository code** (CI/),
  `.github/workflows/ci.yml:402` carries `contents: write` and builds inside that job (`:412` the
  MetalToolchain step, `:426` `build-dmg.sh`), so a compromised dependency in the build holds the
  artefact-upload right in the same step. The dry-run half is paid (`package.yml` builds the same DMG under
  `contents: read`); the rest is the split itself: opencode's shape (`../references/opencode/.github/workflows/release-dry-run.yml:4-9`) runs
  build jobs with no secrets and no `id-token` and publishes from a `release` environment over artefacts.
  Deliberately untouched before a first release lands: it is the one path a rehearsal cannot run.
  Owner call (who/what may publish).
- **A caller's one-token `stop` can starve a constrained turn** (Engine/, Handlers/). Naming a stop id
  takes it out of xgrammar's alphabet (`TokenizerInfo.swift`, at the create call), so a `stop` the schema
  needs empties the mask where it was needed and `nextTokenBitmask()` reads empty as finished: truncated
  JSON, no error, CoreAI lane only. Measured at the C layer (11-02(104)), Swift face read not run.
  Owner call: refuse such a `stop` at `ConstrainedDecodingStrategy.createSession`, or say so on the wire.

- **A cold first run is 794 s of download, at hub speed** (packaging/, Config/). Bytes, rate, the paired
  `curl` and the cache-path correction have one home: diary 11-01(97), re-measured by 11-01(101). The
  surviving verdict: the hub path is the limit, so no harness change reaches the 5-min budget with a
  3.58 GB default, and nothing is notarised, so Gatekeeper and the cask stay outside every figure.
  Owner: notarisation + the first-run checkpoint — ruled 12-03 (§ Batch rulings: notarise the next
  release, move the default first-run checkpoint toward the eval baseline); the row stays for its evidence.
- **The request that triggers a load waits out the whole load** (Engine/, Config/, UI/). A waiter is
  released at 120 s with `AppError.modelLoading` while the *owning* request waits out the ~13 min fetch
  (diary 11-01(99), re-measured (101)). Closed since: the measurement crosses the wire (11-02(107),
  `loadProgress` on the one `loading` row, the same keys in the 503; `ModelLoadProgressHonestyTests`,
  `EnginePoolLoadingGateTests`), and the GUI renders a wait with a route instead of "Generation failed"
  (11-03(12), `ChatState.failureFace`, `ChatFailureFaceTests`). Open: a pool-owned load task, so the
  caller that triggered a load gets the same bounded pollable answer as every other caller. Two owner calls
  beside it. The 503's `Retry-After` half landed 12-08 (`8be48e57`): the header carries the body's own measured
  `seconds_remaining_estimate`, and is absent where no estimate exists — a poll cadence is policy, and the file
  omits rather than guesses (gate `AppErrorModelLoadingTests.measuredEstimateRidesRetryAfter`, red-sampled).
  Still open: the pool-owned load task, and whether a human caller should be held or refused at all.
  **12-09 re-measure sharpening what the task would buy.** A local cold load is cheap: 19 GB
  `Qwen3.6-35B-A3B-4bit` from disk served a first request in ~3 s (mmap/Metal lazy allocation), so the
  inline trigger wait only bites the FETCH lane, not on-disk models. And a cancelled fetch converges:
  the downloader's catch keeps temps on every exit path ("Cancellation included.") with Range/If-Range
  resume, so a harness-timeout retry continues the bytes instead of livelocking. What stays unpolled:
  a multi-minute fetch for an explicitly requested uncached model answers the TRIGGERING caller with a
  hang while every other caller gets 503 + progress + Retry-After. The ruled pool-owned load task
  waits honestly on that shape.
- **The Models page now shows every wait; an engine-started one has no Stop yet** (UI/, Engine/). The
  render keys on `ModelWaitFace` ∥ the pool's own `state:"loading"` (`ModelWaitFaceHonestyTests`,
  CHANGELOG 11-05), and only the transfer lane may open/close a progress row, so a waiter's 120 s poll-out can no
  longer evict the live row the wire's `loadProgress` reads. The row's duplicate-fetch premise is closed
  by reading, not measured: `prewarmDefaultModel` holds the pool's `loadingModels` slot (`beginLoad`) and
  both download paths lease `DownloadSemaphore` per repo id, no second 794 s fetch is reachable through
  either seam. Open: the prewarm task has no cancel affordance anywhere, so its ring renders without a
  Stop (honest, but a wait the user can only watch); the pixels half stays unverifiable on this host
  (`screencapture` refused. § UI guide); owner call: a pool-owned cancel route for prewarm.
- **The audit infers a write, it never reads the workspace** (Models/, Tools/). The process-wide
  key closed 11-10: the wire handlers mint a turn key, the engine threads it to the chokepoint, and
  `since(_:turnToken:)` credits only that turn's dispatches (`ClaimVsAuditTurnKeyTests` pins the
  filter, the equality direction, and the wiring scan). What the key does not fake: a shell success
  is still `.unobserved`, an unknown MCP tool still counts as a writer. No lane is left unkeyed:
  the FM proxies forward the key (compile-verified here and on the SDK-27 legs; the runtime half
  waits the macOS-27 window, where `PlatformPremise` springs the suites), and the CoreAI/ANE
  engines hold no `ToolRegistry` reference at all. They never dispatch in-process, nothing to key.
  Wanted: turn-scoped effect off the filesystem (codex, per turn:
  `../references/codex/codex-rs/core/src/turn_diff_tracker.rs:46`).
- **A demanded tool call is reported, not forced** (Engine/, Handlers/). The unmet demand now rides in
  the result at all four sites; the engine still answers `required` with zero tokens, where sglang
  constrains it to a call
  (`../references/sglang/python/sglang/srt/entrypoints/openai/serving_chat.py:1937-1945`); qwen-code's
  exact-id face (`71119c6`, cell in `comparator-repos.md`) is the third.
- **A measured gallery is the one adoption surface we can win outright** (README/, Handlers/). The leaders
  advertise model support as adjectives while `/v1/models` already publishes per-checkpoint measured verdicts
  (`vlm`, `max_model_len`, `toolCallDelivery`, `reasoningEffort`, `videoInput`) and `scripts/eval/` scores a
  task board (count: `_eval.py count`, never re-typed here). The artefact landed 11-19: the README carries a
  gallery section, `scripts/gen-model-gallery.sh` is its refresh command (it copies one `GET /v1/models`
  verbatim and refuses an unmeasured server, so a row the server never measured cannot be written), and
  `ModelGallerySyncTests` gates the committed pair (README block vs `models.json`, cell-for-cell, verdict
  words bound to the ledger sources, placeholder-or-consistent never half, comparator witnessed against
  synthetic drift). Owed: the rows themselves. A refresh run against a server that has measured checkpoints
  (this host has no resident measured set and no server on 8080 as of 11-19), which is an owner act beside
  publishing, since publishing a catalog is promising it stays true.

- **`/v1/models` publishes the window the wall honors. Adjudicated and shipped 11-30** (Handlers/, Router/).
  The measured pair this closes (11-28, live): `PATCH {"max_context_window":4096}` → 200 with the sampling face
  echoing `max_context_window: 4096`, while the inventory kept publishing `max_model_len: 131072`; the same server
  refused a 15 077-token turn with `400 context_window_exhausted`, `cap: 4096`. The refusal was the honest half
  (`post_tokens`, `cap`, branchable `error_code`, resolver gated by `ContextWindowPolicyTests`); the inventory was
  filled from the weights config and never consulted `EnginePool.effectiveContextWindow`, so a harness budgeting
  off the field every harness budget-reads over-filled by design and paid a 400 to learn the cap.
  Ruled 11-30 (the owner ruling this row waited on): `max_model_len` publishes the EFFECTIVE window, filled from the
  one resolver the wall, the direct client and the GUI already read, and provenance rides beside it as
  `max_model_len_basis` ∈ {`requested`, `model_defined`} (`ContextWindowSource.wireWord`), absent exactly with the
  number. This is not a silent narrowing of a published field — it is what the references' dialect already means by
  the key: vllm fills the model card from `model_config.max_model_len`, the CONFIGURED serving limit, not the
  checkpoint's declared one (`vllm/vllm/entrypoints/openai/models/serving.py:64-66`, content-read 11-30), and our
  own published skill already described the field as "the ceiling you must fit prompts under"
  (`skills/ocoreai/references/agent-loop.md`) — the old wire was the field contradicting both. The `{effective,
  source}`-object option was rejected as a second spelling of one number; the declared value stays readable where
  it was earned (the checkpoint's own config, the GUI Params sheet's provenance label). Embedder row: its constant
  is the canonical embedder's declared window and the embed lane never reads the sampling override table
  (0 references to it in `MLXBridge.swift`), so its basis is honestly `model_defined` and a re-cap can never
  legitimately stand behind it. Gates: probe 03's new section, live 11-30 (PATCH 4096 → row reads
  `max_model_len=4096 max_model_len_basis=requested`; DELETE → row back to `131072 model_defined`; the reset leg
  doubles as cleanup and refuses to leave a model capped), `ModelsWireShapeTests` (basis key, number-and-provenance
  appear together, the `wireWord` mapping, and the reflection floor catching the new property). Full probe 03:
  41 passed / 0 failed. Out of the box nothing changes for a client (no override ⇒ `model_defined`); the moved
  meaning bites only on operator-configured servers, which is where a shared harness points.

- **`usage` told a harness how many tokens; it now also tells how long. Adjudicated and shipped 11-30** (Models/, Handlers/).
  The measured reason (11-29, against the OpenAI-compatible server this host runs an agent harness through — oMLX on
  `127.0.0.1:8000`, host facts not a model claim): one 1 390-token prompt prefilled cold at **734 tok/s, TTFT 1.89 s**;
  the identical prompt re-fired read `cached_tokens: 1385` with **TTFT 0.14 s** — a 13× spread on the same bytes,
  decided by whether the prefix cache hit. The cost of the blindness was measured too: **42 permission-classifier
  timeouts in one agent transcript**, the densest six inside 44 minutes, one co-timestamped to the second with a
  `cache_creation_input_tokens: 21487` record. (Unread: the harness's deadline value, so the ~20 000-token side request
  is arithmetic on a measured rate, not a read threshold; single-server queueing stays inference — this server is not
  a concurrent-serving baseline, owner's standing ruling.) The comparators were content-read, not counted — vllm keeps
  a request-scoped `time_to_first_token_ms` beside `usage` as a top-level `metrics`, streaming variants riding the
  final usage chunk, every field omitted when its timestamp is absent
  (`entrypoints/openai/completion/serving.py:651-681`, `generate/base/serving.py:64-97`, `generate/base/protocol.py:137-145`,
  re-read at site 11-30); Rapid-MLX serializes `time_to_first_token_ms` + `mean_itl_ms` beside execution provenance
  (`apps/rapid-mac/Sources/Rapid/Chat/GenerationMetrics.swift:48-54`, re-read 11-30). Prevalence is not the argument
  (`comparator-repos.md` § How to use 5); the shape was taken because a local-server harness reads one dialect.
  Shipped (owner ruling 11-30; a wire field is a promise about measurement): a `metrics` object **beside** `usage`,
  not inside it — `time_to_first_token_ms` (stream lane only) + `turn_duration_ms` (start → end of generation,
  including the server's own tool loop: the wall the caller budgets a deadline against, which is not vllm's
  first→last `generation_time_ms`, so that name is not borrowed). Omit, never estimate (the `prompt_tokens_details`
  rule): the non-stream lane never observes the first-token instant and never carries the field; the stream lane
  carries the timings on the usage chunk and nowhere else (vllm's carrier), and a content-bearing stream that omits
  `time_to_first_token_ms` is a gate red, never a `0`. Milliseconds ship on the 0.1 grid. It ships **unflagged**,
  diverging from vllm's default-off `enable_per_request_metrics` (`serving.py:148`) on purpose: the consumers are
  external harnesses that cannot set server knobs, and a default-off field has no consumer today. One measurement,
  two readers: the streamed turn's histogram sample and its wire field are the same computation (scanned). The OpenAI
  chat face is the whole face: `/v1/messages` stays untouched by ruling (Anthropic's `usage` is token counts; a timing
  home there would be a second dialect of one number), `/v1/completions` has no measured consumer. The
  pre-flight-rate-on-`/v1/capabilities` rung (the only 11-29 option that would have let the harness *avoid* the call)
  is not shipped and unpriced: a rate published without the cache state behind it is the aggregate-gauge error at a
  new address. Gates: `TurnTimingMetricsTests` (6: exact key names, nil → key-absent on both response shells, the
  rounding grid, and a hit-counted scan of `ChatHandler` — a second wall-clock measurement site gives one turn two
  numbers and goes red) and probe 01 §G, live 11-30 (non-stream `turn_duration_ms 1271.2` with no first-token field;
  streamed usage chunk `time_to_first_token_ms=438 turn_duration_ms=579.1`; full probe 27 passed / 0 failed). §G's
  first live run convicted its own instrument and was fixed same round: it re-fired §E's already-answered history,
  the edited-history shape, and double-booked the model-shared `reuseRefusals` that §B/§F read — the arm now rides
  its own append-only session.

- **Codex-class harnesses cannot reach us at all — the Responses face** — closed; full record in `closed-items-log.md` (12-11 slimming).
- **`/v1/embeddings` had no probe seat; its declared fields have one now** (Handlers/, Engine/),
  measured 11-05 against the cached canonical embedder with real weights, on a live server. What is sound:
  1024-dim, l2 norm 1.000183 (the pooler normalizes before its layer norm, so exactly-1 was never the
  promise), `usage.prompt_tokens` are the embedder tokenizer's own counts (3 for "hello world", 1 202
  for a sentence repeated 120 times, and the batch total is their sum), batch `index`es and the summed
  `usage` are exact, and the three refusals
  name themselves (empty array, empty string, token-id array). What is open, none of it observed as an
  incident: ① **closed 11-22, owner opened the queue**: the named model is now consulted before
  anything runs. A name this server does not serve as an embedder gets an actionable 400 naming
  what does serve (`EmbeddingService.embedRefusal`, the mirror of `generationRefusal` at the
  generation faces; absent `model` stays consent). A caller that persisted vectors by
  request-name could no longer mix two spaces blind. Gates: `EmbedderRefusalHomeTests.embedFaceMirror`,
  `embedFaceRefusesBeforeTheGuard` (boots without an embedder, so the 400 proves precedence),
  probe 51 §2's new arm with the refusals floor raised to 4.
  ② **closed for the two fields 11-06 named, open for the third face**: `encoding_format` is honored
  and `dimensions` is refused by name (`embeddingsWireEncoding`; gates `EmbeddingsWireTests` + probe
  51), with the base64 string riding `embedding`. The fetched spec says `Embedding.embedding` is
  `anyOf: [array<float>, string(base64)]` (`openai/openai-openapi` ~:51627, read through
  `api.github.com` because platform.openai.com is unreachable from this host) and all four comparators
  that implement the parameter agree (ollama `openai/openai.go:533-549`, vllm
  `pooling/embed/protocol.py:206-209` + its own example, sglang `serving_embedding.py:270-279`,
  Rapid-MLX `routes/embeddings.py:323-336`); `b64_json` exists in that spec only on images. What stays
  open: an *unknown* top-level field is still accepted where OpenAI answers "Unsupported parameter",
  sglang's own `EmbeddingRequest` ignores extras too, so the yardstick itself diverges from the spec
  here and root § Upstream's "spec, their implementation, real requests, observed behaviour" has no
  majority to read off. ③ batch composition moves a vector: the identical string
  reads max-component-diff 1.7e-3 (cos 0.99987) beside a 3-short batch and 1.5e-3 (cos 0.99990) beside
  a 1 202-token sibling. The deviation does not grow with pad length, so it is reduction order in the padded
  batched 4-bit matmul, not pooling over pads; negligible for ranking, named because the query path
  embeds alone while the index embeds in batches. ④ `/v1/stats` got its seat on 11-05 in probe 37 §10;
  `/ready` followed 11-11 in §11. Idle predicate, current stamp, `loadedModels` parity, all weight-free.
  Its busy face has no scripted-lane seat *by construction*: the lane resolves turns with nothing
  resident (`EnginePool.swift:519-523`; 10 concurrent streamed turns read zero busy across 300 polls),
  so that witness waits on the tier question below. Probe 51's §1-§2 run weight-free (a scripted boot answers them at the request boundary); only
  its §3 needs the embedder's weights, so that leg waits on the tier question below and prints that it
  skipped when they are absent.

- **P18 was priced against the wrong enemy** (docs/). Its sibling `OCOREAI_AGENTS_MAX_AREA`, the retired
  contract script's per-guide cap, left with the bespoke docs gates 11-16; its surviving question is the
  'No byte cap reaches the two largest docs' row. P18 keeps docs
  English by default with exactly one Chinese file (the owner's rule, and why this tree has no translation
  drift), but opencode ships 22 README locales (`../references/opencode/README.md:17-32`) and hermes-agent 3
  badge-linked, so the rule is a priced cap on a distribution channel, not a neutrality: deepseek-harness
  pairs each heading's en/zh block by hash in `README.i18n.yaml` so drift is machine-visible. Recorded so the
  owner prices it deliberately.

- **Seven prose cites into the file the 11-03 pin window rewrote were not all re-measured** (Engine/),
  the bump `128f49f1d → b8d4935ab` changed mlx-swift-lm's `MLXFoundationModels/MLXLanguageModel.swift`,
  and three cites into it (`EnginePool.swift` :313 / :558 / :667) had drifted *before* the bump too: the
  referents are :37 (the doc example), :307 (the `[.guidedGeneration]` default) and :675 (the `.vision`
  gate). Those three now read `anchor:mlx-swift-lm` markers in `docs/agent/engine-line-cites.md`;
  the anchor gate that owned them retired 11-16 (last full pass: checked 80, drift 0). Sampled the rest rather than trusting them:
  `MLXBridge.swift:188` still resolves exactly (`:130` is the `configureGPUCacheOnce` it names), while
  `EngineInferenceSupport.swift:305` points at `:1427-1431` for a soft-nudge recipe and those lines are
  `runSchemaGeneration`. The sentence and the line disagree today, and no gate reads either. Settled
  11-11: OpenAIModels/PromptTokenAccountingTests re-measured and de-numbered (two cited ranges were
  inverted outright), and `EngineInferenceSupport.swift`'s six sites re-read. Two claims convicted:
  its quoted recovery phrase is gone upstream, and the sha that "landed" the contract is not an
  ancestor of the pin (merge-base exit 1; object present), so provenance shas left the prose and the
  live contract is the Throw-before-dispatch its anchor pins; four new anchors own every surviving
  number. Both `EngineInference.swift` sites were adjudicated against HEAD: claims TRUE, pointers
  stale; the de-numbering is mechanical, waiting on the file's live copy, not on knowledge.

- **Upstream already ships a scripted engine; ours has to be re-judged when the planned half lands**
  (Engine/), `MLXScriptedLM` is a published product at the pin, and its scripted tokenizer implements
  upstream's own `Tokenizer` protocol
  <!-- anchor:mlx-swift-lm Libraries/MLXScriptedLM/Tokenizer/ScriptedTokenizer.swift public struct ScriptedTokenizer -->
  while its library README still lists tool calls and reasoning in transcripts as *Planned*
  <!-- anchor:mlx-swift-lm Libraries/MLXScriptedLM/README.md Planned -->
. Exactly the half `Engine/ScriptedInference.swift` exists to decide at k=1, so today's lane is no
  duplicate of delivered upstream capability. Re-open: upstream shipping transcript tool calls; check the
  pin diff on that library at the next bump.

- **No weight-free witness for MTP drafter mixing** (Engine/). The drafter belongs to one model now
  (`Engine/LoadedModel.swift:112`, read at `Engine/EngineInference.swift:3452`); until 10-29(55) it sat
  unkeyed in the pool, so a refused family could route on another family's drafter. Keying is
  compile-enforced; the wire proof wants two checkpoints live. Owner call.

- **Whether to clamp an inherited context window to what this machine can hold** (Engine/, Scheduler/). Declaring
  a 131 072-token model arms compaction and the 400 wall at that size; `Scheduler/` budgets admissions in MB and
  never sizes the window, so no memory-based clamp exists today. The resolution is human-visible and adjustable
  (Params sheet, watermark); the sizing policy on top is the open half. That number is deliberately not invented
  in `ContextWindowPolicy`. Owner call (reserved in CHANGELOG 10-12, 有效上下文窗口; moved out of the file header
  into this ledger 11-30).

- **Memory read is now consented, not ambient. Adjudicated and shipped 11-30** — closed; full record in `closed-items-log.md` (12-11 slimming).
- **Loaded-host reds rotate cast; wall-clock is one class, the anchor another** — closed; full record in `closed-items-log.md` (12-11 slimming).
- **The 11-02 compat sweep left one owner call and one seatless surface; its dated debt is paid**
  (Middleware/, Router/, Security/). The swept axes landed (spec-name `error.type`; `max_model_len`
  aliased one release, 11-02(110), and the alias deleted 11-22 on its stated date. Wire DTO, gallery
  script/test keys, published-skill prose all read `max_model_len`; probe 03 fails on the alias
  *returning*, `ModelsWireShapeTests` on the retired key reaching the wire); ① the eight hand-built error bodies render through
  `AppError.response` since 11-03 (probe 50, `MiddlewareEnvelopeDisciplineTests`), though the keyword
  guard sharing that family reaches no wire still, `SafetyConfig` defaults `enabled: false`, so a
  config seat is the owner's. ② Jev's answer half is read from both stacks, unwritten until the answer
  position scores (probe 49; `systemone-decisions.md` § Shape C). ③ paid 11-22, see the row header.
- **An MCP child is confined by nothing; its env was the closed half** (Tools/, MCP/, Security/),
  the handover that survives the scrub: an MCP server is third-party code holding whatever argv and
  working directory its config hands it, started by `MCPBridge.connectEndpoint`
  (`MCP/MCPBridge.swift:931`, reached at `:286`) with no approval concept in its path; the server's
  keys now leave its env (`Security/ChildProcessEnv`, and the closed-log row names its two test
  gates), but no file or network boundary confines the child. Shipped shapes read off the mirrors
  (cites re-read at their trees 11-18): TensorFold starts the MCP child under a platform sandbox and
  throws when no profile can be built, naming the way out
  (`../references/TensorFold/app/electron/agent/mcp-process.ts:173-186`); deepseek-harness makes the
  boundary a product surface, `read-only` / `workspace-write` / `danger-full-access` with a
  user-approved one-time escalation for a denied call, and states its own limit in the same
  paragraph ("Confinement is same-world only",
  `../references/deepseek-harness/packages/sandbox/README.md:12`). Owner call (§ Working here:
  mode = a user registers an MCP server the way the READMEs tell them to; likelihood = deterministic
  once a server misbehaves. The child holds whatever filesystem the server process holds; cost =
  one boundary at the one launcher that starts third-party code). None of it observed as an
  incident, so this stays an address, not a diff.
- **A wire route can point this box's camera, microphone and screen at a caller** (Handlers/, Multimodal/,
  Security/). The same authority question as the bullet above, inbound instead of outbound. `POST
  /v1/multimodal/capture` takes `camera | microphone | screen` (`Handlers/MultimodalHandler.swift:24-28`), is keyed
  rather than public (`Middleware/AuthMiddleware.swift:146-154`), and is held by 3 of 12 serving trees in the mirrors
  with all three editing it now, 1 of 12 for the live-input half, so it is a direction by this corpus's own test,
  not an eccentricity (§ *The wire that points the box at the world* in `comparator-innovation.md`, which carries
  every comparator cite). Three faces, read off our own code paths, none of them observed as an incident:
  **(a) caller identity stops at the bind**, `ServerAuthGate` refuses a keyless server any non-loopback bind
  (`Middleware/ServerAuthGate.swift:9-35`), so once a key exists a caller on the LAN and a harness on this box are
  the same caller; `Rapid-MLX` discriminates **per request** where we discriminate at boot, 403ing a non-loopback
  client on `POST /v1/cua/permissions/request` behind a config flag
  (`../references/Rapid-MLX/rapid_mlx/routes/cua.py:574-600`). **(b) the user's own off-toggle is not on the wire
  path**. The toggles start `false` (`UI/Models/MultimodalState.swift:42,51`) and gate the perception engine, while
  `captureGate` asks only what TCC measured (`MultimodalHandler.swift:160-176,275-295`) and the camera leg will
  `startCapture()` for the caller (`:177-179`); the comparator's equivalent is a server-side default-off flag whose
  refusal names itself and carries a `recovery` array (`rapid_mlx/routes/cua.py:429-431,925-936`). **(c) a frame has
  no ceiling and no cache directive**. It caps one observation at 4 MiB and answers a named 413 (`:426,988`) and
  stamps `Cache-Control: no-store` on the frame and on the error alike (`:510,918-919`), where our capture response
  sets no cache header anywhere (the only `no-cache` in `Sources/**` is `SSEHelpers.swift:74`).
  Owner call, not a task (§ Working here: a speculative edge names mode, likelihood and cost before anything is
  written): mode = a caller holding a key asks for `screen` or `microphone` from another machine, or the person at the
  box has toggled that channel off; likelihood = deterministic once the key exists, not a race; cost = three small
  decisions at one gate (`captureGate` plus the response builder), each with a shipped shape above and none of them a
  new subsystem. Not claimed: that any caller has done this, no consumer has a name here, which is why this is an
  address and not a diff.
  **Landed 12-08 — all three closes, each with its gate and red sample**: `Cache-Control: no-store` had already
  landed (`aa60cfb8`, one encoder home); the off-toggle now gates the wire path at the shared `captureGate`, ahead
  of the TCC seat and of an already-running stream — intent outranks both (`9edacad8`, gate
  `CaptureToggleGateTests`, red-sampled: removing the seat reddens the wiring scan arm); and the face reads the
  connection's own peer per request — `OCoreAIContext.remoteAddress` off the accepted channel, never a forgeable
  header — refusing a non-loopback caller by name before body decoding (`6c3ce6c9`, gate
  `CaptureLoopbackGateTests`, nine exact-value predicate arms, red-sampled the same way). The GUI's perception
  path runs in-process and does not cross the face. Probe 04 convicted the first cut's exception same hour — a
  toggle-refused screen leg left the verdict `unknown`, which §3b reads as quoting a state the refusal just
  disproved (04de56b7's rule has no toggle exception) — and the fix landed the same day: the toggle refusal
  moves the screen verdict like the TCC refusal does. The loopback legs pass the loopback gate unchanged.
  The ceiling half of (c) is ruled **not-applicable, named here so "all three closes" reads exactly**: Rapid-MLX's
  4 MiB cap meters an *inbound* observation body (`cua.py:426`), while our capture legs accept only the
  channel-selector JSON — the bytes travel outbound and are bounded by this box's capture resolution, so a
  named 413 would meter a payload the face does not receive. The transfer fails on request shape, not on effort.
- **No byte cap reaches the two largest docs in the repo now** (scripts/eval/, scripts/probes/),
  the per-guide cap retired 11-16 with the contract script (`git show` has its four-glob set), so `scripts/eval/README.md` and `scripts/probes/README.md` are uncapped and
  dwarf the peer norm for a dev-tooling README (~9–26 KB across the 14 peers that have one; one 385 KB outlier, measured 11-05).
  Both stayed on the 11-05 deletion pass, and for the invariant-1 reason: they are the declared single home of the
  noise band, set size and paired-flip floor. Owner call: cut them, or record that their length is the deliberate cost
  of being the declared single home. Leaving the two numbers unreadable as either normal or not.
- **The pin serves 2 of 3 Qwen generations; Flash-Next is the missing architecture, not a missing config**
  (Engine/, Upstream Pin-1). Measured at `4ab2679`, re-read 11-26 at the pin `bf5a5d438`: `qwen3_8*` is
  registered (`LLMModelFactory.swift:73-75`), so Qwen3.8-27B loads today with its companion drafter
  `mlx-community/Qwen3.8-27B-MTP-4bit` (`MTPDrafterModelFactory.swift:41`). The only gap is weights never
  fetched on this host (owner action); 3.6-35B-A3B **declares an MTP head but does not serve one** — its
  config carries `mtp_num_hidden_layers: 1` and `Qwen35TextMTPRegistration` covers `qwen3_5_moe`, yet the
  MTP weights are not in the main checkpoint (zero drafter-shape tensors; they ship in the companion
  `mlx-community/Qwen3.6-35B-A3B-MTP-4bit`, `model_type: qwen3_5_mtp`), and the pin's
  `Qwen35MTPDraftModel.validateCompatibility` accepts only `Qwen35Model`/`Qwen35TextModel` targets —
  measured 12-15: the companion loads from disk (via the ready-dir rung in `loadMTPDrafter`) but
  generation throws `requires a Qwen3.5 text target; received Qwen35MoE` → wire 500. **The named rung
  landed 12-15 and the lane runs**: `pureMTPDrafterSelection` takes two target facts (VLM-ness read
  post-load, head-embedded-ness read from the weights index) and `loadMTPDrafter` resolves the
  companion `Qwen3.6-35B-A3B-MTP-4bit` through `MTPDrafterModelFactory.visionLanguage`; live serve
  shows `MTP Drafter loaded for mlx-community/Qwen3.6-35B-A3B-4bit: …Qwen3.6-35B-A3B-MTP-4bit` +
  `Routing through MTP speculative decoding`, no admission rejection. The same live pair measured
  why the arm stays parked (shipped config keeps spec off):
  ① throughput is a regression here — 256 tokens on a 793-token prompt, temp 0, fresh server per arm:
  MTP `turn_duration_ms` 19 490/15 632 vs the pooled std lane's floor 5 769 (the MTP lane cold-prefills
  every turn and never books the pool — the 12-13 row's known lane cost, now priced);
  ② the lanes disagree at temp 0 — MTP content is byte-different from std's (994 vs 497 chars; the MTP
  answer repeats its own opening), each lane deterministic within itself (3/3 and 4/4 identical);
  inference, labeled: the MTP lane's accumulation over an upstream restart double-appends — not
  convicted;
  ③ the third same-conversation continuation answered 500 `Qwen35 cannot continue a warm prompt cache
  without the model state key 'qwen35.ropeDeltas'` (1/3; a throw route — the serve kept serving 70 min
  after, and the guard family is readable in the pin's Qwen35 warm-cache continuation site).
  Enabling the arm owes ②'s conviction, ③'s decision (carry a prompt-cache snapshot with model state
  in `mtpKVCacheMap`, or stop raw-array continuation for VLM-drafted turns), and a measured win over
  the pooled std floor. A global `draftModelId` override stays reverted (measured cross-family
  contamination: a gemma warm start drafted with the Qwen companion). **Flash-Next cannot load**: the checkpoint advertises outer `model_type:
  qwen4_exp` (live-fetched via hf-mirror — `Qwen4ExpForConditionalGeneration`, `indexer_budget`,
  `ple_layer_ids`) and `qwen4` appears nowhere in the pin tree (re-measured 11-26 at `bf5a5d438`:
  case-insensitive `qwen4` is 0 hits across the whole checkout); the failure is honest by name
  (`ModelFactoryError.unsupportedModelType`, checkout `ModelFactory.swift:11`).
  **"No owner call while upstream lacks it" died 11-26: the sentence priced our pin and named it the field.**
  `qwen4_exp` serves on Apple silicon inside this corpus today — on the MLX route (ollama `mlxrunner`,
  Rapid-MLX) and on a native Metal route (TensorFold `zig/src/families/flashnext/`, under its CHANGELOG
  1.3.5's own M5 Ultra receipt; that weight is 79 GiB TFQ3, outside this product's 4-bit envelope, so the
  receipt prices distribution, not parity). Ruled 11-26: keep consuming upstream. The local port becomes a
  filed engine project when a pin checkout taken after 12-15 still greps `qwen4` zero — the same instrument
  as this sentence — and then the three mechanisms of `comparator-innovation.md` § *Diffusion observed*
  case 7 (inherit the 3.5 contract + QSA indexer + host-backed PLE + native MTP head) are its acceptance
  checklist. The rejected shortcut
  is filed because it is cheap: aliasing `qwen4_exp` onto `Qwen35Configuration` would silently drop the
  `indexer_*/ple_*` weights and answer anyway. The surface claiming more than the engine delivered
  (invariant 2).
- **The std tool loop can end a turn silently after a dispatch — one measured occurrence, 0/52 repros**
  (Engine/). Board run 2 (12-14, 35B arm, 21:43:35): `fix-off-by-one` dispatched `search_files`
  (success, 0.59 ms), then the stream ended clean — the wire received `content:""` + `finish:"stop"`,
  no continuation, no error. The arithmetic pins the shape: the wire's `usage.prompt_tokens` is the last
  `.info`'s prompt (overwrite, not sum — `localPromptTokenCount`), 2329 = step 1 exactly; one cache line
  where a healthy turn shows one per warm step (the PASS window: four continuations 2344→2504→2787→2949);
  no `.reasoning` event, `firstTokenMs=0.0`. Statically every readable path says iteration 2 should have
  generated: default `ToolCallPolicy.dispatch=[]` runs calls after the step, `batch.results` delivers into
  `pendingMessages` on success, no `break restart` exists, and `generateLoopTask`'s task
  (`Task<…, Never>`) always yields an `infoEvent` even at zero tokens — so the mechanism is a runtime
  state the pinned source alone cannot read; inference, labeled: iteration 2's generation produced no
  consumer-visible event and the `Never` task type absorbed whatever happened inside. Repro ledger:
  40/40 single-task attempts passed (fixed-ws deterministic arm, fresh-ws-per-attempt arm, forced
  `reasoning:false` arm) and 12/12 board-order sequence attempts passed (write-constant → fix-syntax →
  fix-off-by-one on four fresh servers). Likelihood 1-in-2 board runs of this task; cost when it hits:
  an external harness gets a success-shaped empty answer on an agentic turn. Instrument: the signature is
  greppable — empty content + non-empty `ocoreai.tool_results` + `finish:"stop"` + one cache line in the
  request window; a recurrence (board or probe) re-opens this with its server log attached. Named ladder,
  not built: `DegenerateTurn` already owns "not an answer" + one bounded recovery steer; folding
  "dispatched tools, delivered nothing" into that predicate is a wire-contract change owed a repro first.
- **The MTP branch's decomposition is frozen; its gate is one fetch away** (Engine/). Step 4 of the
  decomposition whose steps 2-3/5 landed. A 750-line read (11-13) says the branch is not move-only: it
  nils and writes back the outer `chatSession`/`pooledSession` across the pool handoff, and its two early
  returns skip the tail's seven-variable writeback, so an honest move needs an outcome-struct and a
  pool-slot contract, beyond the compiler-verified move-only recipe the other cuts used. The deeper
  blocker is the gate: the lane's honest proof is a live drafter verifying on this host, and the weights
  were never here. The pin row above names the way out exactly. The pin tree registers `qwen3_8*`, so
  fetching `mlx-community/Qwen3.8-27B-MTP-4bit` + Qwen3.8-27B (owner action) gives the lane its first
  live gate, after which the branch moves the way the guided lane did. Until then it stays nested: a big
  move that cannot run its own gate is a claim, not a fix (invariant 1).
- **The prose layer is under owner suspension until repair, one surface per round** (docs/, owner ruling 11-17). After two
  same-day false claims in committed prose (the DependencyPin root-reads fiction; the registry-absence list in `ecc5f6cb`,
  convicted by the owner's "六棵树外有"), the owner ruled docs and comments are claims and pointers, not evidence, until
  they say repaired. The repair is not a full sweep (matrix § Maintenance names that as owner-sized): one surface per
  round with its named instrument. Live prose through `make audit` (`docs-type-existence`; the cite-check and
  anchor-check legs retired 11-16 with their scripts);
  matrix rows by re-reading the cite at its tree's HEAD, one domain deep; registry cells by site re-read, the post-11-04
  additions (aider, SWE-agent, mini-swe-agent, unsloth, nginx, llm.c, nanochat, autoresearch) never swept; CHANGELOG
  stays a dated diary whose live claims only the named instruments re-derive. Every red found is reported, not repaired
  silently. Restoration is the owner's declaration only. "done" is never self-declared (invariant 2).
- **Pseudo-call text lines close a turn without an outcome word (UI 诚实面,模型层根因)** — 实测
  12-19:LFM3-1.7B 检查点在被拒工具轮把 `write_file{content: "57", path: …}`(Lua 式伪调用语法)作为
  整个最终输出返回;`parseToolCalls` 不识别该语法、`OutputSanitizer.removeToolCallArrays` 只剥 JSON 数组,
  于是它按 `.text` 渲染成气泡,终词规则(只认 `.text` 为 body)正确地不启动——恢复路复验 44492 行
  实测无词(`grep -c` = 0,`build/drive-evidence/tree-snapshot-233453.txt`)。表面读感是「一句声称动作、
  无任何结果」的话,与同晚 `DENYRESULT=executed`(无工具调用而宣称已执行)同裁决:1.7B 检查点越过
  `toolActionDirective`,属模型层,检验场是记分板(`scripts/eval`),不在 UI 加码渲染期文本形状启发式
  (那是 defensive clutter,且 Parsers/ 是 marker 契约面)。关闭条件:记分板上出现该形状的
  任务失败臂并被模型层修复(指令或更强检查点),或出现真实消费者要求 UI 侧识别该语法;届时先对齐
  upstream 解析器再动。
- **Probe 32 records margin-probe rows only on 2 of 4 shapes per boot (instrument red, measured
  12-20, deterministic across two runs)** — at the dd9d655b pin, LFM3 arm: `shape bare` self-premise
  check fires (`declares 0 tool(s) but carried [1]`) and `unrequired`/`history` report `boots=0`
  while every logged shape's determinism itself holds (`distinct promptHash=1` across 3 boots).
  The shape→line mapping is positional, so a boot that logs fewer than 4 `promptHash=` rows shifts
  every later shape's bucket; whether the missing rows are this tree's margin-probe path (a cache
  lane that now skips the probe) or predate the bump is the discriminator the next round owes:
  rerun `scripts/probes/run.sh 32` against a 191bdfa76 build. Not a wire-truth claim; whose call:
  probe maintenance, not a freeze-queue item (it reds every battery run that reaches it).
