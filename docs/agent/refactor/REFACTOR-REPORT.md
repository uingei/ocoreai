# ocoreai aggressive refactor — round 1 and real-baseline evidence report

## Verdict

This round is **not a completed full-project rewrite and does not claim the requested performance
targets**. The verified product changes are a channel-shift toast concurrency fix and serialized model
parameter auto-save, both with regression tests.
The follow-up measurement adds a real-checkpoint baseline, not an optimization result. The remaining
work is evidence collection and bounded follow-up, not a claim that 70% memory reduction, 90% startup
reduction or 200% speedup was achieved.

## What changed

- `AppState.onThermalPressureEvent` now owns a cancellable dismissal task and a generation counter.
  An older timer cannot clear a newer toast, and the event callback no longer sleeps for three seconds.
- `AppStateChannelShiftToastTests` covers the stale-dismissal race and callback latency. The test-only
  delay seam keeps production dismissal at three seconds.
- Toast task/generation bookkeeping is marked `@ObservationIgnored`, so scheduling or dismissing a task
  does not become a presentation-state observation. This is a structural cleanup, not a measured speed claim.
- `ModelParamsView` now cancels and chains pending auto-save tasks, snapshots each edit, drains explicit
  Reset/Save actions, and drains without cancellation when the editor disappears.
- `HeadlessRuntime.shutdownCeilingSeconds` is `nonisolated`, so the detached shutdown watchdog no longer
  captures a MainActor-isolated static property.
- `feature-inventory.md` records the GUI, 38-route HTTP catalog, CLI/ACP/MCP, persistence and multimodal
  surfaces for regression comparison.
- Raw benchmark and historical visual evidence is retained in this directory. Earlier exploratory
  benchmark files are not mixed into the paired A/B table below.

## Performance evidence

### Paired scripted HTTP/SSE lane

Both artifacts use five repeats, the same scripted fixture (512 prompt tokens, 1664 declared generated
tokens), and assert identical streamed bytes plus declared usage. This lane has zero model weights; its
`tok_s` is plumbing overhead, **not model throughput**.

| Metric (median) | Baseline | Current worktree | Change | Reading |
|---|---:|---:|---:|---|
| `tok_s` | 70,643.424 | 69,807.196 | -1.18% | No speedup demonstrated |
| `ttft_ms` | 7.596 ms | 7.749 ms | +2.01% | Slightly slower in this sample |
| `req_latency_ms` | 19.512 ms | 19.401 ms | -0.57% | Small sample; not a performance claim |

Raw artifacts: `ab-baseline-scripted.json` and `ab-current-scripted.json`. Both correctness flags are
`true` in both artifacts. The artifacts' recorded dirty-path count describes the tree at the time of
that run, not the current worktree.

### Real checkpoint baseline — `b43ad935`

`real-baseline-b43ad935.json` uses the local `LiquidAI/LFM3-1.7B-MLX-4bit` weights, a fixed prompt,
`temperature=0`, no tools, unique session IDs and three repeats per lane. After warmup the server
reported `engineBackend=mlx` and `tokenizerBackend=real`; every request returned HTTP 200, content was
`OK`, usage was 670 prompt / 18 completion tokens, and the three streamed contents were identical.

| Metric (median of 3) | Result | Samples |
|---|---:|---|
| Non-stream round trip | 308.534 ms | 214.959, 367.703, 308.534 ms |
| Stream TTFT | 150.520 ms | 150.520, 164.955, 146.951 ms |
| Stream round trip | 327.121 ms | 331.615, 327.121, 300.965 ms |

RSS was 50,944 KiB before warmup, 1,204,704 KiB after warmup, and 1,206,992 KiB after the samples.
This is a single-build, headless, no-tools baseline. It does not provide a paired before/after delta,
GUI memory measurement, or a model-independent throughput claim.

### Real checkpoint A/B — parent versus toast fix

`real-ab-b43ad935.json` alternates the parent binary (`5985e2f3`) and the toast-fix binary
(`b43ad935`) for two rounds, with the same checkpoint, prompt, three non-stream and two stream requests
per round, and a shared release metallib. Both arms reported `engineBackend=mlx` and
`tokenizerBackend=real` after warmup; all requests returned 200 and stream content was identical within
each run.

| Metric (median of the two round medians) | Parent | Toast fix | Delta |
|---|---:|---:|---:|
| Non-stream round trip | 222.514 ms | 242.229 ms | +8.86% |
| Stream TTFT | 148.945 ms | 149.661 ms | +0.48% |
| Stream round trip | 325.031 ms | 326.564 ms | +0.47% |

This is a limited sample, not a statistically powered regression verdict. It shows no performance win;
the non-stream difference must be re-measured before attributing it to the UI-only change. RSS after the
last sample was 1,249,808/1,248,608 KiB for the parent and 1,249,392/1,267,888 KiB for the toast fix.

### Startup and RSS baseline

`baseline-startup-rss-5985e2f3.json` contains three scripted headless runs, with no model download and
no GUI launch. Health readiness was 0.246–0.298 s (median 0.249 s); process RSS was 50,512–50,592 KiB
(median 50,528 KiB). There is no matching current-run measurement in this round, so no startup or RSS
delta is claimed.

### Requested targets

| Requested target | Evidence available now | Verdict |
|---|---|---|
| Memory occupancy -70% | Headless model-loaded RSS baseline exists; no model-loaded GUI/current comparison | Not verified |
| Startup/load time -90% | Baseline headless readiness only; no current or GUI comparison | Not verified |
| Runtime speed +200% | Real LFM3 baseline and a limited parent/current A/B exist; no optimized-build win | Not verified |

No optimization is being declared successful without a same-environment measurement.

## UI comparison

A current HEAD before/after UI pair was not captured. The two PNGs in this directory are historical
references, not a valid before/after comparison:

- `historical-ocoreai-window-2026-12-18.png`
- `historical-welcome-firstscreen-2026-12-05.png`

Accordingly, this round makes no visual-quality or layout-improvement claim. A real comparison needs
the same window size, theme, locale, dynamic-type setting and app build for both captures.

## Regression and build evidence

- `make test FILTER='AppStateChannelShiftToastTests'` → 2 tests / 1 suite passed after the final test
  edit.
- `make test FILTER='AppStateChannelShiftToastTests|UIFocusDisciplineTests|DashboardHealthHonestyTests|PerceptionLeverHonestyTests'`
  → 30 tests / 4 suites passed.
- `make test FILTER='ModelParamsAutoSaveTests'` → 4 tests / 1 suite passed, covering rapid edits,
  in-flight ordering, non-cancelling drain, and drain during a newer edit.
- The combined UI/session/toast/auto-save filter → 71 tests / 7 suites passed.
- `make test FILTER='HeadlessServeModeTests'` → 7 tests / 1 suite passed, including a `@Sendable` closure
  compile-time check for the shutdown ceiling.
- `scripts/probes/37-scripted-engine-wire.sh` → 55 passed, 0 failed; normal headless boot/wire/SIGTERM
  shutdown completed. The 35-second force-exit watchdog itself was not waited out.
- `make format-check` → pinned swift-format 603.0.0, zero files reformatted.
- Final release build `/tmp/ocoreai-autosave-release.log` exited 0 (229.24 s; existing compiler warnings
  remain). The final full run `/tmp/ocoreai-refactor-full-test-console.log` reached 3931 tests / 696
  suites with one failure: `InspectUIClientLiveTests` could not read the expected live AX coordinates
  while the foreground was `loginwindow`. This is recorded as an environment/live-AX failure, not hidden
  or claimed fixed; the other tests in that run passed.

## Unresolved work and next acceptance gates

1. Use `real-baseline-b43ad935.json` and `real-ab-b43ad935.json` as references; repeat the paired runs
   with more rounds after an actual optimization, and report TTFT, token throughput, end-to-end latency
   and memory separately on the same host.
2. Capture current GUI before/after screens and run the live AX/window checks in a foreground app
   session. Do not substitute the historical PNGs.
3. Extend the model-loaded RSS measurement to GUI and leak/retention behavior before attempting a 70%
   reduction or deleting engine components.
4. Verify the auto-save fix in a live GUI session. The deterministic seam covers task ordering and drain
   behavior; it does not prove every engine-pool interleaving or replace a live product check.
5. Resolve the live-AX failure by rerunning it with a real foreground app session; do not weaken the
   assertion or call the full regression report green while it remains red.

The next round should start from these measurements, not from an assumption that the existing architecture
or the current toast change is optimal.
