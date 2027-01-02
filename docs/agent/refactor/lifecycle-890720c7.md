# Semantic-index shutdown lifecycle — scoped evidence

## Verdict

This is a cold correctness fix, not a performance optimization. The parent binary crashes in the
reproduced scripted shutdown race; the patched binary drains the accepted semantic-index work and
exits cleanly. No memory, startup, or model-throughput target is claimed.

## Root cause and fix

- `SemanticSearch` now owns background index tasks and drains them in `shutdown()` before releasing
  the embedding service.
- `EmbeddingService` refuses new loads after shutdown and waits for its accepted load before
  clearing the container.
- Non-stream `persistConversation` is awaited by the request instead of being started in an
  unowned outer `Task`; only the semantic index remains background work.

## Reproduction

The same scripted fixture (`/tmp/ocoreai-ab-fixture.json` at measurement time), five non-stream
requests, then SIGTERM after 10 ms, was run in five alternating parent/current rounds. Each arm used
an isolated data directory, port, and the shared release metallib.

| Arm | Exit codes | Shutdown complete | Embedding before shutdown complete |
|---|---|---|---|
| Parent `890720c7` | `-11, -5, -5, -5, -11` | logged, but process crashed afterward | yes |
| Patched current | `0, 0, 0, 0, 0` | yes, 5/5 | yes, 5/5 |

Raw evidence: `lifecycle-890720c7-ab.json`. The parent produced five new diagnostic reports; the
patched arm produced none.

## Tests and build

- `make test FILTER='EmbeddingLoadCoalescingTests|PostTurnIndexBatchingTests'` → 5 tests / 2 suites
  passed, including the detached-persistence red sample.
- `make test` → 3949 tests / 700 suites passed on the final run. An earlier run had one unrelated
  `SleepSteerWakeTests` timing failure (4850 ms versus the 3600 ms bound); its isolated rerun passed
  17 tests / 5 suites, and the following full run passed.
- `make format-check` → pinned swift-format 603.0.0, zero files reformatted.
- `swift build -c release` completed successfully; existing compiler warnings remain.

## Performance lane — no optimization verdict

Five alternating rounds, five stream and five non-stream requests per arm per round, used the same
scripted fixture and asserted streamed bytes and declared usage. These are HTTP/SSE plumbing
measurements, not model throughput. The parent-first ordering and ordinary Apple Silicon thermal
variation are not controlled strongly enough for a speed claim.

| Metric (median of round medians; range) | Parent | Patched current |
|---|---:|---:|
| `tok_s` | 60118.774 (59016.336–60805.934) | 60863.298 (59949.293–61017.757) |
| `ttft_ms` | 11.492 (11.083–11.929) | 11.088 (10.897–11.589) |
| `req_latency_ms` | 26.568 (24.196–28.408) | 24.911 (24.575–26.930) |

Raw evidence: `lifecycle-890720c7-performance.json`. All benchmark requests and correctness checks
completed; this is not evidence for the requested 200% runtime target. A live-weight, thermally
controlled ABBA lane is still required for any performance claim.

## Residual boundaries

- The 30-second `OcoreaiEngine.stop` timeout catch has not been fault-injected. This report does not
  claim that timeout path is safe or that every possible wire embedding is drained.
- The reproduction covers scripted headless semantic indexing, not GUI/AX, a real ACP subprocess,
  or the CoreAI lane. This host is macOS 26.6.2; `coreai-models` requires macOS/iOS 27.
- No live-weight throughput, memory, or startup comparison is included here.
