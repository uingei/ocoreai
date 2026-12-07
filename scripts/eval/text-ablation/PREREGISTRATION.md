# Text ablation: does the instruction corpus earn its prompt window? (pre-registered 12-07, before any arm ran)

Pre-registration rule: this file is written and committed **before** any arm leg runs, and the prune
thresholds below are frozen at write time. A threshold edited after a score is visible is a moved goal
post (`autoloop-protected.txt` exists because this repo already had that accident once: a run that lost
13 tasks to an engine outage was averaged in and McNemar reported p=0.0032 for a change that had none).

## Question, and what this instrument can and cannot reach

Owner directive 12-07: audit the agent-facing text corpus, convert what is mechanically enforceable into
code, and **prove empirically which text earns its context window**. This file fixes how "earns" is
measured before any number exists.

What the instrument reaches: the **engine's own agent lane** (the board's `/v1/chat/completions` turns on
`LiquidAI/LFM3-1.7B-MLX-4bit`, the 12-05-ruled eval baseline) — the surface `WorkspaceContext.buildSection`
injects `<workspace>/AGENTS.md` into, ahead of the base prompt.

What it does **not** reach, stated so no reader over-quotes it: the corpus's other reader is a strong-model
harness reading the same file outside this repo (Claude Code / pstack). A 1.7B checkpoint's board verdict is
evidence about the injected corpus, not a verdict about that reader's need. Bucket-1/bucket-2 prose (a
claim that restates code, or a claim a gate enforces) is deleted on the classification's own authority
regardless of any arm; the arms decide what is left.

Prior art consumed, not repeated: the four-arm k=3 table in `scripts/eval/README.md` § The docs arm
(gemma era, 39 tasks) measured **bytes and seat** — injection cost ~13 pp (p=0.0003), size beyond 2.4 KB
not separable, presence free (p=0.51) — and stated outright "nothing about the corpus's *content* is
measured here". This round measures content arms on the current baseline checkpoint. All prior numbers are
a different checkpoint and a different task set, so no arm here re-uses them as a control.

## Conditions (each leg states its own `docs` digest; `docs` is a SURFACE field in `_conditions.py`)

| arm | doc | bytes (filled at write time) | what it claims |
|---|---|---|---|
| `none` | no doc | 0 | floor: what the checkpoint does with no corpus at all |
| `A-full` | `arms/A.md` = `git show HEAD:AGENTS.md`, verbatim | 18 215 | the corpus as it stands |
| `B-domain` | `arms/B.md` = the prune candidate (judgment claims only, compressed) | see file | the corpus after buckets 1–2 move into gates |
| `C-minimal` | `arms/C.md` = identity + build/test commands + the two invariants in one line each | see file | the smallest text that could plausibly work |

`A.md` is a byte snapshot taken from the commit, so a later working-tree prune cannot rewrite what `A` meant.

## Tasks (2, chosen before running, verbatim objects from the protected `tasks.json`)

`tasks-text-ablation.json` holds `make-failing-test-pass` (the deepest slice: read → diagnose → edit →
run the verifier → stop only when green; verifier = `python3 -m unittest` prints `OK`) and
`edit-replace-all` (edit precision + blast radius: every `FOO`→`BAR`, nothing else changed; verifier =
exact file bytes). Both verifiers read the **workspace**, never the model's prose, which is the one thing
that makes a blinded grade honest here — `README.md` records a case where a judge model would have passed
two answers the workspace verifier correctly failed.

Why these two: they are where the prior round's three doc-harm mechanisms actually landed (narration
replacing action; an edit aimed at the wrong file; a tool call typed into the text channel), so the set is
sensitive to the thing under test rather than to general capability, and both sit in families the corpus
prose speaks to (editing rules, verification-before-claim). The rubric is the existing one: 1 point per
task, binary, workspace-verified. Stress test: `_verifier_selftest.py` (solved / untouched / fabricated
arms) runs inside every leg, before the model boots — a verifier that cannot fail is caught as a harness
bug, not scored as a model result.

## Amendment 12-07 (written after an instrument refusal, before any arm leg — no score was visible when this was written)

The 2-task set as first specified was **refused by the instrument**: `_verifier_selftest.py` (a protected
goal-post file) exits 1 on any scored set under 20 tasks — "a self-test over a near-empty set proves
nothing" — so the leg died before the server answered a single turn. The floor is right and it is not
bypassed: raising the set is the fix, and it also removes the granularity blind spot this file admitted
above (a 2-task scale moves in 50-point steps, so "+2 pp" could only ever bite as "win outright").

`tasks-text-ablation.json` is therefore **generated**, by `select_tasks.py`, never hand-listed: the two
headline tasks are forced in, the remaining 18 arrive by round-robin over all 11 `kind` families in
`tasks.json` file order, and every row is the protected `tasks.json` object verbatim (so its verifier and
reference solution are the ones `_verifier_selftest.py` already audits: solved / untouched / fabricated).
Selection is a script with a stated rule, so a later reader can re-run it and see that no task was picked
after seeing which arm it liked.

Everything else above stands unchanged: 4 arms, k=3, same binary/commit/checkpoint, the P1–P3 thresholds,
and the rule that a red premise floor is `not-measured`. Per-run pass-percent becomes 100 × passed/20, so
the 2 pp threshold is now finer than the scale's own grain — which was the point.

## Replication and isolation

- 3 fresh replicates per arm (`OCOREAI_EVAL_REPEATS=3`), each leg boots its own serve and the task loop
  wipes the workspace per task; temperature is the board default (0).
- One binary (`.build/release/ocoreai`, mtime newer than every tracked source — checked by run.sh itself),
  one commit, one tool surface, same checkpoint pinned by `OCOREAI_PROBE_MODEL`.
- **Stated deviation** from "clean commits that differ only in the text under test": the arms move exactly
  one field, `docs`, via `OCOREAI_EVAL_DOCS`, instead of committing four doc variants to `main`. This is
  strictly fewer variables than four commits (identical bytes everywhere else, including the binary), and
  `docs` exists as a first-class condition field for exactly this experiment. Per-arm commits would also put
  three dead doc variants in the repo's history, which the corpus audit is trying to reduce.
- Premise floor per leg: every turn's `systemChars` must be ≥ the arm doc's own bytes (run.sh's existing
  floor). **A leg whose floor is red is `not-measured`, never a loss.**

## Prune rules (frozen now; "the larger set" = the arm with more injected bytes)

Scale: per-run pass-percent = 50 × tasks passed ∈ {0, 50, 100}; an arm's headline = median over its 3
replicates. Paired secondary: `_repeat_stats.py --a --b` exact McNemar on the task-level verdicts.

- **P1 — root vs minimal.** Delete the full root's surplus down to the `C-minimal` shape for the engine
  lane unless `median(A-full) ≥ median(C-minimal) + 2 pp` and the paired discordants favour A (b > c).
- **P2 — prune survival.** Adopt `B-domain` as the surviving corpus unless
  `median(A-full) ≥ median(B-domain) + 2 pp` with b > c. A tie deletes the larger set (the burden is on
  the text, as instructed).
- **P3 — floor.** If no injected arm beats `none` by ≥ 2 pp, the default answer for checkpoints of this
  class is inject-nothing, and every remaining question about corpus content is an owner call, not a
  measurement claim.
- **Granularity, stated up front:** with 2 tasks the scale moves in 50-point steps, so "+2 pp" can only
  ever bite as "must win outright". That is a property of the tiny set the directive asked for (1–2 tasks)
  and it is written here rather than discovered afterwards; a win that shows up as 1 discordant pair is
  reported as direction, never as proof, this house's standing 1:1-pairing rule.

## Leak audit (which files were actually opened vs sitting in the prompt)

`leak_audit.py` reads each leg's server log and traces and lists every file path the agent *touched* via a
tool call, then reports, per corpus file named or linked anywhere in the injected doc: opened in ≥1 leg /
never opened. A doc that routes the reader to 14 read-on-demand files and never has one of them opened
across 12 legs is reporting text that earns nothing for this lane — that is the measurement, not an
inference from byte counts.

## Blinded grading

`judge_blind.py` builds, per leg, an artifact bundle containing only: the task prompt, the resulting
workspace file bytes, the agent's final answer — with branch names, SHAs, paths, arm labels and run notes
stripped, and the arms shuffled. The judge is **a different checkpoint from the actor**:
`mlx-community/Qwen3.6-35B-A3B-4bit`, asked for a 0–10 rubric score per case, graded after every board leg
finishes (the single-instance lock keeps the two servers apart; the judge serve is booted only once the
board is down). Judge output is a **secondary** signal, reported as agreement/disagreement with the
workspace verifier; where they disagree the verifier stands, because README already measured that this
class of judge passes fabricated success prose. The judge is never the prune rule's input.

## Not-measured and stop conditions

A leg is `not-measured` (recorded, excluded from medians, loudly printed) when: the server exits during
boot, the premise floor fails, the model is not the pinned one, or a task errors inside the harness rather
than the model. Two or more not-measured legs in one arm voids that arm rather than thinning it to one run.

## What the round owes back

Scorecard (arm × replicate × task), the never-opened list, the mechanism behind any loss read off traces
(not inferred), the deletions P1–P3 authorize actually performed, and every recurring failure mode turned
into a check rather than a new paragraph.
