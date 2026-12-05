# Engine — backend contract

`Sources/ocoreai/Engine/`: `EnginePool` (actor) → `EngineInference` → MLX / CoreAI backends, plus
`Scheduler/` behind it. The repo-root `AGENTS.md` still governs; this file is only what is specific to
the engine, so it costs context when someone is actually working here.

## Backend axes are independent — never gate one with another
- `#if canImport(CoreAI)` means "this SDK ships CoreAI" (macOS 27+) — nothing about Metal, vision,
  tokenizers or the ANE. Worked instance: `TokenizerManager` gated on it while its only dependency
  is swift-transformers `Tokenizers` ⇒ a silent no-op stub on the delivery platform.
- Where a substitution is possible, make it observable (`TokenizerManager.isRealTokenizerBackend` →
  `/v1/capabilities` `tokenizerBackend: real|heuristic`) and pin it with a test.
- Two routes build this subtree: CLT SDK 26.5 (every `canImport(CoreAI)` block compiles out) and
  Xcode SDK 27 (they compile in). `make toolchain-check` evaluates both — never read the ambient
  `DEVELOPER_DIR` as a fact about the platform.

## Shader loading is a candidate ladder, not a path
`MetalShaderLibrary.swift` (resolved once at `EnginePool.init`) walks SwiftPM's freshly compiled
`mlx-swift_Cmlx.bundle` → Xcode DerivedData → pip wheel, verifies each candidate, and publishes the
winner through `MLX.GPU.metallib`; `$OCOREAI_METALLIB` overrides. Never copy a `.metallib` *into* a
signed bundle (nested code object ⇒ CodeSign dies). Gate: `MetalShaderLibraryTests`.

## Never report a saving the engine did not make
- Prefix cache: log what upstream reports — `GenerateCompletionInfo.cachedPromptTokenCount`
  (`EngineEvents.swift`, `EngineInference.swift`). `SessionPool` dedupes the message *feed*; it is
  not evidence of prefill reuse. A HIT that reports 0 reused tokens reused 0 tokens.
  Publish the measured number as `prefixReuse` on `/v1/models/:model/kv-cache` and the misses as
  `reuseRefusals`: a lane that builds its own cache (guided gen, MTP) is booked as the refusal it was.
- Polling: `EnginePool.waitForLoading` is the worked instance of the root's one-poll-interval rule.

## An edited resend rewinds; it does not re-prefill
The pool may not *answer* a conversation that diverged from its resident cache
(`canReusePooledSession`) — but that is not a reason to discard the cache. `rewindHistoryEnd`
(`SessionPool.swift`) decides whether the cache can be
rewound onto the conversation that arrived and hands the boundary to the caller as
`AcquireResult.rewind`; the fork itself is the `rewind.source.session.fork(history:)` site in
`EngineInference.swift`, the only such site. Its necessity ended upstream: the fork is
caller-side because the split was made when `[Chat.Message]` was not `Sendable` and the
transcript could not cross into the pool actor — but `Chat.Message`
(`Libraries/MLXLMCommon/Chat.swift:14`) and `UserInput.Image`
(`Libraries/MLXLMCommon/UserInput.swift:131`) are `Sendable` at the pin (conformance #810,
11-30, inside the 12-02 bump window). The caller-side fork stands as the current shape; moving
it into the pool actor is an engine re-derivation, not a necessity. The pool judges, the caller forks.

Three conditions, and two of the ways they fail are silent (measured, not inferred):
- **The reserve must be requested.** A rotating cache past its window reports `maxTrimCount == 0`
  (upstream `mlx-swift-lm` `RotatingKVCache.maxTrimCount`, `Libraries/MLXLMCommon/KVCache.swift`), so
  `RewindToCommonPrefixRule` downgrades the trim to
  `.rebuild`: the answer stays correct and `cached_tokens` stays 0.
  `kvCacheRewindReserveTokens` (`MLXBridge.swift`) is therefore passed at all three exits of
  `makeKVCacheConfiguration`, including the unquantized one that used to return nil.
  The reserve is a stated plan, not a hidden constant: the kv-cache endpoint publishes
  `rewindReserve{requested,tokens,basis,rawEnvironment}` and `OCOREAI_KV_REWIND_RESERVE_TOKENS`
  resolves once at boot (0=off; negative or garbage keeps the default and names itself in
  `basis`). Gate: `KVCacheRewindReserveTests` + probe 35 §8 (live wire).
- **A rewind is not a refusal.** It books under `prefixReuse`, never `historyDiverged` — a ledger
  that counts it as refused publishes a full recompute the engine did not perform.
- **A snapshot states the plan it was written under.** `KVCacheManifest` v2 carries
  `rewindReserve`; a sidecar that cannot state it does not decode, and the loader drops the cache
  (one cold turn) rather than hand upstream rows it rejects at first token — `requirePlan` throws
  `kvCacheConfigurationChanged` for a plan mismatch.

Gates: `SessionRewindOnDivergenceTests` (the two rules never both say yes, over a 384-cell sweep;
one fork site, one decision home, reserve at every resolver exit), `SessionIsolationTests` (plan
mismatch, precedence, round trip), probe 27 (live server: reuse asserted, replaced fact absent from
the reply). Pre/post numbers: `CHANGELOG.md`.

## Steering is delivered at the request seam — and mid-turn when opted in
`mergingSteeredTurn` (`Sources/ocoreai/Handlers/ChatHandler.swift`) folds a queued steer into the head
of the *next* request; the tool-dispatch loop and the GUI composer flush stay on that queue. Mid-turn
delivery is one opt-in (`SettingsStore.midTurnSteerEnabled` → `InferenceOptions.midTurnSteer`, default
off): the std `ChatSession` lane submits queued steers **and a user stop** (`ChatSession.interrupt()`)
from inside the consuming loop — `ChatSession` is documented non-thread-safe, so no watcher Task may
call either — and stops taken this way retain the reply upstream records (`.interrupted` maps to
`.cancelled`); consumer-cancel's rollback stays the flag-off shape, as it stays the only shape on the
lanes that bypass `ChatSession` (MTP, the flat token route). Every accept-then-deliver surface must
name the line that delivers on the next request, or its contract is fiction
(wire guide: `Handlers/AGENTS.md` § Endpoint Promises).

## Video is disclosed where a turn completes, not where bytes arrive
`/v1/models` may say `video_input=delivered` only once a turn that carried frames has *completed*:
the single record site is `recordVideoDelivery` (`EngineInference.swift`), called from the
completion path, and the prompt size in its evidence line is upstream's
`completionInfo.promptTokenCount` — never a bytes/4 heuristic.
Counting at the media hand-off instead would claim video for turns that never produced an answer;
reading `processor_class` would claim it for checkpoints whose processor ignores `input.videos`
(`Gemma4UnifiedProcessor`).

**Never inside the pooled release.** `releasePoolSlotWithAssistant` is a no-op when there is no pool,
and the degraded `.cpu` lane (`poolRef = nil`) and a pool-disabled engine (`sessionPool = nil`) both
still hand every frame to the processor — `OCOREAI_SESSION_POOL=0` reaches that lane on demand.
Gates: `VideoDeliveryPathTests` (premise-floored: one record site in the tree, none inside the
release, guards still exclude media from guided-gen/MTP) + `VideoDeliveryDisclosureTests` +
probes 08 §4 (pooled lane), 17 (unpooled lane); the unpooled-lane measurement: `CHANGELOG.md`.

The server-wide row (`/v1/capabilities` → `video_input`) is the *same* measurement aggregated
(`VideoDeliveryLedger.aggregate`), and the sentence lives on `VideoDeliveryAggregate.evidenceLine`,
so no publisher re-words it (a router that assembles its own evidence sentence is a second truth).
Both are measured-only: `not_observed` is a fact about this process, never a claim about the
checkpoint. Gate: `CapabilityMeasurementHonestyTests`.
<!-- anchor:. Sources/ocoreai/Engine/EngineInference.swift items: videoInputCount, promptTokens -->

## Known defect, deliberately unfixed — do not "fix" it blind
`_applyBitmask` (`EngineInference.swift`) multiplies by `-Float.leastNormalMagnitude`
(≈ −1.18e-38, i.e. no mask) while its own doc says −inf, and `return`s on the first out-of-range
index instead of `continue`ing. Its only caller is `@available(macOS 27.0, *)`
`_runConstrainedDecoding`, so no host here can execute it. Land the fix on macOS 27 with a run, or
leave it as the open item it is; a blind edit is a claim, not a fix.

## The CoreAI fork's windows close in the header, not in chat
`Engine/CoreAI*.swift` is a **fork**, and the mirror surface is wider: `make drift` enumerates mirrors
by header, not name, and counts each copy's unread commits. Close a window with `Adjudicated: <sha>`
in the header plus a row in
`docs/agent/coreai-fork-window-log.md` (rule + queue: `docs/agent/coreai-fork-adjudication.md`); the
count is recomputed from the header.

## Line cites are marked, not trusted
Every `file:line` this area leans on is asserted by markers in `docs/agent/engine-line-cites.md`,
parked one hop out: a marker is a byte of rule the model never reads. The anchor gate retired 11-16 with the consumed trees as the standard; living prose cites symbols, and moving code means re-grepping its cites by hand.

## The scripted lane — a contract verdict with no model resident
`OCOREAI_SCRIPTED_ENGINE` (a script path) replaces the *model*, never the wire: `ScriptedInference`
replays reasoning, text and tool calls through the real handlers, parsers, SSE writer and dispatch,
so framing and accounting claims decide at k=1 in seconds instead of a Metal load.
- It is a fixture, not a capability: `/v1/capabilities` answers `engineBackend: scripted`, derived
  from what is resident (`EnginePool.loadedBackendKind()`, never a build trait), and
  `scripts/eval/run.sh` reads that field and refuses to score the run.
- `scripted-model` is resolvable while a script is loaded and stays out of `/v1/models` — a list a
  client routes by must not gain a model that cannot load.
- Nothing is prewarmed (`prewarmDefaultModel` returns early) and nothing claims reuse: `.done`
  carries no `cachedPromptTokens`, so `usage` publishes no `prompt_tokens_details`.
- A script's defaults are part of its contract: `Script` decodes with `decodeIfPresent` (the
  DTO rule in `Handlers/AGENTS.md` applies to a script body too).
- Gates: `ScriptedEngineTests` for the producer, probe 37 for the wire, and CI runs probe 37 on
  every push from the headless-serve smoke step.

## Verification in this subtree
- Sandbox route compiles it without escalation; Metal suites self-skip on
  `MTLCreateSystemDefaultDevice() != nil`; full suite + live `serve` need escalation.
- A sudden `CompileMetalFile` failure here is a stale shader node + unwritable module cache, not a
  regression: one unsandboxed build fixes it. Do not revert engine code to "fix" it.
- Claims here carry `<!-- claim: id OP N :: command -->` instruments; the docs gates that re-ran them retired 11-16 — re-run one when you touch what it counts.
<!-- claim:coreai_engine_files>=14 :: ls Sources/ocoreai/Engine | grep -c '^CoreAI' -->

## The two lanes, and where each line lives

- MLX lane: `_runInferenceWithMessages()` → `ChatSession` (session pool, guided generation,
  `toolDispatch`); `KVCacheRuntime`
  `.turboQuant`/`.affine`, `ThinkingBudget` on the std and MTP lanes.
- MTP lane: `generate(mtpDrafter:)` bypasses `ChatSession`; tool calls are collected, dispatched and
  published per iteration via `ToolResultPublisher`, aligned with upstream
  `MTPSpeculativeTokenIterator`.
- Reasoning is split upstream on both `Generation` lanes since lm #563, so the engine routes
  `Generation.reasoning` to `reasoning_content` and holds **no local emitter on either Generation
  lane** — one survives only where a lane reads raw tokens (FM snapshots, think-then-call phase 1).
  Cites: `docs/agent/engine-line-cites.md`.
- Sampling: `CompositeSampler.swift` is the one CPU fallback (`argmax` at temperature 0, seeded multinomial above); Generation lanes sample inside upstream.
