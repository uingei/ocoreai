# Live probes

Executable evidence about the HTTP surface (AGENTS.md invariant 1). They fix the
failure they were born from: live findings were throwaway scripts in temp dirs, so no measurement
outlived the session that made it.

`V1EndpointCatalogTests` and friends pin the wire at **compile time**. These probe a **running
server** — the only place a registered route can still 404 (middleware, ordering, a throwing handler).

## Running

```bash
swift build --scratch-path .build-clt --disable-sandbox   # or: make build
bash scripts/probes/run.sh            # all probes, each boots its own server
bash scripts/probes/run.sh 02        # just one
```

**Needs a real Metal device — except 37**, which loads no model by design, and except **38 §1** /
**39 §1–§1b** / **40 §1**, which are contract tiers written to run without weights; 39 §2 and 40 §2 run the
measured lane when a checkpoint and a working engine are present and print their own reason when they are not.
**62** loads no model either — it drives `ocoreai acp` on the scripted lane over stdio.
**41** needs Metal but no weights — it boots the binary inside a `.dmg` — and it is the one probe whose
input is an artefact rather than a tree: with no `dist/ocoreai-*.dmg` and no `$OCOREAI_ARTIFACT_DMG` it
fails with the remedy, because a green that never had a subject proves nothing.
Inside the agent sandbox MLX logs
`[metal::load_device] No Metal device available`, the engine never reaches ready, and every
probe fails at boot. That is the harness, not a regression — run them unsandboxed, the same
route `make test-clt` uses (see `docs/agent/build-gate-reality.md`).

Each probe boots its own `ocoreai serve` on an OS-assigned free port, so runs are
repeatable and never ride on a GUI instance that happens to be open. Runtime is dominated by
model load — except probe 37, which runs the wire against a replayed script with nothing resident
(`bash scripts/probes/run.sh 37` decides a contract claim in seconds, in the sandbox tier). Three
probes have a CI seat and run on every push from the `Build & Test (macos-26)` leg — `37`
(scripted-engine wire), `38` (§1 `reasoning_effort` honesty, which needs no checkpoint) and `39` (it
executes `skills/ocoreai/SKILL.md` marker by marker against the served wire) — as one step each, run by
`scripts/probes/ci-step.sh`. They were ONE step until 10-29, when that step spent its whole 600 s bound
and the only annotation was "timed out after 10 minutes": a shared bound names the step and never the
probe, and the log that says more sits behind a token. Split, the runner's own per-step duration is the
diagnosis (this host: 37 = 2 s, 38 = 10 s, 39 = 25 s; the runner's first green run 10-29: 4 / 3 / 7 s —
the gap is the checkpoint tiers, which do not run there because no weights are resident, and
`ci-step.sh` now republishes each probe's passed/failed/measured/known-open line as an annotation so a
runner green cannot be read as more than the tiers that ran), each bound is its own verdict, and a
failure publishes the probe's words as annotations. The pin/cleanliness premise is read by walking up
from the binary to its build dir, and `SourcePackages` counts as `.build` — otherwise an Xcode-built
product (the runner's) would excuse the pin instead of checking it.

## What is here

Each entry below is one probe's contract: the question it asks, then every assertion it
makes. A clause that stops being asserted turns into a probe that passes for the wrong
reason, so this list is what to read when a probe goes quiet. Round-by-round forensics for
each defect named here lives in `CHANGELOG.md`, at the dated round that found it.

- `01-prefix-accounting.sh` — Does a session-pool HIT actually save a prefill, and does the server admit whether it did?
Fails when: the wire claims `cached_tokens > 0` that the engine did not deliver, a HIT turn goes unaccounted, the dedupe path was never exercised, or `prefixReuse` / `reuseRefusals` on `/v1/models/:model/kv-cache` disagree with the measured turns (including which rule refused a warm session, and the cold turn whose head was already resident in another
    conversation), or the engine's `Prefix cache reused C of T` line disagrees digit-for-digit with that same turn's `cached_tokens`/`prompt_tokens` (the whole-vs-part tie that stayed silent for exactly as long as the wire published the prefilled suffix under the prompt's name), or one streaming turn's `prompt_tokens` and the `/metrics` prompt counter move by
    different amounts (§E: the wire was accounted while the counter was not, so cost and capacity were read from a number ~36x too small)

- `02-count-tokens-shapes.sh` — Can OpenAI *and* Anthropic clients size a request here?
Fails when: any spec-legal shape 400/404s, an unlabelled count, same-text shapes disagreeing on one endpoint, the pre-flight counting **less** than the caller's own bytes (it sizes the assembled request, not just the payload), the `system` block dropping out of either endpoint's count, or a malformed body answering 200/500

- `03-capabilities-models-consistency.sh` — Does the discovery surface answer when a client follows it?
    The probe boots with a workspace it seeds to overflow the project-instruction byte cap, so the one row
    that tells a caller whether *its own instructions* arrived intact is measured under the condition it
    exists to expose, not on an empty chain that would pass by finding nothing.
Fails when: the endpoint index is thin or lists a route the live server 404s, a "ready" model rejects `/v1/count-tokens`, a model row re-publishes the retired `contextLength` alias beside `max_model_len`, a model/capability row omits `vlm`/`available`, `instructionBudget` leaves `/v1/capabilities` or disagrees with its own `docs[]` rows (a counter off its rows, `injectedBytes` off their sum, bytes over `maxBytes`), the seeded overflow stops reading as one `truncated` plus one `dropped` doc with exact `bytesTotal`/`bytesInjected`, a `label` is not rooted at `<root>/`, or a doc row carries an absolute path onto this public endpoint. Red-sampled 10-28: reporting the dropped doc as `whole` turned it red on the first assertion

- `04-multimodal-honesty.sh` — Does "can see / can hear / can speak" survive contact with the OS?
Fails when: the status payload publishes verdicts without the permission/device facts behind them, a capture leg returns `success:true` with no bytes, a capture response answers without `cache-control: no-store` (its body carries the frame/sample itself), a capture request blocks on a TCC dialog, empty text reports a successful speak, or a `vlm:true` model fails to answer an inline PNG

- `05-hearing.sh` — Does hearing survive contact with the OS, over the wire?
Note: — and does the server hold its own `ready` verdict to its word?
Fails when: any refusal for speech arrives as a 500 or without `error_code`/`remediation`, the status payload claims `transcriptionStatus` without the `hearing` block behind it, `transcriptionStatus` and `hearing.verdict` disagree, a `ready` verdict is not backed by `probe: ok`, the two accepted body shapes answer differently for the same bytes,
    `response_format: text` answers as JSON, a remote `url` is fetched instead of refused, the endpoint index omits the route, or `--probe-hearing` claims success it did not measure

- `06-chat-audio.sh` — Does `/v1/chat/completions` hear the `audio_url` it accepts, or drop it?
Fails when: HTTP 200 without `audio_input` on a request that carried audio (the silent drop), a refusal without `error_code`/`remediation`, a payload fault answered 503 instead of the 400 the shared status table assigns it, a refusal costing model work, stream and non-stream answering the same audio turn differently, the answer not echoing an utterance the
    disclosure claims was transcribed, or the endpoint index being silent about what happens to `audio_url`

- `07-anthropic-blocks.sh` — Does `/v1/messages` honour, or blank, the content blocks a real SDK sends?
  Includes a tool search's result: a `tool_reference` nested in a `tool_result` must reach the model
  or be refused by name, never billed into a prompt and dropped on the way in.
Fails when: a spec-legal block array answering 200 while the prompt WHOLE (`input_tokens + cache_read_input_tokens`, arms nonce-isolated) sits at or under the plain-string baseline (the turn was blanked), a refusal that does not name the block type, `[{type:text}]` itself failing, a 200 with empty content next to an image, or a run whose baseline is unusable (it aborts instead of issuing verdicts built on a missing
    premise)

- `08-video-honesty.sh` — Does `/v1/chat/completions` see the video it accepts, keep the bytes its transcript cites, and name what it cannot open?
Fails when: a clip answered 200 without naming its colour or without a prompt-token jump (accepted but never seen), the first plain-text turn after a video turn failing (the transcript cites bytes that were deleted at request end), the spool empty while a live conversation still cites the clip, or a media part naming a missing file answered 200 or 5xx
    instead of 4xx with `error_code` + `remediation`. A 5xx is never counted as an honest refusal — the first version of this file did exactly that and reported PASS on a broken server

- `09-malformed-request-honesty.sh` — Can one bad number in a request body kill the server?
Fails when: a negative or out-of-range `max_tokens`/`temperature` traps the process, or a payload fault answers 5xx/200 instead of the 4xx the shared status table assigns it, or the error omits the offending field

- `10-sampling-knob-delivery.sh` — Does the engine actually do what the accepted sampling knobs say?
Fails when: a knob is decoded, cascaded and logged yet changes nothing measurable in the output — accepted, and dead on the last hop into the engine

- `11-tool-call-delivery.sh` — Does a declared tool come back as a call the client can run?
Fails when: `tools[]` yields prose instead of `tool_calls`, declaring a tool costs the answer (forcing gated on presence), `tool_choice:"none"` still calls, SSE and JSON disagree, or `toolCallDelivery` says `parsed` without evidence naming the tool

- `12-json-mode-delivery.sh` — Does `response_format` deliver JSON with something inside it, with and without `tools[]` on the same turn?
Fails when: `json_object` fails to parse or disagrees with `json_schema{"type":"object"}`, a schema naming required keys returns none, a caller that pins zero properties stops getting `{}`, or §6's own control collapses —
    the ask must still deliver its keys with tools removed, otherwise §6 blames the crossing for what grammar alone broke. §6 is `probe_fail`, not xfail: the keys arrive 3/3 with the tools still
    declared, on both shapes, the same rate the identical prompt reaches without them — and that ordering was chosen from four measured candidates, since envelope-first lost the answer 0/3, an `anyOf` of both channels
    finished after one brace, and no grammar fenced the JSON in ``` so nothing downstream could parse it. §7 holds the half no ordering can give: a turn that must read a file before answering cannot emit the call under a
    JSON grammar, so 200 comes back with schema-valid integers the file never stated (fixture says 47 by 13; answers said 10/10, twice ran the digits out to `finish=length`). §5 splits by prompt, not by run — 3/3 close
    on one ask, 3/3 run to `finish=length` with a 126-character repeat run on the other.

- `13-anthropic-tool-delivery.sh` — Does the Anthropic face deliver what its wire promises — a call, a result continuation, thinking, the same prompt the OpenAI face sends, a steer, and the shape it was asked for?
Fails when: a demanded call arrives as `end_turn` prose instead of a `tool_use` block (id/name, `input` as an object); the SSE stream opens a block without naming it or leaks the call dialect as text; `message_delta` carries no `tool_use` reason; a declaration without demand loses the answer; `tool_choice:{"type":"none"}` still calls; the shared
    `toolCallDelivery` gauge stays unmoved; `thinking` never reaches `InferenceOptions` (the assembly line must read `enableReasoning=on/off/default`) or `disabled` resolves to ON; `budget_tokens ≥ max_tokens` not refused by name; a `tool_result` turn that re-dispatches the call or ignores the result; the two faces assembling or reporting different numbers for
    one request; `count_tokens` drifting from `usage.input_tokens`; a queued steer swallowed on this face; one declared tool inflating the system message;
    `output_config.format` naming two required keys and the reply carrying neither, or the same schema spelled OpenAI's way on `/v1/chat/completions` agreeing with one face and not the
    other (the shape-free control is recorded so a reader can see how much of that line is the grammar and how much is the checkpoint)

- `14-parallel-and-terminal-word.sh` — Does a tool turn tell the truth about itself — how many calls it may run, whether the budget cut it, and which chunk is the last?
Fails when: `parallel_tool_calls:false` / `disable_parallel_tool_use:true` still delivers two calls; a turn the budget chopped says `tool_calls` instead of `length` (`completion_tokens == max_tokens`); an SSE delta carries a `finish_reason` or more than one chunk does; a delivered call ends with `stop`; OpenAI's nested `tool_choice` answers 400 `Coding key
    \`name\` not found.` while an unknown word answers 200; a refusal that does not name `tool_choice`. §7 pins that a turn obeys its own `max_tokens` even when the turn before it on the same session was grammar- or tool-constrained (regression pin for the pooled-session leak)

- `15-system-instruction-delivery.sh` — Does the caller's `system`/`developer` text reach the model on both faces, and does rewriting it invalidate the cache that was rendered without it?
Fails when: a ~1k-char `system` message that leaves `usage.prompt_tokens` at the no-system baseline (accepted, counted by the disclosure line, never delivered); `developer` costing different tokens than `system`; the two faces disagreeing on identical content by more than 8 tokens; the disclosure showing two system messages (`[system,system,…]`) or its
    `systemChars=` failing to grow with the client text; unchanged instructions not reusing the prefix (which would make the changed-instructions half vacuous); changed instructions still reusing the pooled session; or a cache dropped without its reason logged at info level

- `16-tool-declaration-duplication.sh` — Does one declared tool reach the model once, or twice — and who writes it?
Fails when: no `Tool prose <mode> for <model>` line at all (the load-time template measurement never ran); mode `injectedUnmeasured` on a loaded model (XFAIL with numbers); under `skippedTemplateRenders` any `## Tool: block(s) written > 0`, or the delivered `prompt_tokens` failing to grow ≥16 for a declared tool (the tool never arrived); under
    `injectedTemplateIgnores` zero blocks written (nothing declared it); the delivered delta failing to scale with the surface; or no `tool_calls` on the premise turn, which makes every later section vacuous. Measured 10-20 post-fix: 0 blocks written, +95 delivered tokens for one tool (+52 per extra tool). §5 adds the surface check: no `toolProse.mode` in the
    kv-cache payload, a mode outside the three-value vocabulary, a wire mode disagreeing with the log's mode, `templateRendersTools` arriving as an absent key rather than `null` when nothing was measured, or an empty `reason`. Measured §5 live: `toolProse.mode=skipped_template_renders`, `templateRendersTools=true`, agreeing with the log's
    `skippedTemplateRenders`

- `17-video-unpooled-lane.sh` — Does a server **with no session pool** still disclose the video it delivered?
Fails when: a turn on that lane naming the clip's colour with a prompt-token jump (measured 712 → 856) while `/v1/models` still reads `video_input=not_observed` — the record used to live inside the pooled release, which never runs here; also fails if the premise is false (log claims the pool enabled, or a second turn reuses a session via
    `cached_tokens`/`Session pool HIT` despite `OCOREAI_SESSION_POOL=0`), and if `delivered` arrives without evidence naming turns and parts

- `18-auth-surface.sh` — Does the `auth` column `/v1/capabilities` publishes match what the server actually enforces? Also the three header facts a route table cannot show: the credential rungs it reads (incl. Anthropic's `x-api-key`), the `WWW-Authenticate` a 401 owes, and that a browser `Origin` may not write.
Fails when: boots with keys ON and floors that premise first (a disabled middleware makes every refusal pass vacuously at 200), then certifies all 7 public routes answer keyless, all 27 key/admin routes refuse with 401, `GET /v1/perception` by name (401 keyless / 200 keyed — the router's own docstring called it "public" while it was never in
    `AuthRoutePolicy.publicPaths`), and `DELETE /sessions/:id` with a **user** key → 403 `adminKeyRequired` (never a silent 2xx); last, the public set measured on the wire must equal README.md's documented list. A route that never answered counts as a contradiction, never as "open"; red sample — adding
    `/v1/perception` to `publicPaths` fails 3 assertions (keyless 200, and README's 7 paths vs the wire's 8)

- `19-instruction-change-cost.sh` — When the caller's instructions change mid-conversation, are the new ones obeyed — and what does that cost?
Fails when: instructions A still obeyed after B is sent (the stale-instruction defect `instructionsMatch` exists to prevent), a same-instruction warm turn reporting `cached_tokens == 0` (the premise: without reuse there is no baseline to price), the wire's `cached_tokens` disagreeing with the number the engine logged for that conversation, or the changed
    turn claiming the whole prompt was reused when the old prefix described the old instructions— refuse-and-rebuild, priced at one full re-prefill (the owner-call in AGENTS.md § Open, with codex #53872's
    supersede-marker as the alternative)

- `20-download-path-traversal.sh` — Does a model id get to choose where the cache lives?
Fails when: a traversing `model`/`revision` not answering 400 with `error.param` naming the field and echoing the value; a refusal arriving as `text/event-stream` (the stream opened anyway, so the client's SDK already committed to a download); the path the id *would* have joined showing up on disk; a legal `org/name` being refused by shape (the fix must not
    eat real downloads); an SSE stream that emits no `data:` line; either pre-existing refusal losing the field it blames; or the server not answering `/health` afterwards. It also caught the defect it now gates: before the fix every body answered `400 Coding key \`useLatest\` not found.` — and the two "pre-existing validation" legs passed on that run, which
    is why every refusal leg here now asserts *which* field it blamed

- `21-sleep-steer-wake.sh` — Does input for *this* conversation end `clock.sleep`'s wait, does the injected text reach the model in that same turn, and does another conversation's input leave the wait alone? The timing verdict comes from `ocoreai.tool_results[0].duration_ms` (measured), not from the model's echo.
Fails when: a control turn that never spent its requested duration (without a real sleep, "the steered turn was fast" certifies nothing); a steer accepted with `queued_count>=1` while the turn still runs the full duration (no early wake); a steered reply missing `[mid-turn user steering]` (accepted but never delivered into the turn); `Sleep completed.` on a
    turn that was actually woken, or `interrupt` missing when the control proved the checkpoint echoes tool output; a steer aimed at a *different* session ending this session's sleep (cross-session wake — the same leak `SessionIsolationTests` closed on the pool side); `sleep` absent from `/v1/tools`; a `/v1/tools` scan that parsed fewer than 5 names (vacuous
    premise); or any response with `cached_tokens > prompt_tokens` (a breakdown larger than the whole it belongs to)
    or `ocoreai.tool_results` missing on a dispatching turn, or a `duration_ms` contradicting its leg (a wait reported short, a wake that never happened)

- `22-session-memory-identity.sh` — Does one `session_id` (and one Anthropic `metadata.session_id`) become one session in memory, does a message row hold its own tokens, and does a re-sent history get stored once?
Fails when: a conversation key splitting into a second `sessions` row (measured before the fix: 3 turns ⇒ 3 rows of `message_count=2`), the turns not accumulating in that one row, a user row costing more than its own content (before the fix: 34 characters stored as `token_count: 705` = the turn's whole prompt), or the session total exceeding 1.5× one
    turn's `prompt_tokens` — the signature of charging history again every turn against the 128k prune rule

- `23-lora-seam-honesty.sh` — Does one LoRA request take the box down, and does an id `/v1/models` advertises ever reach the engine?
Fails when: silence or a dead server on `/v1/models/evaluate` or `/v1/models/train` (before the fix legal datasets killed the process inside upstream `LoRATrain.loss`'s `model as! any LLMModel` — the trap, the file:line and the pin are in CHANGELOG); a refusal that does not name the
    capability it needs; a train stream that opens and then cuts without an `error` chunk; an SSE error carrying no message; the box not answering `/health`, or a normal chat turn losing its code word, afterwards. **Gated hard since the same session** (`HubReachability`): an unresolvable id must now be answered within 30 s — HTTP 404 when a hub said the repo
    is not there, HTTP 503 when a hub could not be asked, naming the id in both, and the 503 also naming both hubs plus the `HF_ENDPOINT` lever. Both legs refused at the hub ceiling with the code word alive afterwards; pre-fix the same probe carried two known-open silences. The
    residual stays xfail: nothing caches a failed resolution, so retrying a dead id re-pays the probe window (8 s → 8 s). The 1-token-sample rule is unit-pinned (`LoRASampleDomainTests`) because this box's checkpoint is refused earlier by capability — the probe says so rather than claiming it checked

- `24-hub-existence-gate.sh` — Does the hub reachability gate refuse only what it actually asked?
Note: The `.present` half of `HubReachability` cannot be measured against a real hub here (huggingface.co is a black hole on this host), so the probe stands its own stub hub — 200 for `/api/models/<repo>`, 404 for everything else — with `HF_ENDPOINT` pointed at it.

- `25-mcp-timeout-budget.sh` — Does an external MCP server's response budget equal the number this server publishes?
Note: `$bridge/status` must state 30s startup / 300s tool; `tool_timeout_sec:-5` must come back inside a second as JSON-RPC -32602 naming field + range + value sent (never a clamped number, never a wait); connecting a real stdio stub with `startup_timeout_sec:12` must make `$bridge/endpoint/list` publish 12 beside the untouched 300 — the ledger reads the
    budget the client was actually built with, so an override that stops reaching the engine shows up where an operator looks. Pre-fix, a documented 10s knob had zero consumers while the code enforced a hardcoded 15s in two places.

- `26-mcp-stderr-diagnosis.sh` — When an external MCP server fails, does this server say *why*?
Note: A stdio stub that writes a traceback and exits 3 must produce a `-32603` naming **both** the exit status and `ModuleNotFoundError`, with exactly one `stderr:` clause (the client wraps the error twice — a doubled clause is a bug); a stub that complains then hangs must say `did not answer within 2s` **and** carry its `address already in use`, so the
    two failure modes stay distinguishable rather than collapsing into "it failed"; `$bridge/endpoint/list` must still hold that evidence in `lastError` (the row the GUI reads after the response scrolled past); and a healthy stub must still connect, with `/health` and a chat code word alive afterwards — capturing stderr costs a behaving server nothing.
   Fails when: first the premise: the stub must record the existence request, or every later assertion is vacuous (`HF_ENDPOINT` ignored ⇒ unmeasured, not proven); then pass-through — with the hub answering 200 the answer may be a download failure (the stub holds no weights) but must not be the reachability refusal, and the box must still answer `/health`;
    then the flip — kill the stub, send the *same* id, and it must come back HTTP 503 naming that id inside 15 s. Two verdicts from one id, decided by what the hub said, not by how long the caller waited — the stub log shows `/api/models/<repo>` followed by `/revision/main?` and `/tree/main?recursive=true`
    (the request went through to the hub client), and the same id is refused in 0 s once the hub is gone.

- `27-edited-history-honesty.sh` — When a caller rewrites the past, does the answer come from the history it actually sent — and what does that turn pay?
Fails when: the replaced fact appearing in the reply after an edited resend (the leak `canReusePooledSession` refuses to answer from, and now the leak the KV trim must not reintroduce — until this probe it was a rule believed, not observed); an appended warm turn that reuses nothing (no baseline ⇒ "this edit costs X" certifies nothing); the edited turn
    re-prefilling everything (`cached_tokens == 0` — the fork or the reserve silently stopped working and only latency would notice); `prompt_tokens < cached_tokens`, or the edited turn claiming more reuse than the appended turn got (a breakdown larger than its whole); and either half of the ledger lying — `historyDiverged > 0` books a rewound turn as
    refused-and-rebuilt, or `prefixReuse` disagreeing with the usage field the client saw. The four-turn usage ladder and its pass count belong to the run, recorded in CHANGELOG. Pre-fix the same turn

- `28-single-instance-refusal.sh` — When another instance holds the lock, does the refused `serve` actually leave?
Fails when: instance B stays alive until someone signals it (a refusal the caller must kill is a hang wearing one), exits 0
    (a startup that never happened must not look clean to launchd), or its log omits the holder pid / `OCOREAI_ALLOW_MULTI_INSTANCE`.

- `29-engine-busy-429.sh` — When the engine is occupied, does the wire say 429 + `Retry-After`, or 500?
Fails when: the capacity refusal is a 500 `app_error`, lacks `engine_busy`/`rate_limit_error` or `Retry-After`, the turn in flight is
    disturbed, or a short overlap is refused instead of waited out. Leg 1 gates on the long turn's first SSE token: lock order is not
    HTTP arrival order.

- `30-repeated-prompt-delivery.sh` — Ask the same thing twice: does the second answer arrive?
Fails when: a one-token `.eos` turn lacks its `Degenerate generation` line (leg 4). Its run-to-run
    the collapse rate is explained: the prompt was not byte-identical across boots (probe 32);
    the numbers and the dead mechanism stories are in `CHANGELOG.md`.
- `31-client-abort-cancellation.sh` — When a client walks away mid-turn, does the engine stop?
Fails when: a turn whose client left still leaves a completion record with >8 tokens XFAIL-open until fixed:
    nothing detects disconnect (no HB liveness handle). Leg 1 = positive control.

- `32-prompt-byte-determinism.sh` — Same request, different boot: same prompt bytes?
Fails when: one shape yields more than one `promptHash` across boots (a Dictionary/Set or unsorted JSON
    reached the prompt), or declaring a tool changes nothing at all. No unit test can see this class:
    Swift fixes the hash seed per process.

- `33-mcp-required-byte-determinism.sh` — A tool whose server declares no `required`: same bytes, and a sorted list?
Fails when: the tool is not local (then no schema byte entered the prompt and any byte claim is vacuous), the
    declaration or `promptHash` differs across boots, or the synthesized `required:` is not name-sorted.

- `34-mcp-server-wire-conformance.sh` — Does the advertised `/mcp` face answer what the specs allow?
Fails when: a numeric JSON-RPC id is refused or echoed as a string, `tools/list` publishes tools without
    properties/descriptions, `tools/call` answers a success-shaped `{}` because params never decoded, a malformed
    call is not refused by name, or the box stops serving after MCP traffic.

- `35-kv-cache-residency.sh` — Does the KV byte figure the surfaces publish ever become real,
  and does admission learn its price from that measurement?
    Fails when: `/metrics` reads non-zero before any cache exists, stays zero after a 3K-token
    turn, disagrees with the endpoint's `residency.residentBytes`, reports a `bytesPerToken`
    outside 256..1048575, or after a turn has priced the model no reservation logs
    `@ measured <that price> B/token` (§6 — the 1024 B/token floor is for the unpriced model only),
    or when `rewindReserve` is absent from the wire or states a plan other than the one this
    server's own `$OCOREAI_KV_REWIND_RESERVE_TOKENS` resolved to (§8, table mirrored: unset /
    positive / 0 / negative / garbage).
- `36-download-plan-dry-run.sh` — can a client size a download before committing to one?
    Fails when: `dryRun: true` writes anything under `~/.ocoreai/models`, the plan disagrees
    with the stub hub's sizes (1000150 on an empty cache), a 404'd repo publishes
    `requiredBytes`/`wouldFit`, a seeded repo plans anything but `0` + `locallySatisfied`, or
    an escaping id is planned instead of refused.

- `37-scripted-engine-wire.sh` — can the wire's contract be decided with **no model resident**?
    The only probe here that needs neither Metal nor a checkpoint: it points
    `OCOREAI_SCRIPTED_ENGINE` at a script, and `ScriptedInference` replays it through the real
    handlers, parsers, SSE writer and dispatch path.
    Fails when: `/v1/capabilities` stops answering `engineBackend: scripted`, `/health` reports a
    resident model (prewarm would be loading weights the tier exists to avoid), `/v1/models`
    advertises the fixture id `scripted-model` that cannot load, streamed text leaves out of order
    or without its reasoning delta / tool call / terminal frame / `[DONE]`, an aggregated turn
    publishes a `finish_reason`, `tool_calls` id, function name or `usage` count other than the
    declared 7/12/19, `usage` grows a `prompt_tokens_details` cache claim a replay never earned, a
    `/v1/completions` lane puts the script's reasoning text into `choices[].text` (the field a client
    prints and a harness scores) or its two lanes release different bytes for one request, a
    broken script answers 200 with an empty turn instead of naming its cause, or
    `scripts/eval/run.sh` stops refusing to score a scripted run, AGENTS.md's quoted advertised-tool
    count (40) stops matching `GET /v1/tools` — the injected file's number about the tool surface is the
    only one a live runner can check — the prose gates that re-grepped it retired 11-16 without a server to ask — or the
    counters `GET /v1/stats` advertises stop matching the turns that ran (§10, added 11-05 after the
    TTFB histogram was found with two producers: one streamed turn moved `ttfbSampleCount` by 2 while
    `totalRequests` moved by 1, and no probe had ever read that face while a turn ran) — or `GET /ready`
    breaks its idle contract (§11, added 11-11: an advertised path never read live; the catalog's own
    predicate `ready` ↔ `activeSessions=0`, a current stamp and `loadedModels` parity with `/v1/stats`
    are judged; the busy face is untestable on this lane by construction — the scripted lane resolves
    turns with no resident model, so the gauge has nothing to count) — or the Anthropic
    required-field contract slips (§12, added 11-29, weight-free because the refusal fires before
    scheduling): `/v1/messages` answering 200 to a body that omits the spec-required `max_tokens`
    (a compatibility lie the real API refuses, and Rapid-MLX's MLX-route comparator refuses too —
    `rapid_mlx/api/anthropic_models.py` raises "max_tokens is required on /v1/messages"),
    refusing a body that carries it, or refusing a `/v1/messages/count_tokens` body missing it —
    that pre-flight genuinely takes the shorter body, so the asymmetry is gated, not incidental) — a
    spec-required member the encoder drops (§13: the chat choice's `logprobs`, the messages answer's
    `stop_sequence`, the error object's four keys, decided on parsed keys so absence and null cannot
    pass alike) — the standard `GET /models/{model}` retrieval (§14: a slash-bearing published id
    round-trips, the `/sampling` tail route still wins, unknown id → 404 `model_not_found`) — or a field
    this build cannot honor answers 200 instead of naming the gap (§15, added 12-02: chat's `logprobs`→501,
    `logit_bias`/`web_search_options`/`functions`/audio-`modalities`/`verbosity`→400 by `param`; the
    Anthropic provider-tool family by its versioned `tools[].type`; the Responses `conversation` binding —
    each with a control body that still answers 200, so neither an over-refuser nor a yes-man passes).

- `38-reasoning-effort-honesty.sh` — does a demanded `reasoning_effort` reach the checkpoint, or only the log?
    Two tiers, because only one runs without weights. §1 (scripted lane, CI seat, no Metal, no download):
    an **unmeasured** checkpoint must never be refused and `/v1/models` must publish `not_observed` rather
    than omit the question. §2 (needs one ready checkpoint; prints a skip note otherwise): the load-time
    template probe must have recorded something for the loaded model, and on a measured `template_ignores`
    the demanded word gets 400 naming knob + checkpoint + value + both exits, with the next request served.
    Fails when: the load probe rots (a loaded model reporting `not_observed` — the face would read as
    honesty), a measured-negative checkpoint delivers 200 with the word silently dropped (the exact
    failure this gate exists for), the refusal stops naming one of the five things a client acts on, a
    `honored` checkpoint gets refused anyway, a `/v1/models` row leaves `honored|template_ignores|not_observed`,
    or the refusal costs the server its next request. Red-sampled 10-27: pinning the load measurement to
    `nil` and pinning the refusal rule to `false` each turned §2 red.

- `39-skill-contract-exec.sh` — does the published skill survive being executed?
    `skills/ocoreai/SKILL.md` is what another harness reads to drive `/v1`, so its sentences are a contract
    and a contract that rots is a wrong action taken somewhere else. The skill carries its own assertions as
    markers in the paragraph they belong to (`<!-- exec: METHOD PATH [body] STATUS | substring | … -->`), and
    this probe boots a server and runs every one: §0 the clone itself (no server) — every backticked path the
    skill cites must be tracked by git and nothing under `skills/` may be ignored, floor 3 cites, added 10-28
    when an unanchored `references/` rule in `.gitignore` shipped a skill whose three reference files existed
    only on the author's disk; §0b the routing contract a foreign harness reads (no server) — frontmatter
    carries `name`+`description` and none of the fields nothing reads (the `triggers:` list was one, added
    11-09 after the official skill set and a live `claude plugin validate` showed it inert), all seven routing
    terms ride `description`, and the `.claude-plugin/` manifests parse, name the repo, point at real skill
    paths and carry no version (the tag is the version); §1 the contract lane (scripted, no weights, no Metal),
    §1b the key boundary the skill tells callers to expect (401 naming the fix / bearer accepted / `/health`
    still public), §2 the measured lane against a real checkpoint — `@model` resolved from `/v1/models`, and
    the tier's premise (one real generation must complete) established **before** any assertion, so a host
    that cannot generate gets a printed reason instead of a pass or a fake red. Both tiers floor their own
    marker counts (12 and 4), because a scan that finds nothing must not read as success.
    Fails when: a documented field leaves a served body, a status changes, a marker line is re-formatted out
    of recognition, a marker becomes unparseable (balanced-brace scan, loud exit), the marker set shrinks
    under its floor, the key boundary stops matching what §2 of the skill says, or the measured lane's
    sentence stops being true of a real checkpoint, a path the skill cites is not tracked by git, or an ignore
    rule swallows a file under `skills/` (§0; red-sampled 10-28 against the three reference files `.gitignore`
    was hiding, green after `git add`); frontmatter re-admits an unread field, a routing term leaves
    `description`, or a `.claude-plugin/` manifest drifts from the repo — version re-typed, skill path dead
    (§0b; all four reds sampled 11-09 against deliberately broken copies before the clause shipped). Red-sampled 10-28 while it was being written: a
    dotted-path assertion (`engineSummary.loadedModels`) and a body written before the status each turned it
    red against the real served bytes — the skill was wrong twice before it was shipped, which is the point.

- `40-stranger-agent-skill-task.sh` — Can an agent whose only knowledge of this server is `skills/ocoreai/` finish a real job?
    Probe 39 *executes* the artefact; here a model has to be **read by** it, which is how a stranger's harness meets us. The server
    is seeded per run with a searchable `KEY` and a `VALUE`, and the task names only the `KEY`, so the sole route to the answer is a
    live call chain: find the search surface inside the artefact, query it, read the snippet, write the file. §1 the instrument (any
    host, no weights, no server) — the artefact must inject whole (floor 12 000 bytes, the real count printed), the task text must
    leak no answer, route, method+path pair or query parameter, and the verifier runs against a wrong **and** a correct deliverable,
    because a lenient checker would turn every §2 green into a measurement of itself. §2 the agent (needs a ready checkpoint) —
    premise first: the note must be storable and retrievable by the server's own `/sessions/search`; then one turn whose system text
    is the artefact verbatim and whose `tools[]` is `exec_command` as served by `GET /v1/tools`, never a local copy of a schema.
    Fails when: the artefact shrinks under the floor, the task hands the agent what it is supposed to find, the verifier accepts a
    wrong token or rejects a right one, the seeded note is not retrievable, the served tool list lacks `exec_command`, or a fresh
    agent holding only the skill never writes the token. Green 10-28 on a real checkpoint: 29 240 injected bytes across 4 files, and
    the secret token came back in the deliverable — the wedge claim measured rather than asserted. Those 4
    files are now gated as tracked by probe 39 §0: on 10-28 the figure was real and the clone did not have it
    (`git ls-tree -r 61bb4b0 -- skills` listed 2 of the 4).

- `41-artifact-dmg-serves.sh` — does the `.dmg` a stranger downloads actually serve?
    Every other probe here boots a binary from `.build`, so they judge the working tree; nobody judged the medium
    a person installs. `build-app.sh` assembles the bundle (binary + shader payload + Info.plist + icon),
    `build-dmg.sh` wraps and ad-hoc signs it, and the release leg that ships it has died on two of those steps
    (no metallib on a clean runner 09-27, the artefact-upload API at v0.1.12 twice) while never producing a
    release. §0 the builder's tree (a mounted volume names no scratch, so the tree that produced the artefact is
    named by hand and judged against the pin); §1 what is inside the volume (executable bit, the `/Applications`
    drag target, `Contents/MacOS/mlx.metallib` at ≥ 4 KiB — the 09-27 failure judged where it ships — a bundle
    that survives `codesign --verify --deep --strict`, and the version string it reports when
    `$OCOREAI_ARTIFACT_VERSION` pins it); §2 it serves (the binary boots *from the read-only volume*, `/health`
    answers with nothing resident, `GET /v1/models` answers, and the log carries no metallib failure); §3 it
    stops (SIGTERM drains to exit 0 with the completion line the smoke step asserts). Fails when: the volume will
    not mount, the payload is missing or undersized, the signature does not verify, the artefact reports a version
    other than the one it was built to be, the mounted binary cannot serve, or it ignores a clean stop. Green
    10-29 against a locally built DMG: 11 assertions, `/health` in 3 s with no checkpoint resident. Red sampled
    the same day by pinning a wrong version: `11 passed, 1 failed`, exit 1. Its seat is
    `.github/workflows/package.yml`, which builds the DMG on a clean runner and holds no write token.

- `42-openapi-contract.sh` — is the published OpenAPI document the server, or a description of it?
    `GET /openapi.json` renders from `V1EndpointCatalog` and the committed `openapi.json` is `make
    openapi` over that same render, so both artefacts are generated — but a compile-time test cannot
    see a socket. No weights: a script drives the engine, so this is a k=1 wire verdict in the tier
    probe 37 established. §1 it is served (200, `application/json` and not a quoted JSON string,
    parses, `openapi` present, and a floor of 30 operations — an empty `paths` would satisfy every
    subset claim below). §2 the route set is the index: spec method+path pairs must equal
    `/v1/capabilities` `endpoints[]` after `:id` → `{id}`, in **both** directions, with either side
    empty counted as a rotted scan. §3 the documented envelope is the served envelope: every key the
    spec marks required on `error` must be on a real 404, at the code and `error_code` it names. §4
    the document describes the process serving it — `info.version` equals that same binary's
    `--version`, and its route set equals that binary's `--openapi` stdout, which is the live half of
    "the committed artefact and the running server are one artefact". §5 it binds nothing:
    `servers[0].url` is `/` and no `127.0.0.1` / `localhost` / `:8080` appears, because the bind
    truth is the four `OCOREAI_PORT` reads and a fifth copy in a spec would describe a deployment
    that may not exist. §6 the capped lists disclose their cap **on the served bytes**: the two
    operations that read a `limit` query parameter (`GET /sessions`, `GET /sessions/search`) must
    name it and their default in the served `summary`, with the two subjects floored before any
    grep, since a vanished `summary` must fail as a missing subject and not as a pattern that
    matched nothing. No CI seat on purpose: `OpenAPIContractTests.committedArtefactIsTheRenderedDocument`
    already turns a stale `openapi.json` red inside `make test-ci`, and a second job over the same
    claim costs runner minutes it does not buy. Green 11-03 against a scripted serve: **18 passed, 0 failed,
    4 measured** in 3 s (15 before §6 landed). Two reds were sampled on the way and both are why §2 is written the way it is — a
    ~14 KB `endpoints[]` payload will not fit in `argv` ("File name too long"), and `json.load` of that
    payload from an env var raised inside the heredoc, which made the comparison print *nothing*. An
    uninformative red is the bug this probe exists to avoid, so §2 carries the body by environment, captures
    stderr into the verdict, and fails outright when the comparison yields no verdict at all.

- `43-hub-declared-digest.sh` — does a hub that lies about the bytes get refused?
    The post-download integrity check compared **sizes**, which cannot see right-size wrong bytes,
    and `MODELSCOPE_ENDPOINT` makes *which server answers* an operator choice — the same
    reachability that makes probe 20 treat a manifest as untrusted input. The hub already declares
    `Data.Files[].Sha256`, so this splits the two facts that need different instruments: §1 asks a
    real hub whether it still publishes a lowercase 64-hex digest for every blob (the compare is
    exact, so a hub that flipped case would false-refuse honest bytes), and §§2-4 run the client
    against a stub in ModelScope's own shapes that lies at exactly the size a size compare accepts.
    Green 10-30: **13 passed, 0 failed, 7 measured**; with the digest branch short-circuited,
    **4 failed** — the lying hub `completed`, nothing named a cause, and the corrupt file stayed
    on disk for the next load to read.

- `44-reasoning-channel-delivery.sh` — does thinking reach `reasoning_content`, or the answer?
- `45-cli-argument-honesty.sh` — does `serve --help` answer, or boot? Is a flag `serve` cannot honour refused before the bind?

- `46-mcp-wire-headless-denial.sh` — does a destructive `tools/call` on `/mcp` get refused, or wait
  forever for a GUI that is not on its channel?
    Measured 10-31 before the fix, with the shipped default policy: `initialize` answered and
    `tools/call write_file` answered nothing for 12 s (`curl -m 12` → status 000), file unwritten —
    `.ask` parked on `ApprovalBroker` waiting for the in-app approval card, while the three other
    tool-bearing lanes declare `headless: true` and are refused at the gate (codex
    `codex-rs/exec/src/lib.rs:566`). Green 10-31: the handshake answers, the refusal arrives naming
    the channel, the target file stays absent, and `echo` still runs on the same lane — the lane was
    scoped, not switched off. Boots no model.
    A reasoning model emits thinking and its answer in one decoded stream, and since lm #563 upstream
    splits them into `Generation.reasoning` on both lanes this server switches over
    (`ChatSession.swift:1414`, `Evaluate.swift:2574`). §1 asks for thinking and gets a non-empty
    `reasoning_content`, a delimiter-free `content`, and `reasoning_tokens` > 0 — the token count is
    the proof the split happened at the token level and not in a string sweep. §2 is the face that
    mattered: the same ask with `tools[]` declared runs on `ChatSession`, where the std lane had no
    arm for reasoning at all. §3 keeps the two channels honest — an interior slice of the thinking
    must not reappear inside an answer, with the one documented exception (an empty answer channel
    publishes the thought, `contentWireFallback`) named as a measurement rather than ignored.
    Green 10-30: **9 passed, 0 failed, 6 measured** on Gemma 4 E2B, thinking requested explicitly.
    Its first run sampled the red it was written for, twice over: `reasoning_content` came back
    **empty** with tools declared — the caller's `reasoning:true` was dropped because
    `mayRunReasoning` gated the *thinking flag* as well as the lane, which is not upstream's split
    (respond() injects the thinking key for tool-bearing turns; the MTP lane already followed it) —
    and a thinking-only turn published the thought as `content`. Fixing the gate moved §2 from
    0 chars to 550.

- `47-never-blind-content-part.sh` — does a content part this server cannot carry get refused by
  name, or decoded into nothing and answered over?
    Measured 10-31 on one live server, one request per shape, scripted engine (no weights):
    `audio_url` carrying a real wav got `503 speech_not_determined` naming the cause and the fix,
    while `input_audio` carrying **the identical bytes** got **HTTP 200 and a confident answer** —
    the decoder had no key for OpenAI's own audio shape, so `ChatMedia`, `ChatAudio`, the tokenizer
    and the engine were each correct about a conversation whose payload had vanished. `file`, an
    unknown part type, an `image_url` with no payload object and an empty media URL had the same
    fate, on a route that already 400s a media *path* it cannot open. Green 10-31: **12 passed,
    0 failed** — the spec shape is carried into the same audio path (the pair's fate must agree, so
    the leg is host-independent: it asserts agreement, never which side of the speech-permission
    line the box sits on), and every un-carriable shape comes back 400 `invalid_request_error` with
    `param` pointing at `messages[i].content[j].type` and the client's own type string in the
    message. Controls both ways: a text-only turn and an inline `image_url` are untouched.

- `48-completions-promise-honesty.sh` — does a `/v1/completions` parameter that nothing acts on
  say so, or buy a 200 that looks like it was honoured?
    Measured 10-31 on one live server, scripted engine: six bodies — `echo:true`, `suffix`,
    `logprob_token_ids`, `include_stop_str_in_output:true`, `min_tokens:40`,
    `skip_special_tokens:false` — returned bodies **identical to the plain request**, each HTTP 200,
    while `n`/`stop`/`seed`/`temperature`/the repetition knobs all reach the sampler; two more keys
    (`logprob_token_ids`, `repetition_context_size`) were declared in `CodingKeys` and never decoded,
    the second one the spelling `/v1/chat/completions` honours. The dangerous one is `echo`: a
    loglikelihood harness asking to be conditioned on the prompt gets a *continuation* and scores it
    as the quantity it asked for. Green 10-31: **19 passed, 0 failed** — each un-honoured parameter
    comes back 400 `invalid_request_error` with `param` naming the field the client wrote and
    `value` carrying what it sent (asserting the field, not the status: the first run of this probe
    failed on its own shorthand and found the server blameless), while `repetition_context_size`
    gets a 200 because it is threaded now, `logprobs` gets its own honest answer (501
    `logitsUnsupported` here, scoring where CoreAI exists), and `echo` **with** `logprobs` reaches
    the scoring seat instead of the echo refusal. §4 is the window contract added the same day:
    `presence_context_size` and `frequency_context_size` were undeclared keys that bought a silent
    200 while `presence_penalty`/`frequency_penalty` *were* applied — over MLX's default window of
    20, not the 200 the client asked for — so a legal window must return 200 and `0` must return the
    400 with that field named and the bound in its message, which `/v1/chat/completions` already gave.
    §2 grew to nine shapes 12-02: `best_of` >1 and `logit_bias` join the refused set (`best_of:1`, the
    default, must still answer 200), and a token-id `prompt` gets a 400 naming the shape — the empty-prompt
    message would report a non-empty prompt as "must be a non-empty string", quoting the wrong fact.

- `49-decisions-contract-refusal.sh` — does `/v1/decisions` ever answer with a number it did not measure?
    The axis hands a caller a probability it will *act on*, and this build cannot read one (an answer is
    the probability of each offered label at the answer position; only the CoreAI route publishes
    logits), so the only answers this route may give are a 400 naming every reason a body is wrong and a
    501 naming the read that is missing. Green 11-02: **25 passed, 0 failed** on one live server, scripted
    engine (no weights — a wire-tier verdict, nothing claimed about a checkpoint) — the route is in
    `endpoints[]`, the five legal shapes (26 options, 10 levels, all three question types, every accepted
    key at once, an unserved model name) reached the scoring seat and got 501 `unsupported` naming the
    logits read and both exits, and the eight malformed bodies got 400 `invalid_request_error` each
    naming its own fault, with a four-fault body told all four in one message. Two legs are worth
    naming: the unserved model must get the *same* 501 (the refusal is about this build, and a 404 would
    imply the box could score one if asked nicely), and §4 scans refusal bodies **by parsed key** for
    anything answer-shaped — `probabilities`, `confidence`, `prompt_token_ids`, `answers`, `legend`. That
    scan's first run substring-matched raw bodies instead and reported every 501 as a leak, because the
    refusal's own sentence says "returns no probability rather than an invented one"; it was re-sampled
    against a planted nested `probabilities`/`confidence` pair before being trusted, and `prompt_token_ids`
    staying absent is the other half of what `docs/agent/systemone-decisions.md` says that key means today.

- `50-refusal-envelope-per-face.sh` — do the refusals beside the model wear the caller's envelope?
    `AppError.response` picks the envelope from the path called, and `AnthropicErrorEnvelopeTests` proves
    that for a refusal thrown inside a handler; the layers further out each hand-built their own JSON
    body, which is how a client speaking Anthropic's protocol to `POST /v1/messages` got OpenAI's
    envelope from the router's miss or the injection filter. Green 11-03: **13 passed, 0 failed** on one
    live server, scripted engine (no weights — a wire-tier verdict, nothing claimed about a checkpoint) —
    the same blocked text came back 400 `invalid_request_error` + `error_code: prompt_injection` on
    `/v1/chat/completions`, `/v1/messages` and `/v1/completions`, `code` present on the two OpenAI faces
    and absent on the Anthropic one (whose body also carries the top-level `"type":"error"`), and both
    trie misses came back 404 `route_not_found`, wrapped and codeless under `/v1/messages`. Controls both
    ways: a benign prompt is answered 200 on all three faces, so a 400 below is about its content. Absence
    is read off **parsed keys**, never a body substring (probe 49's lesson). The keyword content guard is
    *not* covered: `SafetyConfig` defaults `enabled: false`, so nothing in a stock boot reaches it.

- `51-embeddings-encoding-format.sh` — does `/v1/embeddings` answer the fields it accepts?
    11-05 measured the route parsing only `model`/`input`/`user`: a caller asking `"encoding_format":
    "base64"` got float arrays and one asking `"dimensions": 256` got the full 1024-dim vector — two
    declared words accepted and silently reinterpreted. Green 11-06: **10 passed, 0 failed** on one live
    server, scripted engine — §1 a token-id `input` still gets its 400 (the control that makes every 400
    below mean its own field), §2 the weight-free refusals: `encoding_format:"msgpack"` → 400 naming the
    field, the value and both accepted words, `dimensions:256` → 400 naming `dimensions=256`, the 1024 it
    cannot truncate to and `Omit 'dimensions'`, `dimensions:0` → 400 (spec `minimum: 1`), and a NAMED
    model the server does not serve as an embedder → 400 naming what does serve (added 11-22,
    refusals floor raised to 4; absent `model` stays consent); §3 with the
    embedder's cached weights asked the same two texts both ways and got **2 vectors × 1024 dim carrying
    the same float32 bits** in either encoding, `usage` agreeing (9 tokens), `dimensions:1024` accepted as
    the no-op it is — without the weights §3 prints its reason and is not counted. Two legs earned their
    keep on the way: the probe's first run resolved the *pre-fix* binary and reported the 11-05 behaviour
    back (floats for a base64 request), and its float-vs-base64 comparison first failed at
    **max diff 2.5e-9**, which is half-ULP of float32, not a defect — a JSON decimal only has to round-trip
    to the same float32, so the arm now requantizes before comparing (a comparison that cannot tell ULP
    from bug reports a bug it did not find).
    `dimensions` is refused rather than truncated: the spec supports the field only "on text-embedding-3
    and later models", and nothing measured here says this embedder's cosine survives cutting the
    post-layer-norm vector its 1.000183 norm was measured on.
- `52-load-progress-disclosure.sh` — during a load, does `/v1/models` say what the loader read?
    `/v1/models` has published `loadProgress` since 11-01 on a measured *download* wait, but the phase
    every warm start actually pays — mapping the checkpoint's bytes off disk — said only
    `downloading:false` until 11-07 put mlx-swift-lm #551's weights handler on the route that owns the
    id. Green 11-07: **7 passed, 0 failed** on one live server — §1 the watch starts the moment
    `/health` answers and caught the boot's own prewarm in 30 loading samples (premise and observation
    in one loop: the split first draft lost the load between its premise polls and failed with no
    subject); §2 the weights axis arrived in 29 of 30 samples, every one a pair with bytes ≤
    denominator (upstream's synthetic 1/1 for an unmeasured total is dropped at the store); §3 the
    denominator 3 550 670 554 B equals the summed `*.safetensors` of the checkpoint — a file fact, not
    an estimate; §4 the row is gone once the id is ready. Two traps this probe ate: a `str.join` over
    raw JSON bools raised behind `2>/dev/null` and read as "no row" for the whole load, and the loop
    must follow whichever row is `loading`, not the first row listed.
- `53-external-harness-wire.sh` — can a third-party harness run its own loop on our wire alone?
    The consensus table's wires-agent-to-self row counted eleven serving trees and made us the twelfth;
    probe 40 drives *our* loop, this one points *their* loop at `/v1/messages`. The harness's cloud
    credentials are unset before it starts and the only base URL it gets is ours, so success has one
    possible source; the deliverable is an on-disk token the task never names, and wire truth is the
    engine's own `Assembled prompt` lines, not the harness's exit code. Green 11-08: claude 2.1.318 on
    the list-order chat checkpoint (Qwen3.6-35B-A3B-4bit), exact-value match, 8 engine-served turns.
    Fails when: the harness vanishes (missing subject, like 41's absent DMG), or it finishes while the
    engine assembled fewer than two prompts.
- `54-structured-output-composition.sh` — does the `tools[]` + `response_format` composition read
    true on the wire and in the turn? A combination turn compiles one or-form structural tag
    (`OpenAIModels.buildGrammarSchema` + `grammarTagString`; sglang composes the same or-form for
    auto choice, `function_call_parser.py:714`), so the turn can call a tool and still answer
    schema-valid. §1 asserts `/v1/capabilities` carries the `structured_output` row naming the
    or-form and the next-turn promise; §2 asserts the live turn grounds: either the engine's tool
    loop reaches the file's distinctive values inside one request, or the turn hands back a
    `read_file` call and the probe's second turn (tool result supplied) reaches them. Fabricated
    integers — the fabricated-JSON pair the board paid 11-08 — red here.
- `55-connect-harness-launch.sh` — does `ocoreai connect` earn the trust it prints? probe 53 proved
    the wire route with a real loop; this one pins our CLI face at k=1 and weight-free: argv refusals
    exit 64 naming the token, detection reports exactly the binary a PATH fixture provides (and says
    absent when it is), the server is called "ours" only because `/v1/models` answered that shape,
    and the child receives `ANTHROPIC_BASE_URL` byte-exact with the caller's own API key kept and the
    child's exit forwarded unchanged. The exec'd subject is a stand-in that records its own
    environment — deliberate: the mechanism is priced here, the real-loop claim stays probe 53's.
    Green 11-11, 13 passed on the scripted lane. Fails when: a token stops being refused, detection
    reports a path its fixture never had, a launch proceeds while the server line objects, or the
    env bytes or exit code drift.
- `56-openai-sdk-consumer.sh` — does the canonical OpenAI Python SDK consume our wire unmodified?
    The generated-client question was ruled by the field's shape, not answered with an artifact: vllm
    ships no client either — it pins `openai >= 2.25.0` and lets `from openai import OpenAI` be the
    test consumer. Both turn faces ride the scripted lane (no weights): §1 the tool turn asserts what
    the server DOCUMENTS (`contentWireFallback` blanks `message.content` when calls are present — the
    corrective-echo rule — while calls, args, usage and `finish_reason: tool_calls` carry exact values,
    and the streamed face still shows the narration deltas: a shipped asymmetry, recorded so a reader
    learns it from a green, not an incident); §2 the answer turn carries the text itself byte-exact,
    non-stream and streamed. The SDK subject is host-first, throwaway-venv else (`openai>=2.25.0,<3`),
    and its absence is a red naming the remedy — no tree passes by having no consumer. Green 11-11,
    15 passed. Fails when: the SDK rejects our shape, any byte drifts on either face, or the tool-turn
    blank face stops being blank.
- `57-tool-result-token-accounting.sh` — does a posted tool result occupy the next prompt? Seven
    real arms since the 11-16 fix: control (user-role text bills its length), the three tool faces
    (each must bill >= 400 for a ~2 500-token result; measured +2 307 each on the default
    checkpoint), cross-conversation KV (a forked resend sharing the leading user message must
    bill about its own length — it must NOT inherit a previous conversation's KV; +15 measured),
    malformed-pairing refusal (orphan / mismatch / mid-history unanswered are a named 400 on
    both faces — they answered 200/686 and 200/1033 before the boundary refusal — while the two
    shapes sglang keeps legal, a run left open at the end, stay 200), and the two flat-feed
    seats (§7, added 11-29): the entry count seam (the "Assembled prompt" line that feeds the
    context wall) must count the tool exchange like the engine bills it; `response_format:
    json_schema` over a tool-history turn must bill what the ChatSession face bills; and a
    value planted inside the result must surface in the constrained answer (pre-fix the same
    request read **892 vs 2 781** at the flattening feeds — the lane's pair form and the
    count's dict form were `(role, content)` and dropped the calls and the result's id/name;
    the premise is checked against the route log so a fall-through cannot pass it by silence).
    The defect it prices was the std-reasoning lane's `(role, content)` snapshot erasing
    `tool_calls` before the template (delta was **5**); the dig also killed the pool's
    "ChatSession reconciles" belief (it appends) — see the CHANGELOG round and `SessionPool.swift`
    at the release site. Needs weights; a runner without them SKIPs. Fails when: a tool result
    stops reaching the prompt, a turn is pooled with a KV it cannot account for, an unpaired
    tool history is served as a 200 again, or the guided lane stops rendering/billing the exchange.
- `58-anthropic-stream-error.sh` — does a failed `/v1/messages` stream SAY it failed? Weight-free:
    a scripted script with an unknown `finishReason` yields `.error` after real text, which is the
    shape an engine failure takes on this face. Read 11-21 the handler logged that event, ran its
    normal tail, and shipped `message_delta(stop_reason:"end_turn")` for a turn the engine named as
    an error; the four other failure exits emitted `{"type":"error"}` with no `error` payload and
    left blocks unclosed. Arms: error event with Anthropic's `{type:"api_error",message}` payload,
    no `message_delta`, every opened block closed, last frame `message_stop`, and non-stream parity
    (`stop_reason:"error"` stays not-a-success). Green 11-21, 9 passed. Fails when: a failed turn
    claims a clean finish again, the error event loses its payload, or the failure exit stops
    closing blocks or terminating the stream.
- `62-acp-stdio.sh` — does `ocoreai acp` actually speak ACP to a client over stdio? Weight-free
    (scripted lane), and the one probe whose subject is a stdio subprocess, not a served port. A
    Python driver holds one `ocoreai acp` child across the whole session, line-buffered, because
    shell pipes cannot read a live pipe line-by-line — the same defect `FileHandle.readData(ofLength:)`
    hid in the first implementation (lines arrived only at EOF). §0 refuses `acp --port` exit 64 and
    answers `acp --help` exit 0 before anything boots; §1 drives initialize → session/new →
    session/prompt → an unknown method, and while the child is still alive samples stdout purity
    (every line re-parsed as JSON), the bridge staying down (`lsof` lists zero listening sockets),
    and the version half of `agentInfo.version` against `--version`. Refusals are legs too: an empty
    `cwd`, non-empty `additionalDirectories`, and `session/bogus` must each be refused naming what
    they refused. The v1 legs added 11-25: a foreign `protocolVersion` is ANSWERED with ours (the
    client closes the connection itself) and a client that stayed gets no session; `tool_call`'s
    `rawInput` is the parsed object, not its escaped string. The permission handshake is gated in
    `ACPPermissionWireTests`, not here — the scripted lane surfaces tool calls without dispatching
    them, so no weight-free drive parks an approval. §2 (since 11-29) is the probe's one
    checkpoint-tier arm and its only two-process leg: a scripted turn seeds a tool call whose
    arguments carry a planted marker, the process dies, and a SECOND process on the shipped default
    checkpoint must answer — from its own store's `tool_calls` column — a question only that call
    can answer, and must answer it with `end_turn`, not with the `cancelled` the pre-fix seat read
    off the engine's stream-end flag (measured 11-29; the seed's marker is verified in the sqlite
    file before any answer is credited, and each leg gets a fresh `OCOREAI_DATA_DIR` — the first
    shared-directory run self-contaminated: the read turn's own reply wrote the marker back as
    assistant text). 48 arms green 11-30. Fails when: stdout
    carries a non-JSON byte, the turn double-answers or loses `stopReason`, a foreign version is
    refused instead of negotiated, the bridge opens a socket, EOF stops exiting 0, a refusal goes
    silent, a re-opened session cannot see its stored tool call, or a completed real-lane turn
    answers `cancelled`.
- `63-responses-face.sh` — does `/v1/responses` answer the contract it publishes, and refuse the rest by name?
    Weight-free (scripted lane, probe 37's tier: the refusals fire before scheduling, so the whole
    verdict costs no Metal and no download). Green 12-01: **37 passed, 0 failed, 5 measured** on one
    live server — `engineBackend: scripted` asserted first, `/v1/responses` present in
    `/v1/capabilities` `endpoints[]` (agents are a channel they cannot find), the two-key body
    answered 200 rather than 404, and the turn shaped value by value: `object=response`,
    `status=completed`, `output_text` byte-equal to the script's text, output items
    `reasoning,message,function_call` in that order, the `function_call` item carrying the `call_id`
    its result must return on, and `usage` 7/12/19 — the declared counts, adding up. A paired
    `function_call` + `function_call_output` replay is accepted as a history (that loop is the
    contract: the caller runs the tool). Fourteen refusals each answer 400 with the caller's own
    field in `error.param` and a remedy in the message: `store`, `background` — again when combined
    with `stream:true`, which proves the refusal fires before any stream setup and the answer is a
    JSON 400, never an SSE frame — `previous_response_id`, `prompt`, `include`, `tools[].type`,
    `text.format.type`, `input[].encrypted_content`, `input[].type` (an `item_reference` and a
    replayed hosted call; the `compaction` refusal is gated in `ResponsesWireTests`, not here),
    `input[].call_id`, `max_output_tokens`, `temperature` — the last one proving the numeric gate
    blames the Responses spelling and not chat's `max_tokens`. §6 streams the same turn and holds
    the frames to the contract: `text/event-stream`, every `event:` line equal to its payload's
    `type`, `sequence_number` contiguous from 0, every opened item and part closed, the three delta
    families concatenating byte-for-byte into their `.done` whole, and the terminal event carrying
    the same typed ordered items, the `call_id=call_1`, and the usage 7/12/19 the non-stream body
    answered — with no `[DONE]` sentinel after it. §7 asserts `GET /v1/responses/{id}` is **404**
    and says why in its own PASS line: nothing is stored, so the assertion goes red the day a store
    lands, which is the point of writing it. §8 re-runs the minimal turn after all fourteen refusals
    and the stream (the probe-09 rule: a refusal must not take the server).
    Fails when: the route 404s or leaves `endpoints[]`, an item loses its type/order/`call_id`,
    `usage` publishes an estimate or a total that does not add, a paired replay is refused, a refusal
    arrives without its field name or without an exit, `stream:true` answers a JSON body instead of
    frames, a frame sequence opens wrong, opens an item it never closes, breaks its `sequence_number`,
    or lets a delta disagree with the terminal by a byte, `background` is accepted under
    `stream:true`, the stored-state family starts answering while `store:true` is still refused,
    or a refused request stops the next one.
- `64-codex-harness-wire.sh` — does a real codex-class harness complete a turn against the built
    `/v1/responses` face? The 11-28 measurement (codex-cli 0.162.1: no turn at all, five
    `Reconnecting...` lines, `ERROR: unexpected status 404 ... POST /v1/responses does not exist`)
    re-run with house wiring; §3 reproduces the exact 11-28 shape as a tripwire, red with codex's
    own words quoted. The current scoped ownership fix makes the live round-trip green as well:
    the 35B run completes three served turns and records two caller-facing calls with paired outputs.
    §4 separately reports artifact delivery and the wire round-trip: it reads codex's rollout
    JSONL, pairs calls and outputs by `call_id`, and requires a paired result containing the seeded
    value. It reports rollout file/call counts and schema-incompatible exec arguments separately
    from server-side tool execution and `tool_results_unpublished`; artifact success alone remains
    only a task-success note, never a substitute for the paired wire result.
    Fails when: the installed `codex-cli` cannot complete a turn against the live face — a refused
    handshake, a status storm, or a turn that never reaches a completion — quoted verbatim from
    codex's output. It also fails on invalid rollout JSONL or exec calls missing the router-required
    `cmd`/`session_id` fields.
- `65-wire-workspace-injection.sh` — does a compatibility face send only the caller's messages unless
  workspace-instruction consent is explicit? Two scripted boots use the same body and a planted
  4096-byte `AGENTS.md`: the default arm must stay at the baseline `systemChars`, the consent arm must
  increase by at least the planted bytes, and `/v1/messages/count_tokens` must follow the same consent.
  Fails when the default leaks workspace instructions, consent injects nothing, or the count diverges
  from the rendered prompt. The lane needs no checkpoint.
- `66-model-unsupported.sh` — does a checkpoint this engine can NEVER load say so, once, in a shape
    that stops retries? Measured 12-09 with openclaw on this host: an MTP drafter-only checkpoint
    listed `ready` (weights on disk), the first turn refused at the upstream factory
    ("Unsupported model type: qwen3_5_mtp"), the catch-alls dressed it as `503 overloaded_error`,
    and the harness repeated the identical load 8 times. Arms, weight-free and self-contained (a
    fake hub-encoded dir under `OCOREAI_MODELS_DIR` with an impossible `model_type`): the row lists
    `ready` before any attempt (premise), the turn answers 400 `model_unsupported` naming the
    refused type and `param:"model"`, the row flips to `unsupported` on list AND retrieve, and the
    second turn pays zero extra load attempts (the pool's memo). Fails when: the refusal wears a
    retry code again, loses the factory's sentence, leaves the row advertising `ready`, or the
    memo lets a second load through.
- `67-wire-collision-handoff.sh` — do Chat and Anthropic hand a registry-colliding declared tool
    back to the caller instead of executing it in our registry? Uses a real ready checkpoint and
    the caller's `exec_command`/`cmd` schema. It checks caller-facing `tool_calls`/`tool_use`,
    `finish_reason`/`stop_reason`, the `0 local + 1 caller-owned` route, and server-side execution
    or `tool_results_unpublished`. The current 35B run: 7 passed, 0 failed, 7 measured. A checkpoint
    that does not produce the forced call is a model-quality NOTE by default;
    `OCOREAI_REQUIRE_COLLISION_HANDOFF=1` makes that premise a hard gate.
- `_lib.sh` — shared harness
Fails when: —


## Rules for adding a probe

Every file here keeps the contract `_lib.sh` documents:

1. Boot your own server; never assume one is running.
2. A server that never became ready is a **failure with the remedy**, never a silent skip.
3. Floor your own premises — an assertion block that produced no verdict fails the run
   (the vacuous-pass family; see `V1EndpointCatalogTests`).
4. Print the raw measured numbers, not just a verdict, so a doc claim can be re-checked
   against a run instead of re-argued.
5. No hardcoded model ids — read `GET /v1/models` and use a ready model.
6. An unfixed defect is a `NOTE` with the measurement, not a permanently red gate. Give it
   an opt-in flag so the day it is fixed the probe becomes its regression gate — cf.
   `OCOREAI_REQUIRE_PREFIX_REUSE=1` in `01-prefix-accounting.sh`.
7. **A refusal leg must name the field it blames.** Asserting only "400" lets a probe pass on
   an endpoint that is broken for a different reason: on `20-download-path-traversal.sh`'s first
   run the two "pre-existing validation" legs were **green** while every request died at
   `Coding key \`useLatest\` not found.` — a 400 arrived, just not for the field under test. So
   assert the field appears in the body (case-insensitively — refusals are prose: "Model
   identifier must not be empty"), and where the wire carries `error.param`, assert that too.
   A refusal that does not say what it refused is not evidence.

## Knobs

| Variable | Effect |
|---|---|
| `OCOREAI_BIN` | binary to probe (default: newest of `.build-clt/debug`, `.build/debug`, `.build/release`) |
| `OCOREAI_PROBE_PORT` | port to bind (default: free port) |
| `OCOREAI_READY_TIMEOUT` | **wall-clock** seconds to wait for `/health` (default 240). It is a time budget, not a poll count: one poll costs up to 4 s (its own 3 s curl deadline plus the 1 s sleep), and counting iterations instead spent ~4x the advertised window — measured 10-28, a "10 s" budget against a server that accepts and never answered took 38 s, and three probes at the CI window then overran the step bound that exists to name them. A failure prints both numbers (`in 13s wall (budget 10s)`) |
| `OCOREAI_PROBE_CURL_TIMEOUT` | deadline on `probe_api`'s requests and the SSE leg of `37` (default 180 s — sized for a local model's first token; CI's smoke step sets 60 because those probes download nothing). Class-L of `make audit` floors that every request site under `scripts/probes/` carries a `-m` |
| `OCOREAI_CI_HEARTBEAT` | CI seat only (`ci-step.sh`): seconds between `::notice::` lines carrying the probe's last log line (default 30). A step killed on its timeout leaves nothing else behind, and annotations are the one CI channel readable without a token |
| `OCOREAI_API_KEYS` | passed to the server; probes then send `Authorization: Bearer <first key>` like real clients |
| `OCOREAI_PROBE_MODEL_LIMIT` | how many ready models `03` cross-checks (default 2) |
| `OCOREAI_PROBE_PAD_UNITS` | length of the filler prompt in `01`/`02` (default 40 sentences) |
| `OCOREAI_PROBE_SLEEP_MS` | base duration for `21` (default 9000 — the three legs step down 1000 ms each so no two `(tool, args)` pairs are identical and the loop net cannot confound the timing legs) |
| `OCOREAI_PROBE_STEER_DELAY` | seconds `21` waits before injecting its steer (default 1.5 — after the request started, so the head-of-handler drain has already run and a fast steered turn can only come from the wake path) |
| `OCOREAI_REQUIRE_PREFIX_REUSE` | `1` turns the P1 measurement into a hard assertion |
| `OCOREAI_REQUIRE_COLLISION_HANDOFF` | `1` makes probe 67 fail when either face does not produce a valid forced call; default records the model-quality measurement |
| `OCOREAI_SESSION_POOL` | `0`/`false`/`off`/`no` starts the engine with no session pool — `17` uses it to reach the degraded lane on demand (memory pressure cannot be scheduled); the boot log must name it |
| `OCOREAI_ENGINE_BUSY_WAIT` | seconds a second request waits for the inference lock before it is refused with 429 + `Retry-After` (default 20, clamp 0–120; `0` restores fail-fast) — `29` sets 3 so a 512-token turn overruns the window and an 8-token turn fits inside it |
| `OCOREAI_PROBE_KEEP_LOGS` | `1` keeps the server log and prints its path |
