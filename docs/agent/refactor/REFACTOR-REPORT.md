# ocoreai aggressive refactor — round 1 and real-baseline evidence report

## Verdict

This round is **not a completed full-project rewrite and does not claim the requested performance
targets**. The verified product change is a channel-shift toast concurrency fix with regression tests.
The follow-up measurement adds a real-checkpoint baseline, not an optimization result. The remaining
work is evidence collection and bounded follow-up, not a claim that 70% memory reduction, 90% startup
reduction or 200% speedup was achieved.

## What changed

- `AppState.onThermalPressureEvent` now owns a cancellable dismissal task and a generation counter.
  An older timer cannot clear a newer toast, and the event callback no longer sleeps for three seconds.
- `AppStateChannelShiftToastTests` covers the stale-dismissal race and callback latency. The test-only
  delay seam keeps production dismissal at three seconds.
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
| Runtime speed +200% | Real LFM3 baseline exists; no paired optimized build or throughput delta | Not verified |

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
- `make format-check` → pinned swift-format 603.0.0, zero files reformatted.
- Final release build `/tmp/ocoreai-refactor-release.log` exited 0 (191.57 s; existing compiler warnings
  remain). The final full run `/tmp/ocoreai-refactor-full-test-console.log` reached 3931 tests / 696
  suites with one failure: `InspectUIClientLiveTests` could not read the expected live AX coordinates
  while the foreground was `loginwindow`. This is recorded as an environment/live-AX failure, not hidden
  or claimed fixed; the other tests in that run passed.

## Unresolved work and next acceptance gates

1. Use `real-baseline-b43ad935.json` as the reference and run paired builds after an actual optimization;
   report TTFT, token throughput, end-to-end latency and memory separately on the same host.
2. Capture current GUI before/after screens and run the live AX/window checks in a foreground app
   session. Do not substitute the historical PNGs.
3. Extend the model-loaded RSS measurement to GUI and leak/retention behavior before attempting a 70%
   reduction or deleting engine components.
4. Source inspection shows one uncancelled 500 ms auto-save task per `ModelParamsView.autoSave()` call.
   The previously explored coordination was rolled back; no deterministic reproduction or fix landed in
   this round, so the race remains open and is **not** claimed fixed.
5. Resolve the live-AX failure by rerunning it with a real foreground app session; do not weaken the
   assertion or call the full regression report green while it remains red.

The next round should start from these measurements, not from an assumption that the existing architecture
or the current toast change is optimal.
