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
