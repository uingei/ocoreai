# The harness. What the corpus converged on, what this tree carries, what it refuses

> Owner directive 12-22: deep-research `~/references` on three things — the coding agent, the agent
> harness, and RSI — take the essence, refuse the dross, and build ocoreai's own harness. This file is
> the verdict; `CHANGELOG.md` carries the round that landed it.
>
> It answers the question the other two corpus docs deliberately do not. `comparator-repos.md` answers
> *what does tree X hold*; `comparator-consensus.md` answers *does the field do Y*, with a denominator.
> This one answers **what is ocoreai's harness, piece by piece, which piece came from whom, and what is
> still missing** — because a harness nobody has named cannot be improved on purpose.
>
> Label discipline (root § Working here): **measured** = read at the disk HEAD this session, cited
> `file:line`; **inferred** = judgement, labelled as such. Nothing here is a gate, and no number in it
> is a claim about a benchmark we did not run.

## The harness, stated so it can be argued with

**The harness is everything that decides what the model sees next.** Not the engine — that is the
model's body. Not the tools' effects — that is the world. It is the loop between them: the prompt, the
declared surface, the history, the report an action leaves behind, the bound on the loop, and the
verdict the turn ends with. `harness2` states the same definition and then makes the load-bearing
second half of it explicit: *"Harnessing is the process of optimizing that system"*
(`~/references/harness2/README.md:19-21`). A harness that cannot be edited is not a harness, it is a
fixture.

`harness2` enumerates eight editable components around the model — system prompt, guardrails, memory,
tool guidance, subagents, skills, scripts, plugins (`~/references/harness2/README.md`, § Harness
components). That list is the cheapest available spine for this file, so the spine it gets:

| Component | This tree's home | State (measured) |
|---|---|---|
| system prompt | `Skills/SystemPromptBuilder.swift` — identity + action-first, split by whether the turn has tools | shipped; behaviour contract in `SystemPromptContractTests` |
| guardrails | `Agents/Approval.swift`, `Security/`, the loop ladder in `Tools/ToolRegistry.swift` (`ToolError.loopDetected`, `.loopStalled`) | shipped; `LoopGuardRemedyTests`, `LoopStallTerminationTests` |
| memory | `SQLite/` sessions + FTS5, `WorkspaceContext.swift`, `Reasoning/ConversationCompaction.swift` | shipped |
| tool guidance | `Tools/ToolEntry.swift` (`description` + schema are the calling contract), `ToolSurfaceCuration.swift`, `ToolSurfaceReachability.swift` | shipped; the reachable arm is default ON |
| skills | `Skills/SkillRegistry.swift`, `skills/ocoreai/` | shipped, one published skill |
| plugins | `MCP/MCPBridge.swift` | shipped |
| subagents | none | **refused**, owner mandate (`Tools/ExecTools.swift` header: "no multi-agent surface") |
| scripts | none — the closest resident is the tool surface itself | absent; **inferred** not needed while `exec_command` + the toolset cover it |

Six of eight, one refused on the record, one absent. That is the honest inventory, and it is the
starting point for everything below: the harness is not missing pieces so much as **pieces that were
never named, plus a few contracts the corpus proves and this tree never adopted**.

## 1. The coding agent: the surface is the product, and small wins

The corpus's strongest and most repeatable finding is about the *interface*, not the model.

- **SWE-agent's four ACI findings** (`~/references/SWE-agent/docs/background/aci.md`): a linter that
  refuses a syntactically broken edit; a purpose-built file viewer at ~100 lines per turn; a search
  that lists **only** matching file names, because match context "proved to be too confusing for the
  model"; and an explicit message when a command produces no output. This tree carries three of the
  four (`Tools/PostWriteSyntax.swift`, `FileTools.read`'s `offset`/`limit` window, `FileTools.search`'s
  content mode appending `candidate.path` and nothing else) and **was missing the fourth until this
  round** — `ExecTools.format` dropped an empty stdout on the floor, so a silent success reached the
  model as a bare `end of process output / exit code: 0`. Now `ExecTools.noOutputLine` states it, and
  `ExecSessions` routes through the same home instead of keeping a second copy of the contract.
- **The counter-weight, stated because a harness needs its foil**: `mini-swe-agent` scores >74% on
  SWE-bench Verified with **bash and nothing else** — no tool-calling interface, a completely linear
  history, one `subprocess.run` per action (`~/references/mini-swe-agent/README.md`, motivation
  block). Their own conclusion is that a year of model progress made most ACI specialism unnecessary.
  Read against our own measurement — the full 40-tool surface costs 3.1× the prompt tokens and 8.2×
  the ms per success and **loses seven tasks** to the six-tool arm (`scripts/eval/README.md`, rows
  `IhKxSZ1vKw`/`dyuvBlNB73`/`B3mcwWEGT8`/`OLTREZvTTx`) — the two agree on the only thing that matters
  here: **every tool we declare is a tax the model pays on every turn.** The essence is not "build more
  tools", it is "pay for each one with a measured win".
- **Inferred, and worth saying plainly**: for a 1.7B–35B checkpoint on one Mac, the ACI is worth more
  than any orchestration layer we could add. The corpus's own history agrees — SWE-agent's paper is an
  ACI paper, and `mini-swe-agent` exists to prove how little scaffolding a *strong* model needs. ocoreai
  ships the weak end of that range, so the scaffolding is the product.

## 2. The harness: the loop is cheap, the contract is not

Every serious harness in the corpus is small at its centre. `mini-swe-agent`'s whole agent is 196
lines (`~/references/mini-swe-agent/src/minisweagent/agents/default.py`), and what those lines carry
is the contract, not the cleverness:

- **A linear history is the trajectory.** `self.messages` is the only state, and the context manager is
  a pure `agent → messages` call applied at query time (`context/truncate.py`, `context/compact.py`).
  What is logged is what the model saw.
- **The loop ends by appending a verdict, never by returning.** `run()` breaks on
  `self.messages[-1]["role"] == "exit"`, and every bound raises a typed exit carrying its own
  `exit_status` (`LimitsExceeded`, `TimeExceeded`, `RepeatedFormatError`). The trajectory therefore
  always ends with a *stated* reason.
- **Four bounds, all first-class config**: `step_limit`, `cost_limit`, `wall_time_limit_seconds`,
  `max_consecutive_format_errors`. A cost bound exists because a billed call that fails to parse was
  still billed, and the accounting says so.
- **Truncation keeps an invariant, not a count**: the kept window "always begin[s] with a model
  response (so that tool results are never separated from their tool calls)"
  (`context/truncate.py:11-16`), and compaction **skips itself** when the model returns an empty
  summary (`context/compact.py:67-70`) — a compaction that destroys the context is worse than none.

`gemini-cli` contributes the sharpest single idea in the corpus: **a typed vocabulary for how a turn
ends badly, and a nudge that preserves the prefix cache.** `InvalidStreamError` carries one of
`NO_FINISH_REASON · NO_RESPONSE_TEXT · MALFORMED_FUNCTION_CALL · UNEXPECTED_TOOL_CALL ·
MAX_TOKENS_EXCEEDED · THINKING_ONLY_RESPONSE · …` (`packages/core/src/core/geminiChat.ts:385-413`),
and the retry appends the nudge **to the end of the conversation** rather than editing the system
instruction, "so that the model observes it at the end of the context window without altering
systemInstruction" (`geminiChat.ts:331-336`). Its `GeminiEventType`
surface (`packages/core/src/core/turn.ts:55-73`) is the same discipline at the event layer:
`LoopDetected`, `MaxSessionTurns`, `ContextWindowWillOverflow`, `InvalidStream`,
`AgentExecutionStopped`, `AgentExecutionBlocked` are all *named* outcomes, not ad-hoc strings.

**This tree already carries most of that list, and in some places further than the corpus:**

| The corpus's mechanism | This tree's home |
|---|---|
| loop detection | the zero-gain ladder in `ToolRegistry` — climbs on *no new information*, resets on evidence, terminates; `LoopStallTerminationTests` pins the exact vector and names the three defects it was built against |
| nudge on a collapsed turn | `DegenerateTurn.shouldSteer` + `recoveryText`, one bounded recovery, tool-declaring turns only |
| typed refusal reasons | `ToolError`'s cases (`.notFound`, `.loopDetected`, `.loopStalled`, `.denied`, `.breakerEngaged`) |
| a refusal that hands back a next step | `LoopGuardRemedyTests` ("a refusal that says what to do"), `edit_file`'s no-op split |
| tool-result atomicity in context surgery | `ConversationCompaction.unitSpanFor` — an assistant turn and its consecutive matching `tool` messages are one removable unit |
| bounded exec output | `ExecTools.truncate` head+tail, now one home shared with `ExecSessions` |
| a ceiling on the turn itself | `Agents/TurnBudget.swift` (thresholds, the two model-facing lines), counted at `ToolRegistry.call`, stopped by `EnginePool.enforceTurnBudget`; the targeted suite that goes red is `TurnBudgetTests` |

The shape is `~/references/goose`'s `MaxTurnsOperation`: warn the model inside its own context once
half the budget is gone (`turn_budget_part`), end the turn with a stated reason instead of silence.
The number is ours and is measured, because a budget copied from a cloud agent is not a budget here:
goose ships 1000 turns. In this server's own session store, of 21 850 turns the heaviest one a person
drove made 8 dispatches and the heaviest automated session made 36, so the ceiling sits at 64 with
the warning at 32 — a runaway net, not a work budget, and a red in `TurnBudgetTests` means the net
moved into legitimate work.

Two things this tree does **not** carry, both named rather than buried:

1. **The turn's outcome is not a value.** It is a `finish_reason` string on the wire and a phase enum
   in the GUI. `DegenerateTurn` and the loop ladder each decide privately whether the turn was a
   success, and nothing in the tree states "this turn ended, and here is the closed set of ways that
   can happen". **Inferred**: that is the single highest-leverage missing type, because every face
   (GUI failure copy, wire `finish_reason`, ACP, the scoreboard's rows) is currently re-deriving it —
   and `scripts/eval/README.md`'s ledger shows the cost, a board whose failure classes are described
   in prose because no field carries them.
2. **The bounds are only partly the product's.** `step_limit`/`cost_limit`/`wall_time_limit` exist here
   as *eval-harness* discipline (`scripts/eval/`); the engine bounds a rejected-call retry
   (`maxStdRejectedAttempts`) and a tool's own timeout. What was missing was a bound on the **turn**,
   and the std lane had none at all: upstream restarts while the model keeps calling tools
   (`ChatSession.swift`, the `restart:` loop) and the loop net only catches a call that stopped
   producing information, so a checkpoint issuing distinct-but-useless calls spun until the person
   pressed Stop. That bound exists now — `Agents/TurnBudget.swift`, counted in `ToolRegistry.call`
   (the choke every route crosses), refused as `ToolError.turnBudgetExhausted`, and enforced past a
   second refusal by `EnginePool.enforceTurnBudget`, which raises the lane's own cancellation.
   Still absent, named rather than buried: a **cost** bound (a billed call was billed even when it
   failed to parse — mini-swe-agent carries `cost_limit` for exactly that) and a **wall-clock** bound,
   both of which need a consumer before they get a home; and the FM lane, whose dispatch crosses the
   registry ceiling but whose turn loop is the SDK's, so a second refusal there is wording, not a stop.

Where the loop itself lives matters for anyone reading this: **the restart-on-tool-call loop is
upstream's**, `MLXLMCommon.ChatSession`'s `restart: while !pendingMessages.isEmpty`
(`~/references/mlx-swift-lm/Libraries/MLXLMCommon/ChatSession.swift:1634`), and this tree installs
`toolDispatch` into it (`Engine/EngineInference.swift`). That is the right call under root § Working
here ("consume upstream, never author a local variant") and it is *not* a gap: the harness's job is
the closure it installs, not the `while`.

`codex` contributes the one structural idea worth stealing later: **one file per injected context
fragment** (`codex-rs/core/src/context/` — `base_instructions.rs`, `environment_context.rs`,
`user_instructions.rs`, `memory.rs`, `token_budget_context.rs`, `turn_aborted.rs`, …). Injection has a
home per fragment, so "what did the model actually get told" is a directory listing. **Inferred**: this
tree's equivalent is spread across `SystemPromptBuilder`, `WorkspaceContext` and the engine's
augmentation path, and that spread is why no single reader can answer that question today.

## 3. RSI: a loop that cannot move its own goal posts

RSI in this corpus is not a slogan, it is a shape, and three trees state it three ways:

- **`harness2`** is the research statement. Two levels of recursion with **model weights fixed**:
  task-level *Propose–Probe–Compose* refines the harness for the current task from behavioural
  contrasts, with no ground-truth feedback; harnessing-level recursion keeps a persistent *improvement
  harness* of adopted harnesses and evidence-supported lessons
  (`~/references/harness2/README.md:23-33`). Reported gains up to +11.5 / +4.5 points and +11.8 pp
  partial-pass across three benchmarks and four model–harness configurations.
- **`autoresearch`** is the same shape in one page: one metric (`val_bpb`), one editable file
  (`train.py`), a **fixed 5-minute budget** so every proposal is priced identically, a keep-or-discard
  gate, and a human who edits only `program.md` — the instructions, never the code
  (`~/references/autoresearch/README.md`, § How it works; `program.md`, § What you CAN/CANNOT do).
- **`SWE-bench` / `terminal-bench`** supply the rule that makes the loop honest: a score with no
  vacuity floor is not a score, and an unverifiable run is an error, never a laundered zero.

**This tree already runs that loop, and its goal-post rule is stronger than the corpus's.**
`scripts/eval/autoab.sh` is gate → apply → build → frozen set k=6 → McNemar → keep or revert → ledger,
with `autoloop-allow.txt` limiting proposals to `Sources/` and `autoloop-protected.txt` naming the
frozen task set, the verifiers, the judges and the floors as paths a proposal may not touch —
"the loop cannot move the goal posts", enforced by `_autoab_selftest.py`, which fails when a protected
entry disappears. A variant that was never measured lands in the ledger as *not measured*, because
averaging a broken run into a trend once manufactured a "significant p=0.0032 regression" out of an
engine outage. `autoresearch`'s fixed budget and single metric are here as the frozen task set and the
paired McNemar test.

So the RSI question is not "do we have the loop". It is **what the loop is allowed to edit, and how
fast it can tell**. Today it edits `Sources/` — code — which is the most general and the slowest
lever: every proposal is a build plus a k=6 board. `harness2`'s insight is that the *components* are
the editable unit, and a component that is data can be probed in one run. Read against § The harness
table above: six of ocoreai's eight components are Swift, and the two that are closest to data — the
system prompt's directives and the tool guidance strings — are exactly the two `scripts/eval/` already
A/Bs by patching source.

**Inferred, and the reason this file exists rather than a patch**: making a component editable is only
worth it once the component has a *name and a home*. That is what the table above is for. The order of
operations is name → home → measure → then, and only then, edit-as-data.

## 4. How the pieces hand off, read at the source

§ 1–3 answered *which component*; this answers *what they do to each other*, which no README carries.
Two trees read whole: `codex` at HEAD `8815ff08e4`, and `software-agent-sdk` at HEAD `92af93af2` —
the OpenHands agent core, which the corpus only had as its frontend until 12-23 (§ *Corpus*, below).
Everything here is **measured** unless marked **inferred**.

### The loop is not in the agent, and both trees keep it beside the verdict

OpenHands' `Agent.step()` does not repeat. Its own contract says so: set `FINISHED`, "Otherwise, just
return, **Conversation will kick off the next step**" (`openhands-sdk/openhands/sdk/agent/base.py:666-686`).
The Conversation owns the state machine, the event store, stuck detection and condensation. codex puts
both in `Session`: `finish_attempt` returns `ControlFlow<()>` and `regular::run` is
`while sess.finish_attempt(..).is_continue() { sample() }` (`codex-rs/core/src/tasks/regular.rs:119`,
`worker.rs:92`). What earns a `Continue` is a conjunction, not a flag — attempt succeeded, cancellation
not raised, `may_continue_sampling` holding (`terminal_error` absent **and** `work_budget()` not
exhausted, `worker.rs:28-30`), no sampling interrupt, input remaining. The attempt's result is the
closed `AttemptOutcome{Agent(Option<String>), Finished}` (`worker.rs:21`).

**The relationship that matters**: in both trees the object that repeats the loop is the object that
decides how the turn ended. Here the two owners are different parties — the `while` is upstream's
(`MLXLMCommon.ChatSession`) and the outcome is re-derived at each lane's tail and each face. **Inferred**:
delta 2 below is missing not because the type was never invented but because no object here owns both
duties. Naming that is worth more than naming the type; building a Conversation layer would be
unrequested architecture work, so it is recorded and no further.

### The verdict is a value with a table, and the table names the impossible moves

OpenHands' `ConversationExecutionStatus` is the strongest form found in the corpus. `_UNREACHED_MOVES`
lists the transitions that *cannot* happen (`PAUSED → STUCK`, `FINISHED → STUCK`, `ERROR → IDLE`) and
`_ALLOWED_TRANSITIONS` is derived from it as "everything else"
(`openhands-sdk/openhands/sdk/conversation/state.py:100-114`). One writer moves the status,
`transition(to, reason)`, "the only way SDK code changes it"; the `reason` is a required argument, an
illegal move raises instead of being persisted, and the comments name which caller may make each move
(`:839-868`). So the negative space is data, and no state change is expressible without a stated cause.

codex reaches a similar place differently: `TurnCompleteEvent` carries the message, an optional `error`,
the causal `root_turn_id`, the caller's `client_turn_id` and the turn's *measurements* —
`duration_ms`, `time_to_first_token_ms` (`codex-rs/protocol/src/protocol.rs:2523-2553`);
`TurnAbortedEvent` carries the closed `TurnAbortReason{Interrupted, Replaced, ReviewEnded,
BudgetLimited}` (`:4837-4851`, `:4869-4874`). Its failure vocabulary `CodexErrorInfo` has 30 cases, six
of them spend limits that name *whose* budget ran out (`:2097-2145`), and the gate is **the compiler**:
`affects_turn_status` matches every variant, two do not fail the turn, unclassified defaults to failing
(`:2160-2190`, `:2423-2427`). Variants stay for legacy deserialization (`:2142-2143`), so it is a
persisted contract.

OpenHands' third face of the same idea is a wire-safe failure payload: `FailureKind` (auth, quota,
rate_limit, config, transient, agent_action, internal, unknown) × `retryable` × `user_action` drawn from
`Literal["none","retry","settings"]`, frozen with `extra="forbid"`, and `detail` "inspected locally only
to map broad third-party errors to this closed vocabulary; never copied here or sent to telemetry"
(`openhands-sdk/openhands/sdk/event/error_classification.py:1-50`). Its `classify_error` states an
ordering rule with a reason: authoritative exception class names first, "so incidental wording in
`detail` cannot override them", opaque wrapper codes after the detail heuristics (`:52-70`). Note
`AGENT_OUTCOME` — *retryable, agent-correctable* — separates "the agent did something it can fix" from
"the world failed", so the retry belongs to the agent rather than to a backoff timer.

**Together, and independently**: two large harnesses converged on a small closed vocabulary whose
variants each state their consequence. The cheapest form for this tree is a closed enum plus an
exhaustive match, with OpenHands' two additions worth copying where they apply — a reason on every
write, and the impossible moves written down.

### A budget's authority ends where its stubs begin

`RolloutBudget`'s real half prices a response in backend-declared units, falling back to a *weighted*
local formula when the host does not: `output_tokens * sampling_token_weight + non_cached_input *
prefill_token_weight` (`codex-rs/core/src/rollout_budget.rs:126`) — the two directions cost differently,
because they do. The bill is **staged**: both terms pass `checked_add` and `state.posted` is assigned
only once both succeed, "so a failed check cannot change the previously posted balance" (`:135`); a
non-finite amount is `CodexErr::Fatal` and stops new work. The reminder is a per-thread, per-window
threshold-crossing state machine (`:168`) marked delivered **only after** history insertion,
"cancellation before then should retry it" (`:200`) — at-least-once, acked after the write.

Against that, `rollout_budget/work_gate.rs` is mostly constant: `defer_compaction_start` → `false`
(`:36`), `WorkCheckpoint::{should_retry, is_finished, should_return}` → `false` (`:47,51,55`),
`should_finish_after_compaction` → `false` (`:93`), `ResponseWork::accept_charge` empty (`:113`).
**Measured**: the client-side budget *policy* is host-provided; what ships is the latch (a `OnceLock<()>`
checked at every `check_start`) and the accounting. **Inferred**: a local product has no host and would
own the policy outright, so the parts to copy are the accounting and the delivery discipline, not the
seam.

### Two traps, both found by reading rather than by trusting a description

- **A docstring that enumerates capability is not evidence.** `StuckDetector` advertises five patterns;
  the fifth, `_is_stuck_context_window_error`, is `# TODO: blocked by …/issues/282` followed by
  `return False` (`openhands-sdk/openhands/sdk/conversation/stuck_detector.py:486-495`). Four ship.
  The same file is worth reading for what *does* ship: a 20-event scan window, per-pattern thresholds,
  a nudge fired on exact threshold equality and deduped by error-event id so a frozen streak does not
  re-nudge (`:376-400`), and `mark_resumed()` resetting the window so a resumed conversation is not
  instantly re-flagged (`:57`).
- **A stub in a production tree looks exactly like a decision.** The work gate above, and this one.
  The tell is a constant return plus an unused parameter, and it is only visible by reading the body.

**Where this tree is already ahead, so the above is not a shopping list.** Its loop ladder is
information-gain based — it climbs on *no new information* and resets on evidence (`Tools/ToolRegistry.swift`
`zeroGain`, bounded at 100 keys) — while OpenHands' is repetition based (the same action-observation
cycle N times). For a weak checkpoint issuing distinct-but-useless calls, gain generalises and
repetition does not; that is the failure § 2 names. `ApprovalDecision`'s three cases likewise already
match codex `ReviewDecision` including the session-cache identity, and `ApprovalPolicy` names which
upstream policies are *not* constructed for want of an execution sandbox (`Agents/Approval.swift:40-64`).

### Memory, and one component worth a name

Upstream memory is **curation**, not recall: `memories/write` + `memories/read` are separate crates
(~7k lines); writes run at startup in two phases — extract into a structured `StageOneOutput`, then
consolidate under a **versioned** prompt through a `MemoryWorkspaceLock` and a workspace diff, on input
that passed `sanitize_response_item_for_memories`, with per-phase metrics
(`codex-rs/memories/write/src/lib.rs:1-5`). What reaches the model is typed and small:
`MemoryContextFragment` assigns a *role* per case (`developer` for read instructions, `user` for
extraction evidence), namespaces the content kind, and caps the fragment below 10k tokens
(`codex-rs/core/src/context/memory.rs:1-30`). This tree's memory is SQLite + FTS5 + per-message vectors
with consented recall — a different product, so consolidation is a direction and not a gap.

The one piece worth carrying forward is OpenHands' `critic/`: `CriticBase` + `CriticResult(score,
message)` with four implementations, of which `EmptyPatchCritic` is the transferable shape — it scores on
whether the git patch is non-empty (`critic/impl/empty_patch.py:29-49`), i.e. it **reads the artifact,
not the prose**, so a model cannot talk its way past it. That is precisely this tree's measured failure
family (a turn that dispatched tools and delivered nothing; pseudo-call text closing a turn with no
outcome word). **Inferred, and deliberately not a plan**: `open-items.md` already rules the venue for
that family is the scoreboard, not render-time text heuristics, so this is recorded as the shape a
future gate would take — a critic over artifacts — and nothing more.

### Corpus note: one platform arrived as its own consumer

`~/references/OpenHands` is the Agent Canvas frontend and nothing else — its `AGENTS.md` assigns the SDK,
Agent Server, agents, tools, events and the REST/WS contract to `OpenHands/software-agent-sdk`, which was
not cloned until 12-23 and now sits at `~/references/software-agent-sdk`. Until then the corpus held a
*consumer* of an agent API and no harness from the platform. The consumer is still useful, on its own
terms: its compatibility layer wants a version it can compare, **distinct codes for "too old" and "I
cannot tell"** (`AGENT_SERVER_UNSUPPORTED_VERSION` vs `AGENT_SERVER_UNKNOWN_VERSION`), capability fields
treated as optional, and an explicit `"unknown"` sentinel (`src/api/agent-server-compatibility.ts:16-38`).
It also shows the anti-pattern: a 401 detected by matching the sentinel string `"Invalid API key"`,
because the server's error was not typed. Against this tree's `/v1/capabilities`
(`Router/ChatCompletionsRouter.swift:408-441`): `os`, `arch`, `capabilities`, `tokenizerBackend`,
`engineBackend`, `instructionBudget` and `endpoints` are all published, `version` is the **OS** version —
there is no server version a caller could compare. **Not acted on**: adding a wire field is feature
growth under the freeze and no consumer has been convicted; it is recorded because the next external
consumer will ask for it.

## 5. The irreducible set, counted at the minimal end

§ 4 read the two largest harnesses. A definition needs the other extreme, or it describes what
expensive systems happen to contain. `mini-swe-agent` at HEAD `eea7bc9f` is that extreme and it is
small enough to hold in one sitting: **196 lines of agent** (`src/minisweagent/agents/default.py`) and
**222 lines of context management across four files** (`src/minisweagent/context/`). Read whole, what
is irreducible is five things.

1. **A trajectory.** `self.messages` is the only conversation state. Everything else is a counter
   (`cost`, `n_calls`, `n_consecutive_format_errors`, `_start_time`) or a strategy object.
2. **A context function, not a context store.** `self.model.query(self.context(self))` — the context
   manager is `agent → list[dict]`, applied at query time. Three strategies are selectable by name
   (`full` / `truncate` / `compact`, resolved by dotted path, an unknown name raising with the
   available ones listed, `context/__init__.py:9-28`). The trajectory is truth; the prompt is derived
   from it. **The audit artifact and what the model saw are different objects.**
3. **An action executor.** `env.execute(action)` per action, observations appended.
4. **Declared bounds, checked *before* the call.** `step_limit`, `cost_limit`,
   `wall_time_limit_seconds`, `max_consecutive_format_errors` — all config, all `0 <` guarded so 0
   means unlimited and says so (`default.py:27-38`, all four checked in `query()` at `:136-146`).
5. **A loop that ends by appending a verdict into the trajectory.** `if
   self.messages[-1].get("role") == "exit": break` (`default.py:126-127`). Every bound raises a typed
   exception carrying its own exit message with an `exit_status`, and the run returns that message's
   `extra`. **The outcome is a message the model and the reader both see, not a return value.**

That fifth item is the one worth carrying. It makes "the trajectory always ends with a stated reason"
a property of the design rather than a discipline someone has to remember, and it is roughly five
lines — not an architecture. Read against § 4's finding, the two large harnesses put the loop and the
verdict in one owner; this one puts the verdict *in the data*. ocoreai has neither: the outcome is a
`finish_reason` string re-derived per face and a phase enum in the GUI, and nothing in the session
record says how the turn ended.

**Three mechanisms present here that most trees omit, each measured in the source:**

- **A billed call that fails to parse is still billed.** `except FormatError: self.cost +=
  e.messages[0].get("extra", {}).get("cost", 0.0)` with the reason in a comment — "the call was billed
  before parsing failed, so `query()` never got to charge it" (`default.py:105-106`).
- **A compaction that produces an empty summary skips itself**, logs `Model returned an empty summary,
  skipping compaction`, and returns the un-compacted window (`context/compact.py:67-70`) — a
  compaction that destroys the context is worse than none. The call it made is **billed to the
  agent** (`compact.py:64-65`) and **recorded with its own provenance**: `extra["compaction"]` carries
  `replaced_messages` as a range plus the request and the response (`compact.py:71-81`).
- **A truncation cut point is only ever an assistant message**, so a tool result is never separated
  from its call, and the latest model response is kept "even if it alone exceeds the budget"; if
  nothing can be dropped, `find_truncation_start` returns `None` and nothing is dropped
  (`context/truncate.py:11-29`). Token estimation unavailable ⇒ no truncation (`tokens is None`).

The context strategy also serialises its own state — the watermark and `n_truncations` /
`n_compactions` (`truncate.py:59-60`, `compact.py:87-88`) — so the artifact says what was removed and
how often.

**What is *not* in the definition, and the corpus's own evidence for that.** mini-swe-agent has no
tool-calling interface in this path — actions are parsed from text (`models/utils/` carries the
tool-call variant) — and it scores >74% on SWE-bench Verified with bash alone. So the action space is
not the definition either: **a coding agent is the same five things with an edit/command action space
and a `submission` payload.** Which is why § 1's counter-weight stands: scaffolding is priced by the
model a product ships, never by how complete the scaffolding is.

## Adopted, refused, and what is left

**Adopted this round** (each with the cite that proved it and the symbol that carries it):

- *An empty command output is reported, never implicit* — SWE-agent ACI finding 4 →
  `ExecTools.noOutputLine`, and `ExecSessions` now routes its report through `ExecTools.format`, so
  one home holds the truncation, the exit line and the silence.
- *A refusal carries its own next step* — this tree's own `LoopGuardRemedyTests` discipline, extended
  to the path refusal that `WorkspacePathAnchorTests` was built for: `FileTools.directoryNeighbours`
  appends what the directory does hold, sorted, directories marked with `/`, the bound stated with the
  true total. The half that was missing is the one that turns "cannot read" into a retry with a
  different name instead of a reported defeat.

**Refused, with the reason** (a refusal is worth as much as an adoption; it is the "去其糟粕" half):

- *Subagents / multi-agent orchestration* — `harness2` counts subagents as a component and
  `openclaw` sells multiplayer; this tree refuses it on the record (owner mandate, cited in
  `ExecTools.swift`'s header). A local single-Mac product does not need it, and it would put a
  concurrency surface in front of a scheduler that is already the bottleneck.
- *LLM-judged loop detection* — `gemini-cli`'s `LoopDetectionService` asks a second model whether the
  conversation is stuck (`loopDetectionService.ts:65` confidence 0.9, `:42` first check after 30
  turns). Refused: it spends a second model's tokens on a question this tree already answers with a
  measured zero-information ladder, and a judge model is exactly the authority `scripts/eval/` exists
  to not have.
- *A second harness implementation* — the temptation after reading ten of them. The loop is upstream's
  and stays upstream's; what is ours is the closure, the surface and the reports.
- *`harness2`'s Propose–Probe–Compose as a runtime feature* — it is a research pipeline over a fixed
  executor, not a product surface, and adopting it would be "unrequested feature growth" in root's
  words. Its *shape* is already here as `autoab.sh`.

**The delta, in the order a consumer exists for each:**

1. **Bound the turn.** **Landed 12-22** — see § 2's table row. What the landing did *not* take: the
   corpus's other three bounds (cost, wall-clock, format-error streak). The MTP lane's 10-round cap
   closed its half the same day: a round-cap exit states the cap through `mtpLoopTerminalStopReason`
   (`.maxTokens`, the word both wire faces already render as a cut) instead of re-using the last
   pass's natural stop; `MTPToolLoopCapTerminalTests` gates the ruling and the wiring. Same family,
   not yet closed: the std/reasoning lanes' `lastStopReason ?? .eos` fallbacks answer *eos* when a
   pass reported no reason at all — folding that needs the consumer of 2 below.
2. **Name the turn's outcome as a value.** Consumer today: three faces re-derive it
   (`ChatState.failureFace`, the wire's `finish_reason`, the scoreboard's prose classes). The budget
   refusal is now the fourth place a cause is knowable at the chokepoint and re-narrated downstream,
   which sharpens this rather than softening it: `TurnAccumulator` already folds every engine event
   into one per-turn record, so this is a field on a type that exists, not a new surface.
  Its standard shape is `codex`'s: a closed `TurnAbortReason{Interrupted, Replaced, ReviewEnded,
  BudgetLimited}` carried on the turn's terminal event (`protocol.rs:4866-4871`, read at HEAD
  `8815ff08e4`) — the cause is named where it is known, and every face renders the same value.
3. **One home per injected fragment**, `codex`'s shape — the precondition for "what did the model get
   told" to be answerable, and therefore for the system-prompt component to ever become editable data.
   The budget's two lines are the newest fragments and already have one home each, which is the
   pattern this item wants the older ones moved into.
4. **The bounds and the outcome as data**, `harness2`'s shape — last, and only after 2–3 give them a
   name, because an editable component with no home is just a config file nobody reads.

None of these is claimed here as done except where it says landed, and the line that says landed is
backed by `TurnBudgetTests`, not by this paragraph.
