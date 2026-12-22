# Scaffold ablation: does the injected `## Reasoning Protocol` earn its prompt window?

Pre-registered 12-22 **before any arm ran**, in the shape `text-ablation/PREREGISTRATION.md` fixed
for the corpus question. A threshold edited after a score is visible is a moved goal post.

## The claim under test

`MessageBuilder` Phase 7 appended a task-shaped scaffold (`## Reasoning Protocol`,
`## Code Protocol`, `## Calculation Protocol`, …) to the system message of **every** turn, on every
face (GUI fast path, both `/v1/chat/completions` routes, `/v1/messages`), chosen by
`ComplexityAnalyzer` (a keyword classifier) and nudged by a `ThinkingBudget` multiplier whose only
input was `ThinkingTelemetry`'s heuristic quality score — computed from the turn's own finish reason
and output length, and fed back into the band. A closed loop with no outside signal.

Its **cost** was measured 12-08 (open-items § the `completion_tokens` row): +82 prompt tokens for
`.code`, +59 for `.math`, +42 for `.json`, on the wire's own `count_tokens`. Its **benefit** has
never been measured on any checkpoint, by any arm, in any round: `git log -S scaffold -- CHANGELOG.md`
is empty, and the only tests over it (`ReasoningScaffoldTests`, `ComplexityAnalyzerTests`) asserted
the injection happens, never that it helps. This round prices the benefit side.

## Conditions

One variable: the presence of the injected text. `binary` differs by exactly this round's diff, so
the two arms' `# conditions` lines may differ in that field alone — every other field (model, task
digest, tools digest, temperature, approval, host) must match, and the analysis refuses if not.

| arm | binary | what it sends |
|---|---|---|
| `A` | HEAD, unmodified | the scaffold, as shipped |
| `B` | HEAD + Phase 7 deleted (Phase 7 and `ComplexityAnalyzer`/`ThinkingBudget`/`ThinkingTelemetry` removed) | the same prompt with no injected protocol |

Checkpoint `LiquidAI/LFM3-1.7B-MLX-4bit` (the owner-designated 11-30 baseline), default 45-task set,
the default 6-tool surface, temp 0, approval `auto`, k=3 per arm, run interleaved A,B,A,B,A,B.

## Decision rule, frozen at write time

Paired on task id across the 3×45 = 135 pairs per arm; McNemar exact on the discordant pairs.

- **Delete** (this is what landed) when arm B's pass count is not below arm A's, or when it is below
  but the exact McNemar p ≥ 0.05 — the scaffold has no measurable effect at this tier for the tokens
  it costs, and the cost is paid by every consumer including ones that never asked.
- **Keep** only when arm A wins with exact McNemar p < 0.05. Then the row closes as measured-and-
  earned, the deletion is reverted, and the surviving code owes a per-band cost statement.
- Anything else (a crash class, an unrunnable arm) is not a verdict: the row stays open, the
  deletion does not land.

Reasoning tokens stay bounded either way — that is upstream's `ThinkingBudgetProcessor`, reached by
`GenerationComponents.applyingThinkingBudget` (`Engine/EngineInferenceSupport.swift`), untouched here.
