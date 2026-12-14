# Closed, once. Why these are not open items

> Material `AGENTS.md` § *Open* used to carry prose for although it was resolved, retracted or
> judged a phantom gap. An open item is one that can still change a decision; a verdict is
> history, and history kept in the injected layer costs every session.
- **"Client-abandon does not cancel the turn." Resolved 12-14 — the wire boundary now ends the turn with the connection; probe 31 green end to end for the first time.** The defect: Hummingbird never cancels a running responder task when the socket closes — its public `RequestContext` exposes no liveness handle, and the SSE continuation's `onTermination` fires only on the handler's own `finish()` or on consumer-task cancellation, neither of which a departed client causes. Measured 10-22 (probe 31): an abandoned 200-token turn ran to completion on both faces and the next caller queued +4158 ms behind it. Convicted again on the 12-13 board: an abandoned non-stream POST held its pool slot past the caller's 180 s timeout and the next two tasks were refused `Engine busy after 20s queued`. The fix is one home — `DisconnectCancellation.cancellable(on:)` (`Handlers/`): the token is born per request at `OCoreAIContext.init`, the one seam that sees the channel, and carries two signal arms. (1) `ChannelEvent.inputClosed` via a per-request `DisconnectWatchHandler` at the pipeline tail — NIO's peer-FIN signal, and the ONLY timely one, because every Hummingbird child channel sets `allowRemoteHalfClosure` (`Server.swift:296`): the FIN closes just the input side, the channel stays active, and nothing about the departure reaches the responder otherwise. (2) `closeFuture` — full closes (RST, server shutdown), which fire no `inputClosed`. All six generation dispatches (chat, completions, messages, responses, and the `/v1` auto-route's two) hand the context's token to their handlers; the non-stream paths had run with `.none` (nothing could ever stop them) and the stream paths had only the `onTermination` bridge. A cancelled turn lands on the shipped `.done(.cancelled)` path — rollback, books nothing, releases its slot — with no new engine mechanism. **The first cut was convicted live the same day**: watching `closeFuture` alone, an abandoned 2000-token POST ran to completion over 144 s (`netstat` showed CLOSE_WAIT — the kernel had the FIN, the app held the socket, the future never completed). The probe's verdict key was repaired in the same round: the 10-22 draft read the turn's `StdTurn:` line, the ChatSession lane's record, and a no-tools turn on a reasoning-capable checkpoint runs the reasoning path today, which leaves no such line — the control leg reported itself blind on 12-14 for exactly that reason. The verdict now reads the reasoning lane's release record: its KV residency line — `priced from the bypassing lane's own cache` (generation reached a terminal state; `.info` arrived) vs `not priced … no .info arrived` (the cancel signature) — written AT pool release, so its presence also proves the slot went back. Proven: `DisconnectCancellationTests` 8/8, including two real-socket premise arms that mirror the production channel options (peer close on a half-closure channel → the token dies via `inputClosed` while `closeFuture` stays unfulfilled; a server-side full close → the `closeFuture` arm). Probe 31 live on the designated baseline: **5 passed / 0 failed / 0 known-open — the first fully green run in its history**; both faces `unpriced` ~1.57 s after the 1.0 s abandonment; the control leg proves the instrument (200 completion tokens in the response + the `priced` log line agreeing). Red sample: the seam reverted to the convicted first-cut shape → the probe FAILS the convicted face (`priced` @ 17 s, exit 1), and the stream leg PASSES on the red binary because SSE write failures close the channel — the two arms were each measured carrying weight. Manual re-check after restore: abandon at 2 s → the turn stops in the same second and a successor is served in 0.73 s (pre-fix the successor waited +3685 ms behind a 144 s orphan). Gates: probe 31's legs (red-sampled against the first-cut binary); the premise arms in `DisconnectCancellationTests` (they redden if the NIO/Hummingbird EOF semantics invert — the "closeFuture did NOT fire" assertion is the conviction); the wiring scans (all 10 generation call sites in the four wire handlers carry a token — red-sampled by removing one; six route dispatches hand over the context's token; the raw mint stays unique to the seam). Residuals, named: a close landing inside the `addHandler` hop is missed (the consequence is the status quo ante — the turn runs — never a wrong cancel); a long-lived keep-alive connection carries one inert watcher per request until the channel ends (per-request connections carry none — the client's FIN removes them); the sweep covered the four generation faces, not the other model-running lanes (embeddings, audio), which were not convicted or measured this round.
- **"The crash handler's signal path can deadlock on exactly the crashes it exists for." Resolved 12-06 — option (b), macOS aligned to the shipped iOS path.** The POSIX signal handler called Foundation throughout (`ISO8601DateFormatter`, `Thread.callStackSymbols`, an atomic file write, `ProcessInfo`) — none of it async-signal-safe — so a SIGSEGV landing inside malloc made the handler allocate on the held lock: the process hung, no crash log, no OS report, `abort()` never reached, and SIGSEGV→`abort()`→SIGABRT ran `writeCrash` twice. The file's header claimed "Thread-safe on macOS", conflating thread safety with signal safety. The fix removes the signal handler (`signalHandler`/`installSignalHandlers`/`crashSignals`/`signalName`) and keeps `NSUncaughtExceptionHandler` — which runs in a normal context, where Foundation is safe — letting the OS report signal crashes (richer than any hand-rolled log: full backtrace, registers, binary images in DiagnosticReports). The iOS path already does exactly this ("no POSIX signal handlers (system handles it)"), so macOS now matches a proven shape instead of diverging from it. The removal is lossless: nothing in the tree read the custom signal log (grep, 0 hits) and no gate pinned the handler. Option (a) — a minimal pre-opened-fd `write(2)` handler — was the alternative and is declined: it re-adds a hand-rolled signal log the OS report supersedes, at the cost of exactly the signal-safe complexity that is easy to get wrong. Gate: `GlobalCrashHandlerTests`, red-sampled (re-adding a `signal(` install reddens it), pinning both halves — no `signal(`/`sigaction(` in code, and `NSSetUncaughtExceptionHandler` still present. The conviction stays a conviction: this was a live hang path on three entry points (GUI, headless, ACP), found by reading the object, not by a tool.
- **"A scan should floor out accepted-but-never-read wire fields." Declined 11-29 on its own sampled red.** Ran
  the scan (four request DTOs — `ChatCompletionRequest` 32 props, `CompletionRequest` 26, `ModelSamplingPatch` 19,
  `AnthropicMessageRequest` 12; member-access grep over `Sources`, own-file hits excluded, control names proving
  the matcher does not match everything): HEAD reports **0**, and the run is revision-parameterized so it could be
  sampled against the commit that fixed this very defect. At `a624c2af^` it names **4 of the 6** fields that commit
  refused by name — `logprob_token_ids`, `include_stop_str_in_output`, `min_tokens`, `skip_special_tokens` — and
  both misses were traced, not assumed. Its one HEAD candidate was a false alarm the same way: `outputConfig` is
  read inside its own file (`AnthropicModels.swift:1270`), which the own-file exclusion drops — so the scan both
  cries wolf and stays silent, on the same rule. `suffix` false-cleans because `String.suffix` is everywhere in `Sources`
  (`CompositeSampler.swift:263` and friends at that commit), and `echo` false-cleans because it really *was* read
  there (`CompletionsHandler.swift:566` `let wantsEcho = request.echo`): the read fed nothing, which is the actual
  defect class, and "a member access exists" cannot see a read that goes nowhere. So the scan is blind to the shape
  the real bug had and invents a clean for a stdlib name — a green from it means less than the six exact-value
  assertions that already exist. The axis has two homes and both are stronger than the scan: the live instrument
  that found it (byte-identical response bodies against one `serve`, measured 10-31, recorded at
  `CompletionRequest.unkeptPromise`), `CompletionsEndpointTests.unkeptPromiseNamesTheField` (each refused wire name
  asserted, plus the clean-defaults arm that must stay silent) and probe 48 `completions-promise-honesty`. Third
  home, weaker instrument: declined.

- **"A warm re-send of an identical anonymous conversation bills the server's own previous turn". Closed 11-26, measured on both reachable stateless paths at HEAD.** Measured 11-10 against a live serve: three `/v1/messages` re-fires of ONE stateless conversation read cold `input=899, cache_read=0` then warm `input=59, cache_read=908` and `cache_read=970` — the whole (`input + cache_read`) grew per re-send against an 899-token render, the std lane's `:anon:` slot reading a re-send as a continuation so its own previous answer's KV rode into the next request's account. The shape is gone: re-fired 11-26 at HEAD, three identical tool-traffic fires (probe 07 warm-trap arm) bill the same `whole=909`, `cache_read=0`; three identical no-tools fires read `input=689`, `cache_read=0`. Two mechanisms, one per lane: a tool/media turn is refused at the pool's release site (`SessionPool.swift:1083`, "the prompt the ledger cannot describe") so it never enters the cache, and a no-tools turn routes through the reasoning path, which "holds nothing between turns" (its `KV residency` reads `not_observed` by construction, the fact probe 19 already pins). Both paths measured here; the only lane that still pools is a real GUI continuation, where re-sending the answer as history is correct. The `:anon:`-sharing owner question this row carried is not load-bearing for the defect: neither anonymous lane pools. Trap: probe 07 §"warm re-send", green 16/16 11-26 (gemma-4-e2b-it-4bit); a regressed discard reads a suffix input beside a grown cache_read and the three fires stop agreeing.

- **The root's comment rule contradicted the tree's dated evidence anchors (11-24, owner routed the call into the maintainer round, root line edited).** The root line said a comment carries "no dates and no bug history, that is the commit message", while 416 `Sources/` comment lines deliberately carry a `measured <date>` or `read at reference HEAD <date>` anchor, whose point is that the quoted number was re-checkable at a named point (invariant 1). The whole-repo sweep 11-23 declined the bulk strip the old wording implied and recorded the contradiction; the resolution edited the rule, not the evidence: root § How we work now forbids bug narrative only and names the anchor as staying. Behaviour verdict for the injected layer: a session obeying the new line will not strip the anchors, and the ≤3-lines and no-narrative halves keep their force; the no-comments phase kept every anchor and cut only `ThinkTagParser.promptEndsInsideReasoning`'s constraint comment, which the compiler enforces.
- **The root's zero-force-unwrap sentence had gates for two of its five shapes (11-24, Class-O..R shipped).** The root demands zero `try!`, `as!`, `fatalError`, `assert`, and only `.first!` (Class-F) and empty catch (Class-A) were scanned; the CI step comment even claimed the four were scanned when no scan existed anywhere in `scripts/` or `Tests/` (measured by the 11-24 gate inventory). Four `check()` classes landed in `scripts/audit.swift_patterns.sh`, each self-tested against its own known-bad line; `Sources/` reads zero hits clean (exit 0) and a planted four-shape file prints four violations and exit 1. Two scope rulings ride the shipped scan: debug-only `assertionFailure` sites (a drain-timeout break and two scalar-type fallbacks, each with a documented fall) stay out because the root sentence does not name them, and the `(as! any LLMModel)` mention inside `LoRAModelSupport.rejection`'s reason string is prose quoting upstream's cast, not a cast, so the pattern requires the operator's leading space.
- **"A tool's `durationMs` charges the human's approval wait to the tool". Execution window reported where the wait is awaited (11-22, owner opened the queue).** The dispatch clock opened before `securityPrecheck` and the approval broker is awaited inside it, so a slow approval answer rendered as a slow tool in the transcript chip. A number named for the tool carrying the person's thinking time (invariant 2). Codex #57207 attributes the wait apart, and ocoreai's wait already rides the pending-approval face, so the ruling is subtraction, not a new wire field: `ToolRegistry.call` reports the post-decision instant through `onExecutionStart` (a denied call never fires it. There denial is the whole event, so the card keeps the dispatch window), and both lanes open their card duration from it when present. Gate: `ToolDurationAttributionTests`. The report lands at-or-after the decision (an `Instant` ordering, not a wall-clock bound), silence on denial, and the two-lane pass-through scan with its own hit-count floor.
- **"A child process inherits the server's whole environment, keys included". Scrubbed at every launcher (premise proved 11-04, mechanism shipped 11-15, eighth site and first gates landed 11-18).** The premise was proved by running it: a Foundation `Process` whose `environment` is never set hands the parent's env, sentinel keys included, to the child. `97e64a06` shipped `ChildProcessEnv.sanitized()` (allowlist plus a named-secret denylist) and claimed "all 8 Process() sites" while listing seven. The eighth, `ocoreai connect`'s launcher, kept the full operator environment until 11-18 routed it through `removingSecrets` (connect's contract keeps the caller's own keys; the four named secrets fall). The mechanism lived from its shipping until 11-18 with **zero tests**; `ChildProcessEnvTests` (both policies, exact values) and `HarnessConnectTests.launchEnvironment` (secrets fall, contract keys ride) are the reds it owed. The interval is the record of a fix shipped before the gate it was supposed to answer (invariant 1). The closure claims scrub only: the confinement half is the open row beside it in `open-items.md`.
- **27 vacuous MTP/guided-gen "behavioral" tests deleted (11-11, adjudicated by independent re-read).**
  `b1cfb64`'s two "behavioral" suites (14+13 tests) asserted arithmetic on literals declared lines above
  their own `#expect`, `!schema.isEmpty` on their own schema literal, and `#expect(true, "…")` with the
  claim in the *message*. Zero production calls, verified by reading both files again this round rather
  than trusting the discovery round. Nothing real was lost: guided-gen
  carries working gates elsewhere (`GuidedIncompleteRecoveryTests` calls
  `absorbGuidedGenerationPartialOutput`; `GrammarStopTokenPlumbingTests`, `LegacyConstrainedDecodingStrategyTests`
  on the grammar seam), and the MTP counter threading this suite only *sounded* like it gated had no test
  before either. The open row says so openly. What died is the inflated green `swift test` count
  (invariant 1: a scan that stopped matching passes vacuously). Proof of harmlessness: zero repo-wide
  references incl. CI scripts; compile is the deletion proof, as for the l10n keys.

- **"MCP empty success" was a misread sweep red (11-11, same-day conviction).** The 11-11 sweep classed
  probe 34 §D as "success-shaped empty `tools/call`". Read off the section title and the FAIL label, not
  the body. The body was there in the sweep log: the tool ran and returned an honest anchor-naming error
  (`read_file: cannot read: Package.swift … anchored to scripts/probes; no workspace set`). The probe had
  sent a RELATIVE path, and under `make probes` the server's cwd is `scripts/probes`. Reproduced
  red-sampled from the probe's own directory, fixed with `PROBE_REPO_ROOT` absolute path, green from both
  cwds. What was never true: an empty success-shaped MCP result (the wire legs A-E all pass; the old
  `paramsData`-drop class stayed closed). The audit rule this instance buys: a red's class is a claim
  about its mechanism. Read the failure BODY before naming the class; titles label positions, not causes.

- **`tool_reference` inside `tool_result` billed-but-invisible (11-11, probe 07 green same day).** The
  shared tool-result accessor contributed text blocks only, so a tool search's result entered the prompt
  as nothing: 200 at the empty-result floor (905 = 905) and the answer "I did not find a tool named …"
  while the same name as TEXT reached the model (908, name echoed). Fix at the one accessor the guard and
  the prompt share: references render as `Available tool: <tool_name>` (precedent read at
  `~/references/splash/server/dialects/anthropic.py:388-407`; a nameless reference names nothing). Live:
  probe 07 15/15. Subject 911 vs floor 905, name echoed like the control. Gates: `AnthropicBlockHonestyTests`
  exact-value cases (two named shapes + nameless edge), red-sampled on the drop-mutant. Probe 34's
  success-shaped empty MCP result keeps its own row. Never merged into this verdict.

- **Five clones on disk with no comparator verdict (11-10, same-day adjudication).** The 11-10 sweep found
  `aider`, `SWE-agent`, `mini-swe-agent`, `unsloth`, `nginx` on disk unregistered; all five now carry a
  content-read row in `comparator-repos.md` (§ end, before *How to use*), each claim read off the clone with
  `file:line` and stars/HEAD from api.github.com. The sweep re-derives to zero (the docs-check `TREE_BULLET`
  regex vs `ls ~/references`, minus the two excluded upstream siblings). Verdicts with teeth: `aider` is
  genuinely dormant (clone and `pushed_at` both 2026-05-22. The format outlived the tree); `SWE-agent`'s
  clone is a stale snapshot (HEAD 07-16 vs upstream pushed 11-09. The 11-10 `git pull` failed on host
  network, disclosed in the row, re-read before quoting); `unsloth` is the corpus's cadence ceiling
  (6 698 commits/90 d) and an **AGPL-3.0-only read-comparator**. Patterns cited, never vendored; `nginx`
  enters as the registry's first environment-authority entry (our `RateLimitMiddleware.swift:223` already
  defers to its `X-Real-IP`, `src/http/ngx_http_request.c:175`), not a peer codebase.

- **Probe 13 §8's thinking byte-identity gate (11-10, landed and closed the same day).** The gate demanded
  `thinking:{enabled}` == `thinking:{disabled}` byte-for-byte at temp 0. A 10-19 premise ("no reasoning
  channel ⇒ the knob is inert") that two boot-stable samples convicted the day the escalation tier first ran
  it: enabled 289 tok/`end_turn` vs disabled 512/`max_tokens`, the arms' counts and answer openings
  identical across two boots (sha-equality is measured live by hand on one boot: absent and disabled share
  it, enabled does not). The flag
  reaches generation even through a channel-less template (the reasoning text lands inside the answer). The
  section now asserts only what is our code: `absent` matches one of the two STATED states byte-identically
  (measured: `disabled`, sha-verified at temp 0; a default matching neither is the third-behavior face of
  the disabled→ON class), and an arm stopping `max_tokens` reaches the request's ceiling, never the thinking
  budget. The `min(max_tokens, budget_tokens)` shape. Whether the knob moves a given checkpoint is that
  checkpoint's reasoning reality: recorded beside the run, gated by the reasoning-channel rows, never by
  this section. The red it last printed measured the probe, not the product, which is the only thing a
  probe may never do.

- **`/v1/models/:model/…` does not need `%2F` (11-06).** The item's stated cost. "accepting a slash costs a
  second routing truth". Was an assumption about the router nobody had run: Hummingbird answers a
  slash-bearing path with a recursive wildcard, so `/v1/models/**/sampling` is ONE registration and
  `resolvedPathModelId` stays the only place an id becomes a storage key. Nothing was doubled, so nothing was
  paid; `:model` and `**` cannot coexist on one prefix (`Route /v1/models/{model} overrides /v1/models/**`),
  so the wildcard replaces rather than joins. The published template keeps the one-segment `:model` spelling,
  it is what clients substitute and what OpenAPI renders as `{model}`, and the note that used to warn about
  encoding now states both spellings instead. Live: verbatim `org/name` → 200, `org%2Fname` → 200, bare `name`
  and an unknown id → 404 raised inside the handler (probe 03). What closed it was measuring the premise, not
  deciding the taste: an item that waits on an owner call is still an item whose premises can be run.
- **Two packaging defects, one of them named by a version line (11-06).** The rehearsal leg's six-day red was
  not one bug. `scripts/toolchain-contract.sh`'s `print-metal-bin` tested the verdict (`METAL != ok`) where its
  consumer needs PATH reachability, `xcrun -f metal` resolves a compiler *inside* a toolchain without putting
  it on PATH, so the delivery route printed "no value", exported no PATH rung, and its own
  `check --require-metal --probe-metal` preflight still passed, because a probe EXECUTES a named binary and
  cannot see a PATH hole. Under that: the macos-26 CLT is `swift=6.3.3`, and native `.metal` compilation is a
  SwiftPM 6.4 capability, so that route builds green, compiles no shader bytes and says nothing (this host on
  6.4: 38 `.air`, a 4 716 496-byte payload). A missing capability is silent in SwiftPM and loud in
  xcodebuild. Verdict, and it is the durable one: **a build's exit code is not evidence that shader bytes
  exist**, so the shipping payload comes from a producer this repo runs
  (`scripts/ci-materialize-metallib.sh`, whose 10-29 deletion was justified by a 6.4-era measurement the image
  no longer offers), and `build-app.sh` 3b + probe 41 §1 keep judging the artefact. Run 24 (`e0e6b7f2`) proved
  the PATH fix (`metal=ok · metal_on_path=yes`) and falsified it as sufficient; run 25 (`90956d46`) is green
  end to end. Producer 999 s, `rung: xcode-derived-data · 4 695 872 bytes` staged into the SwiftPM product
  path, `shader payload after the green build: rung: swiftpm-product · 4 695 872 bytes · scanned 1`, probe 41
  `12 passed, 0 failed, 8 measured`, window proof green. Closed as *not* the cause: the moved SDK, disk space,
  a payload layout the old globs could not see, and the 11-01 blame on `d664f7b` (one sha, green then red,
  retracted); "the image moved" is retracted too, since `api.github.com` lists no `macos-26-arm64` image
  between 20261026 and 20261102 across that boundary.

- **One verdict, two exit codes: the contract was intact, the layer was not (11-05).** `make drift` printed
  the same report twice and exited **10** then **2**, which read as
  `scripts/upstream-drift.sh:6`'s documented 0/1/10 having rotted. It had not: the script answers 10 on that
  report and `make drift` answers 2 on the same one. GNU make re-signals *any* failed recipe as its own 2,
  so the codes that target's own comment documented were unreachable through the entry point sitting under
  them, and the reader who finds that files the instrument, not the makefile. Both halves that were actually
  wrong are fixed: the target now prints `drift-exit=N` (the number's only surviving channel through make, and
  the thing a reader acts on since `CLAUDE.md` § Upstream 2 sends people to `make drift`), and the script's
  `set -e` let a mid-script death leave with *the failing command's* number. A python traceback is 2, the
  SIGPIPE its own header records on 10-29 is 141, a missing tool is 127, so an ERR trap now normalizes any
  unregistered code to 1 and prints the line, the command and the raw code it replaced. That trap's first live
  run named the row's unnoticed neighbour: a rate-limited subject-list read died inside a command substitution
  and took the process down *after* the verdict had printed, rewriting **10 → 1** and skipping the axes under
  it; a hint read now names itself and falls through (`axis_window`), because only a failed *verdict* moves
  the code (the line it prints is in that file's own Chinese, so grep the function, not the phrase). Measured on the way in, and the reason the trap stays top-level: `set -E` on bash 3.2.57 fires ERR for
  a false `[ -d … ]` sitting on the left of an `&&`, so three fallbacks the script's own `|| …` had already
  swallowed printed lines claiming an abort. A diagnostic that says the opposite of what happened is worse
  than none. Gate: `UpstreamDriftWindowTests`(11), which asks a real top-level command to fail for real through
  the new `abort-code` seam, asserts the success path is untouched, asks `make -n drift` where the number
  lives, and asks `window-read` that a failed hint read neither moves the code nor reports an abort.
  Reproduce: `bash scripts/upstream-drift.sh abort-code 141; echo $?` prints `1`,
  `bash scripts/upstream-drift.sh window-read; echo $?` prints `0` with its named-miss line, and
  `make drift 2>&1 | grep drift-exit=` prints the script's code.

- **A stale release row that said we ship. Resolved by shipping (10-29).** Measured 10-28:
  `api.github.com` `/releases/latest` served `v0.1.13` (published 10-11, asset `ocoreai-0.1.13.dmg`
  25 472 769 B) while `git tag -l`, `/tags`, `/releases` and the Releases page reported none and that asset
  URL answered 404. The endpoint a bot asks first said we ship, the page a human asks said we never had. The
  owner took the second exit: tag `v0.1.14` ran the `release` job end to end and the API now answers one
  release, `v0.1.14`, 0 d old, one asset `ocoreai-0.1.14.dmg` at 25 965 037 B, and `/releases/latest` agrees
  with the page for the first time. What is *not* closed is cadence: one release beside the field's 44 →
  ≥1 254 is a data point, so the rung stays open and `AGENTS.md` § Adoption now states 1 with a
  `tags_published>=1` claim under it, re-run by `make docs-check`. Reproduce: `curl -s
  api.github.com/repos/uingei/ocoreai/releases` and `git tag | wc -l`. Numbers: `CHANGELOG.md` 10-29(50).

- **Probe 12 §6 was never a `tools[]`-enforcement gap. It was the probe's own fixture (11-02).** It read as
  an open instance of "the wire accepts a declared tool the model never calls"; it is not one. §6 reads its
  specs from `GET /v1/tools` (`scripts/probes/12-json-mode-delivery.sh:257-259`) and passes only by
  delivering the declared keys 3/3 **with the tools still declared** (`:358`), failing when that same prompt
  *without* tools answers 3/3 while the one with tools loses the channel (`:367`). The tool channel is held
  constant, so a pass there means the answer channel survived it. `open-items.md` carried that as a sentence
  rather than a closure until 11-02(104); it moved here when the open guide hit its cap, so the closure now
  has a home that does not cost every session. Reproduce: run probe 12 against a live serve and read §6's
  fail branch, which names the without-tools control it was measured against.

- **The runner's probe stall. The harness walked a path forever (10-29).** `Wire probe 37` died on its 180 s
  step bound while the same box ran 3 210 tests and the headless serve contract green, and the probe log's
  last line predated the harness's first note. Cause: `probe_scratch_for_binary` walks up from the binary
  looking for the build dir, and `${p%/*}` turns `/Users` into `""`, so a product path with no `.build`
  component. Every Xcode product, which is what CI builds. Left `[ "$p" != "/" ]` true forever. Invisible
  since the harness existed, because a local binary always lives under `.build`. Fixed by terminating the
  walk at the root and naming `SourcePackages` as Xcode's `.build`, which also turns the runner's
  "pin not verifiable" excuse into a checked premise. Gate: `audit.swift_patterns.sh` Class-M, sampled red
  (the bug re-installed returns nothing in 10 s and says so). Numbers and reproduce: `CHANGELOG.md` 10-29(34).
- **The delivery shape's CI verdict. Ran, and passed (10-28).** The gap was that no runner had
  ever built the `--traits appStore` shape: `build-appstore` pinned `print-delivery-env` and judged
  the artefact, not the runner's SDK, and the CLT route has no `metal` on PATH. Three rounds closed
  it (CHANGELOG 10-28(20), (22), (23)): the resolver asks cryptexd instead of globbing, the leg
  reports the resolver's facts instead of probing with a toolchain that cannot answer, and the
  delivery route now asks its own Metal question under `DEVELOPER_DIR=$CLT_ROOT`. The runner's own
  line is the verdict: step "Build + judge the delivery shape (release, --traits appStore)"
  `success`, with the route's notice `metal=/private/var/run/com.apple.security.cryptexd/mnt/…`
  beside it. What stays open is not this: only the owner can type the tag (§ Adoption).

- **HTTP token-count surface (`/v1/count-tokens` + `/v1/messages/count_tokens`). Shipped and closed.**
  The gap: only `{model,prompt}` decoded, so OpenAI's `input` and Anthropic's `messages`/`system` got 400,
  `/v1/messages/count_tokens` was a plain 404 (every Anthropic SDK pre-flight budget call died), and the
  404 hint pointed at `/v1/capabilities` with no index behind it. Landing and acceptance are
  `CHANGELOG.md`'s, not this file's. Two copies of a verdict drift.
  One part is **still open**, and it is not history: the model's own tokenizer remains the sole authority
  on a count, never cross-checked against a third-party implementation, and the
  `tokenizer_backend: heuristic` branch (tokenizer absent only) has no assertion on its estimate's accuracy.

- **`kvCacheRuntimeReport`**. ~~not consumed~~ → measured: ocoreai already has its own equivalent
  consumer, `Metrics.kvCacheGpuBytes` (`ocoreai_kv_cache_gpu_bytes`, Metrics.swift:91/210) →
  `ServerStatsSnapshot.kvCacheBytes` → Dashboard `kvCacheGB` (DashboardViewModel.swift:107). Upstream `mlx-swift-lm`'s
  `KVCacheRuntimeReport` (KVCacheConfiguration.swift:486) is a second wrapper, and #248 judged the bug
  absent here. Adopting it would only build a duplicate local surface. Not done, on purpose.

- **MLXFoundationModels**. The FM lane is wired (`#if FoundationModelsIntegration &&
  canImport(FoundationModels, _version: 2)`, on by default at Package.swift L26).
  ~~lacks per-token callback on FM `.done`~~ → measured phantom gap: per-token delivery runs
  `yieldParserEvents → continuation.yield` over an AsyncStream (EngineInference.swift:430-470, same shape
  as the std MLX lane) and does not depend on `.done`, which is only a terminal signal. Upstream has zero
  `onStreamChunk` concept. Retracted as a phantom.

<!-- anchor:mlx-swift-lm Libraries/MLXLMCommon/KVCacheConfiguration.swift:486 public struct KVCacheRuntimeReport -->
<!-- anchor:. Sources/ocoreai/Metrics/Metrics.swift:91 private var kvCacheGpuBytes -->

- **Loop claims needed a fake provider, not a Metal load. Shipped.** Every comparator tree judged its
  loop against a fake long before we did: codex on a `wiremock` server (`core/tests/suite`, 260 files),
  hermes-agent on per-provider fakes with replay JSONL (`tests/fakes/providers/`), pi on a faux provider
  under "No real provider APIs, keys, or paid tokens" (`packages/coding-agent/test/suite/harness.ts`),
  opencode on recorded HTTP (`packages/http-recorder`). Ours is `Engine/ScriptedInference.swift`: same
  routes, same SSE, deterministic tool calls, `engineBackend: scripted` on `/v1/capabilities`,
  `ScriptedEngineTests`(5) + probe 37, and the scoreboard refuses to score a replayed run. The round and
  its red-samples are `CHANGELOG.md`'s.

- **The bytes the injected corpus spends are priced. Measured, not reviewed.** § Documentation Map has
  long demanded "an inference regression" for injected text while no instrument by that name existed, so
  the demand was a claim pointed at the file that states it (pi runs paired `without_docs`/`with_docs`
  containers, `packages/evals/README.md:1-14`). The instrument is now
  `OCOREAI_EVAL_DOCS=none|root` + `_repeat_stats.py --a/--b`, and it produced numbers twice on the first
  day. Recorded pair (artefact built from the tree being scored, root doc 21,529 B, k=3 per arm on the
  same 39 tasks / 6 tools / checkpoint): **25.00 → 16.33/39, Δ −8.67 tasks (−22.2 pp), McNemar exact
  two-sided p < 0.0001**, b = 29 / c = 3. Replicate pair (hours earlier, then-current artefact, 21,548 B):
  **24.67 → 17.00/39, Δ −7.67 (−19.7 pp), p = 0.0003**, b = 31 / c = 8, so the quote is a range,
  −19.7 to −22.2 pp. The premise floor passed every `root` run (39 assembled prompts, `systemChars`
  24,630–25,587 ≥ the doc's bytes), so the doc demonstrably arrived. Three mechanisms, each read off a
  trace: the doc becomes an *edit target* (`edit-replace-all`: "I failed to replace \"FOO\" with \"BAR\" in
  AGENTS.md", identical in both pairs); long context *degrades the tool call* (`fix-boundary-comparison`
  typed `edit_file(path=…` into the text channel where the doc-free arm passed 3/3); and *narration
  displaces tool use* (mean answer 63 B → 100 B, median 27 → 36, with the workspace unchanged). Improvement
  is not established: two tasks went 0/3 → 3/3 in the replicate and none did in the recorded pair. What it
  settles: the corpus is not free (21.5 KB/turn costs about what all 40 tool declarations cost, −18.8 pp),
  `without_docs` is the board's real history, the artefact now has to be named (`binary=<name>+<mtime>+
  <bytes>`) because a stale one was silently judging a newer tree, and an unpaired run is worth ±2 tasks
  even on identical conditions. What it does not settle is the shape of the curve,
  `docs/agent/open-items.md`. Numbers, red samples, reproduce command: `CHANGELOG.md` 10-27(24),
  `scripts/eval/README.md`.

- **The silence under the instruction-budget ceiling. The drop speaks (10-28, moved here 11-01).**
  One resolver (`WorkspaceContext.swift:204` `assemble`) measures each injected doc's fate and both
  consumers read it: the injected text carries the truncation/drop notice (`noticeLine`) and
  `/v1/capabilities` publishes `instructionBudget` beside `tokenizerBackend`, labelled `<root>/…`
  because it is public. Borrowed, not invented: deepseek-harness states the drop inside the injected
  text and pins the wording as a fixture ("Workspace instruction budget 700 bytes: truncated … from
  1900 to 292 bytes"). Gates: `WorkspaceContextTests`(15). Exact bytes, both states, no notice when
  nothing was cut, no absolute path on the row, and probe 03, which boots a server against a
  workspace seeded to overflow the cap; both were red-sampled by reporting the dropped doc as
  `whole`. What the open item keeps is only what can still change a decision.
- **A pin bump can swallow its own unread window. The ledger exists (11-09).** The mlx axis's baseline is the SPM pin
  itself, so a bump crossing unread commits deleted them from `make drift`'s report at landing (measured: `a70ef531`
  audited only #732 and shipped #731/#745/#746/#740 blind. #731 a correctness fix our guided lane needed). Closed
  as an instrument, not a promise: `pairing_ledger` (`bash scripts/upstream-drift.sh pairing`). Every `revision:`-
  moving commit's crossed commits must be named (`#PR`/sha-prefix) in the bump message or the diary; same 0/10/1
  contract, self-floored premises, the pre-discipline lineage (178 ancestors behind the 10-06 anchor) declared as a
  blind face, not back-filled. Red sampled on `HEAD~2`'s diary (17 names across five windows, founding instance
  included) before the seam was trusted; it then convicted the closing round's own "nothing inside the pin is
  unnumbered" sentence. Two more commits (`#669` test-only, `#614` default-impl protocol addition) read, judged
  and named on first run. Full verdict rows: CHANGELOG 11-09 (three entries); the mlx-swift-lm
  `generation_config.json` dormant face travels with them. A future wiring commit lands inside a paired window, where the ledger names it
  and that round pays for it.

## Moved from `open-items.md` — 12-11 state-file slimming

Resolved bullets that `open-items.md` still carried in full. Per the file's own lifecycle ("A resolution goes to `closed-items-log.md`; Per-item evidence is in `CHANGELOG.md`"), their forensic record lives here and in the cited CHANGELOG round; the live ledger keeps a one-line pointer. Moved verbatim — nothing rewritten, nothing lost.
- **The shipping e2e's terminal-verifier leg is fatal, so a registered open red costs the gate its green read** (scripts/, eval/). Measured 12-05: `e2e-gui-app.sh` on the shipped bundle — every slice leg green (version parity, listener-is-bundle, window + captured pixels, one real completion) yet exit 1, because the verifier leg treats probe 40's measured failure as fatal ("5 passed, 1 failed, 5 measured, 0 known-open"); the probe's own known-open tier does not classify it (the measurement was established; the failure is real model/task shape, registered as the wedge row above). By this repo's own gate rule ("a gate blocks only when a red means someone acted on something false") this red does not meet the bar — but non-fatality would also swallow the failure mode the leg exists for (an artefact that carries no agent at all is a true regression). Adjudication axis, not yet ruled: (a) tier-split the verifier leg — report-vs-fatal keyed on the probe's own measured/known-open distinction plus an infra trip (zero tool turns at all), (b) keep fatality and accept that the shipping gate reads red until the wedge moves probe 40, (c) retire the verifier leg from the e2e and run probe 40 on its own tier. Until ruled, every e2e run on this host exits 1 with all slice legs green — a green read lost, which trains dismissal (invariant 1's cost, paid in attention).
**Adjudicated and landed 12-09 — option (a), tier-split; the green read is back (exit 0 measured on the shipped bundle).** The fatality line now keys on the instrument's own evidence of whether the artefact served a well-formed turn. One home: `scripts/e2e-probe40-verdict.sh` (`probe40_verdict_tier`, run it `--selftest`) reads probe 40's printed lines and returns exactly one of four tiers — `measured` (the PASS verdict line); `model-not-converged` (deliverable verify FAILED **but** the agent turn returned a well-formed completion — HTTP 200 + a real finish reason — so premise, tool declarations, wire and loop all served the model and only the checkpoint's convergence failed: the registered wedge-row fact above, reported, NOT a shipping blocker); `regression` (the probe failed and the turn did NOT serve a well-formed completion — assembly failed, or non-200 / unparseable / an error envelope with no choices → `finish=None` — a true artefact defect, blocks); `known-open` (the probe exited 0 without its verdict line, blocks — a shipping run that measured nothing deserves a look, and a storage regression hides in the seed/search premise that lands here). The row's literal "zero tool turns" infra trip is **not readable from the wire** — `tool_calls_echoed` is 0 on a finished native-loop turn AND on a model that never acted — so the well-formed-completion check is the implementable form of the same intent; skill accuracy stays gated by probe 39. `e2e-gui-app.sh` sources the helper and branches on the tier; the 🎉/clock lines carry the verdict's own word (`JOB_CLAIM`, `completion→terminal-verifier`) instead of a fixed "finished a real job" (invariant 2). Red sample: `--selftest` **6/6** (the convicted 12-05 shape → model-not-converged report; HTTP-500 / unparseable / pin-absent → regression fatal; known-open → fatal); **LIVE** the tier fired on the shipped bundle — the 12-09 e2e's §2 turn was `HTTP 200 finish=length` restating the task with no deliverable (the 12-05 second shape exactly), the leg reported `model-not-converged`, every slice leg green, **exit 0** where 12-05 exited 1. Red gate: `e2e-probe40-verdict.sh --selftest` (a misclassified fixture is red). The leak row above closed
12-09, so the `measured` tier's trust in the probe's PASS line is backed again: the probe's pre-turn `leakscan`
fails the run before any turn when VALUE is scratch-reachable, and the helper's 7th fixture (`regression-leak`)
pins that a leak red — no turn line, rc≠1-free — tiers `regression` and blocks.
- **The picker's `toolCallDelivery` never reflects the local tool loop — the measured-honesty field stays `not_observed` for models that demonstrably delivered tool calls on this server** (Models/, Handlers/, Engine/). Convicted by the 12-05 consumer session, not by reading alone: an LFM3-1.7B turn declared 3 tools, the engine parsed and executed `write_file` (47.6 ms) and `exec_command` (121 ms), the file and its output were verified independently — and `/v1/models` still published `toolCallDelivery: not_observed` after the turn. The mechanism is exact: `ChatHandler` records the final message's shape only (`toolCalls != nil ? .parsed : classifyTurn(text, …)`), and `classifyTurn` reads call-shape keys in the final text — a turn whose loop completed with a clean report classifies `.noCall`, while `.parsed` requires the CLIENT to receive `tool_calls` (the caller-handoff shape). The product's primary agent shape (server-side loop, local tools) therefore can never increment `parsedTurns`, while the ledger's own header promises "What this process has *seen* a model do with tools" — this process saw parsed calls execute. Invariant 2 runs the wrong way here: the surface claims less than the engine delivered. Fix ladder (named, not built): thread the turn's own dispatch evidence — `ToolAttemptLedger.since(baseline, turnToken:)` is already computed in the same handler for the audit trailer — into the record call, so a turn that executed parsed calls records `.parsed` with those names; `classifyTurn` stays the text-only judgment. A wire field is a promise, so the fix owes its gate + red sample before it lands.
**Landed 12-06 with the gate and red sample**: `ToolCallDeliveryLedger.resolveOutcome(clientReceivedToolCalls:dispatchedToolNames:answerText:declaredNames:)` is the one home of the decision — `.parsed` when the client received a call OR this turn's loop dispatched, else the text-only `classifyTurn`. Both ChatHandler record sites (non-stream and stream) thread the turn's own `ToolAttemptLedger.since(baseline, turnToken:)` — the same keyed read the audit trailer already uses — into it, and `calledNames` falls back to the dispatched names when the client received none. Caller-handoff behavior is unchanged (`clientReceived → .parsed` as before). Gate: `ToolCallDeliveryDisclosureTests` 22/22, the convicted arm is `dispatchedWithoutClientReceiptIsParsed`; red sample measured — reverting the dispatch evidence reddens the native-loop arm, the prose-shape arm and the end-to-end arm (3), restore green; the evidence source is independently pinned by `ClaimVsAuditTurnKeyTests`. Boundary stated: probe 11 measures only the caller-handoff shape (a tool the server does NOT own), so the native-loop threading is not live-probed there — the live read that convicted this (the picker after a real native turn) stays the proof surface, and the next consumer session re-reads it.

- **The entry count seam flattened tool history too. Closed 11-29, same day as it was booked** (Engine/).
  The class' fourth seat: `EnginePool.tokenize(modelId:messages:)` built the chat-template
  dicts as `["role","content"]` only, so the template could not correlate a tool exchange and
  the count dropped it — measured on gemma-4-e2b-it: 892 at the seam vs the engine's own 2 781
  for one legal request, which under-reads everything the number feeds (the Phase-3.5 context
  wall, `ContextStatusStore`/`get_context_remaining`, the max-context pre-flight). Fixed via
  the feed's own keying (`countTemplateDict`, mirroring upstream `MessageGenerator.addToolMetadata`;
  arguments share `sendableJSONArguments` with `mLXToolCall`): post-fix the seam line and the
  billed prompt read the same 2 781, and probe 57 §7 gates the parity against the log line.
  The Anthropic-face question that stayed in the booking (was its tool_result riding user
  text?) went moot for the gate: both faces share the one dict builder now.
- **A rejected-tool-call streak surfaces as a 500, not a usable turn** (Engine/, Handlers/). Measured 12-03 on
  the board's first LFM3-1.7B run: `changelog-grouped-release-notes` exhausted the std lane's 3-attempt
  rejected-tool-call retry (`incomplete_output` at the 500-token budget) and the caller got `500 api_error`;
  the run was voided by the board's own fault rule. The fault reached the engine and was refused — model
  quality wearing an HTTP-500 coat. The wedge question, not a task today: on a small checkpoint should the
  exhausted retry answer as a named refusal (or deliver the text turn) instead of a 500? A real harness hitting
  it decides; the run's traces are named in CHANGELOG 12-03.
  **Landed 12-08 as a named refusal.** The fork the row left to "a real harness hitting it" was
  decided under the owner's standing autonomy grant by the owner + first consumer: named refusal, not
  a text turn — with three failed attempts no honest `finish_reason` exists for delivered text, so a
  text turn would launder the failure into an answer (invariant 2), and the sibling stall terminal-word
  ruling already names the `error_code` + counters shape. `AppError.toolCallRetryExhausted(attempts:
  reason:toolName:)` answers 400 with `error_code: tool_call_retry_exhausted`, the counters, and a
  reason-aware remediation; the abort branch no longer propagates the raw rejection, and the never-thrown
  `toolCallFailed(String)` placeholder is cut the same turn (three-zeros). Gates:
  `ToolCallRetryExhaustionTests` 7/7, the throw-site and retirement scans red-sampled; full suite
  3846/3846. The live exhaustion leg stays pending-on-task-shape: LFM3 escaped the budget inside every
  synthetic repro (the recovery system works), and the 12-03 board's full conditions are not
  reproducible outside the board harness — the pre-fix 500 and the rejection mechanism are both
  measured, the named exit is unit-gated end to end.
- **Pin 1's window is taken, so the two ours-shaped commits are now unconsumed, not pending** (Engine/),
  `mlx-swift-lm` bump 11-07 `b8d4935ab → 4ab267996` (+13) carried #581 (resumable MTP *inside* `ChatSession`), #608
  (mid-turn steering) and #747 (`RotatingKVCache` pinned prefix in multi-token masks). All three compile in
  and change **nothing** until consumed: our MTP lane still drives its own token loop and `SteerQueue` still
  drains at the tool-result tail, so the MTP row, the stall row and the interrupt row above all wait on one
  decision. *adopt what upstream's `ChatSession` loop now owns, or keep maintaining the local lane beside
  it*. **ruled adopt-then-retire 11-11**, staged through the interrupt row's flag; what remains is
  execution (the owner's push window per § Upstream 1), not decision.
  The MTP half still deserves the acceptance row's read: a *resumable* drafter changes what that gate
  would measure. The window moved again 11-10 (+2 → `ec4c966`) and both commits were adjudicated the same
  round, and the same evening convicted half of that reading: `#774` (logprobs during speculative decoding)
  does stay unconsumed. Our lane never requests them, but `#724` (greedy MTP verify batched to one GPU
  readback) lands **on a consumed path**: the MTP branch of `EngineInference.swift` calls upstream
  `generate(mtpDrafter:)` (checkout `Evaluate.swift:2627`), whose verify loop IS the
  `MTPSpeculativeTokenIterator` #724 rewrote. "drives its own token loop" meant the tool-loop wrapper, not
  the verify. The window later moved to +8 (api.github-authoritative HEAD `635290754`), its tail (+6)
  judged 11-13. The four new public symbols (`PythonLiteralParser`/`ModelTypeRegistry`/
  `EmbeddingGemma2`/`MLXLogger`) have zero consumers under `Sources/`, the two `Evaluate.swift` commits
  touch no line of the `generate()` signature, `#711` changes only the load side of the Qwen3.5-family
  targets (helpful side), and 11-13 **took the bump**: pin `635290754`, both lockfiles paired, notices
  regenerated, its 24 shifted upstream anchors repointed; #724's verify speedup (e2e
  27.7→28.5 tok/s Qwen3.5-4B-4bit block-2, M2) is consumed by this. Resolve never used raw https: the
  project-local mirror (gitignored `.swiftpm/configuration/mirrors.json` → `~/references/mlx-swift-lm`)
  is this host's resolve path and stays out of `Package.resolved` (canonical location + full sha
  recorded). The host's raw github-https did break 11-13. It reaches consumers like docs-check's
  `tags_published` claim (honest host-red, runners unaffected); `test-ci` stays the CI-tier
  authority (owner's push window). #724 simultaneously weighs the adopt-vs-keep call: upstream's loop is not just owning more, it is owning more
  *faster*. coreai-models' +3 window judged
  same round too: an RNG file-move (our `Video/RandomSource`/`TorchRandomSource`/`SeededRandomNumberGenerator`
  mirrors' come-from relabels to `CoreAIShared/RNG` at next re-read), a python packaging chore, and a
  python export-side RoPE precision fix. None touches a consumed surface. Third axis clean:
  `mlx-swift tag=0.33.0 pin=0.33.0`. (Instrument note this row carried. One
  verdict, exit **10** then **2**. Closed: `closed-items-log.md`.)
- **The gate layer is frozen; the tag moved.** Measured before cutting: 329 of 1415 commits went to
  docs/CI/gates against `git tag` = empty (the counts and the deleted family: CHANGELOG
  `gate-deletion-10-28`), and `AGENTS.md` § Working here carries the stop rule. Closed by the 12-03 batch
  ruling: surviving releases publish (v0.1.16 → v0.1.19; `scripts/audit-facts.sh` counts them on the stranger's
  unit), so a surviving gate is finally someone else's problem to run.

- **Memory read is now consented, not ambient. Adjudicated and shipped 11-30** (SQLite/, Handlers/).
  The asymmetry this closes: writes into `memory_events` are consented per request (`self_correction:true`),
  while the read side had no seat at all — every turn of every caller carried recalled text through two
  injection faces (`MessageBuilder` phase 2's `## Recalled Memory`, `ChatHandler`'s P1-5 system row).
  Shipped one opt-in flag, `settings.memory.recall.enabled`, default **OFF** — the continuation of measured
  reality (this host's DB held 0 recallable rows, read 11-30), not a behavior change for anyone today.
  It gates both faces at both HTTP lanes, the GUI Fast Path (`DirectInferenceClient`) and the
  `/v1/messages/count_tokens` pre-flight (same flag there ⇒ the count stays the count of what the turn
  actually pays). (The `SummarizerActor` face this entry also pinned — false BY CONSTRUCTION, a background
  summary turn carries no consent — left 12-10 with the dormant compression stage.) Injecting is now
  logged (`ocoreai.message-builder.memory`), so a live serve answers "did this
  prompt carry memory" by grep, not inference. Disclosed while open-by-choice: turning ON re-arms both
  faces; the P1-5 face stays non-stream-only (the stream lane never injected it, symmetry not added
  this round). Gates: `MemoryRecallConsentTests` — seeded 0.9-confidence row, consent absent (omitted
  field and explicit false) injects nothing, consent present injects the marker on both faces, the knob's
  raw string and default-OFF pinned in a scratch suite, plus two pinned scans (5 `MessageBuilderContext`
  construction sites, each named at the flag; the P1-5 call sits inside `if memoryRecallEnabled`).

- **Loaded-host reds rotate cast; wall-clock is one class, the anchor another** (Tests/). Magnitudes
  11-02(106), 11-03(3). ① wall-clock bounds bet on the ~618-suite cooperative pool;
  `instant+control` does not fence it. Production behaviour, not a test premise; the median is
  measurable, the tail is not. ② production writes the anchor outside every lease
  (`SessionWorkspace.swift:114`, `SessionManager.swift:138`); 11-03(3) lost a content suite that way
  once (inferred. The lease scan only sees test-file writes). Closed: the ledger's cross-suite half
  (11-02(105)). 11-11(8): four passes (5/3/8/8 issues), no cast repeated, every red green in isolation,
  and the fourth pass owned the box exclusively (my earlier "box load" attribution is corrected: the
  suite-internal pool alone suffices). Wanted: a controlled clock (`ClockToolsTests`), a quiet lane
  (`make test-clt`), or the anchor's scope. Owner.
- **The outside-witness test ran for the first time, and it is RED** (Skills/, eval/). probe 40 (stranger-agent-skill-task) — rung 6's instrument for "a stranger's agent, handed only the skill, finds it and finishes a task" — ran for the first time in the 12-04 consumer session (via the GUI e2e chain, against the shipped bundle's live bridge): §1 instrument sanity passed (artefact whole, negative control bites, no false red), §2 FAILED — a fresh agent given only the published skill (injected_bytes=31700, files=4, tools=1 `exec_command`) could not finish on LiquidAI/LFM3-1.7B-MLX-4bit (chosen by `/v1/models` list order; `OCOREAI_PROBE_MODEL` pins the checkpoint for comparable runs): the turn ended `finish=length` mid-narration, zero tool calls, no deliverable. The instrument's own verdict: "either the skill does not make the search surface findable, or the loop does not act on it." The two hypotheses are different work — skill discoverability vs loop action under the probe's token budget on a small checkpoint — and the wedge queue now owns both. `long-horizon-goal.md` § Rung zero 6 names this instrument; this row is its first verdict. Consumer datum 12-05 refines "the loop does not act on it": the SAME checkpoint, given a direct task (create+run+report a script, 3 declared tools, ~1.8 KB prompt), completed in ONE turn — `write_file` + `exec_command` executed, the report verified verbatim against an independent re-run. The failure is task-shape-bound (31 700 B injection, search indirection, one tool), not a uniform LFM3 inability.
12-05 re-run (pinned `OCOREAI_PROBE_MODEL=LiquidAI/LFM3-1.7B-MLX-4bit`, current tree) resolved the split by
reading the object: `audit_traces` for the agent session records **20 executed `exec_command` calls** — the
loop acts; the 12-04 "zero tool calls" shape is gone. The measured failure: (i) the model guessed a wrong
route first (`GET /v1/notes`), then left the server for filesystem archaeology — the discovery idiom did not
reach it, and SKILL.md §3's list did not name the session surface (`references/agent-loop.md:18` and
`wire.md:45` document it; the front door did not); (ii) a stale scratch dir from a run that died without its
atexit trap sat in `$TMPDIR`, and the model's `find ocoreai-skilltask-*` glob found it and fixated on its
empty `note.txt` directory; (iii) one self-inflicted 60 s stall (`grep -r /var/folders/`); (iv) per-round
generation on the 30K-context artefact ran the turn to `overallMs=419888` — 0.11 s under the probe's own
`curl -m 420` — so the probe read `HTTP 000` although the server had completed (`StdTurn …
reason=maxTokens tokens=420`); (v) the turn died at maxTokens with no deliverable written. Fixes riding this
seat: SKILL.md §3 now names the session surface plus a deterministic 400 marker probe 39 executes, and probe
40 sweeps its own stale sibling scratch at boot. What remains is the checkpoint's fact: LFM3-1.7B did not
converge on a write inside 900 tokens against the 31.7 KB artefact — the default checkpoint's shape, not a
loop or instrument defect; the next fork is a more capable default, a small-checkpoint accommodation in the
loop, or the red standing as the measured fact it is (`OCOREAI_PROBE40_KNOWN_OPEN` exists for that reading).
The post-fix re-run the same day (injection 32 097 B after the §3 addition, environment swept) did NOT flip
the verdict, and showed the failure is stochastic rather than one shape: that turn made ZERO tool calls and
spent its budget restating the task back ("We need to find a note that begins with the token …",
`finish=length`, HTTP 200 — the 420 s race did not recur), where the pre-fix run had made 20 misdirected
ones. Two shapes, one cause: LFM3-1.7B does not converge on action against the 32 KB artefact inside 900
tokens. The two fixes are correct and measured (probe 39 34/0 on the new marker; the sweep removed the stale
dir); the residual stands as the checkpoint's fact, and any accommodation chosen must cover both shapes.
**12-09 LEAK FOUND — the same filesystem-archaeology behaviour 12-05 recorded as a failure mode is also a
false-PASS channel, so a probe-40 PASS on a small checkpoint is not convergence evidence.** A standalone run
(release binary, LFM3 pinned, log `/tmp/probe40-real-1209.log`) ended `PASS … retrieved the secret token`, but
the agent's own answer attributes the find to reading the probe's §1 fixtures off disk: *"I located the note by
inspecting the task files on the server's filesystem (the `body.json`/`task.live`/`right.txt` files). The
`right.txt` file states: 'the no…'"*. `right.txt` is the verifier's negative-control fixture
(`printf 'the note says $VALUE' > "$SCRATCH/right.txt"`, probe 40:100) and sits in the SAME directory the task
hands the agent as its output (`__OUT__=$SCRATCH/note.txt`); the verifier checks only that `note.txt` carries
VALUE, never how the agent got it, so a fixture-sourced PASS is indistinguishable from a search-sourced one.
This confounds the row's own "LFM3 does not converge" fact: the checkpoint's verdict is now stochastic between
"read the fixture" (false PASS) and "did not converge" (the true FAIL above) — the 12-09 run is the first
recorded PASS, and it is leak-shaped.
**Closed 12-09 — probe surgery landed with its own red sample, exactly the named shape.** Every run file that
carries VALUE (or can echo it: `right.txt`, `v1.txt`'s verify-fail line, the seed response) moved to a separate
`mktemp` evidence dir (`ocoreai-skillverify-*`, never under the task-visible scratch), swept before the agent
turn, and the sweep is then **proven, not trusted**: `leakscan` (a `_skill_task_harness.py` subcommand — same
code in §1 and live, the file's own drift rule) scans the scratch for the nonce bytes, and a hit fails the run
as an instrument defect **before the turn**, so a fixture-sourced PASS is now unrepresentable. §1 gained two
controls that sample both edges without weights: a planted `right.txt`-shaped file must be caught (exact rc=1 +
`LEAKSCAN FAIL` line — not bare nonzero: an unregistered subcommand once passed the arm for the wrong reason and
only the second control convicted it) and the clean scratch must pass. Red sample measured live (LFM3 pinned):
re-inserting the convicted write reddened §2 with the named path, no turn line, rc=1, and the shipping helper
tiered it `regression` (its 7th fixture; `--selftest` 7/7); the clean run then went 7 passed / 1 failed /
3 measured — the turn executed and reported the row's fact honestly (`HTTP 200 finish=length tool_calls_echoed=0`,
no deliverable — a third non-convergence sub-shape: 900 tokens spent, empty content), tier `model-not-converged`.
Honest residual: the agent holds a shell over the box and the server's own DB (the store at
`SQLiteStore.resolveDefaultPath`: `OCOREAI_DATA_DIR` else Application Support — read from the live
`serve` log line 12-09; an earlier draft of this row said `~/.ocoreai/ocoreai.db`, which is a 0-byte
orphan no code path opens) carries
the note bytes — the verdict's claim is "the artefact carried the agent to the server's search surface", not a
cryptographic route proof; the closed channel is the one the harness itself built (the answer sitting next to
the task's output file). The reading instrument for any future small-checkpoint PASS is the turn's own server-side
trace (this row's 12-05 read used exactly that: `audit_traces` recorded the executed `exec_command` lines), not
the deliverable alone.
- **Codex-class harnesses cannot reach us at all: we speak the field's two dialects, and Codex now speaks only Responses** (Handlers/, Router/).
  Measured 11-28 on this host: `codex-cli 0.162.1`, given a throwaway `CODEX_HOME` whose provider is our own server
  (`base_url = http://127.0.0.1:<port>/v1`), sent no turn at all — five `Reconnecting... n/5` lines, then
  `ERROR: unexpected status 404 Not Found: Route POST /v1/responses does not exist ...`, exit 1, against the same server
  whose `/v1/messages` face probe 53 exists to prove (that probe was not re-run for this row; the claim borrowed is only
  that the face is registered, which `endpoints[]` publishes). And there is no config half to fix on their side: at the reference
  HEAD (`045a11fe2c`, read 11-28) `WireApi` has exactly one case (`~/references/codex/codex-rs/model-provider-info/src/lib.rs:120-124`),
  and `wire_api = "chat"` is refused with a message telling the operator to set `responses` (same file, `:113` and `:143`).
  So this is a face we lack, not a knob we left off. Their sibling constant `LEGACY_OLLAMA_CHAT_PROVIDER_ID` (`:114`)
  records that the chat route to Codex was open once and closed on purpose.
  Shipped practice, cited: sglang registers `/v1/responses` with retrieve and cancel (`srt/entrypoints/http_server.py:2099,2118,2126`);
  ollama registers it plus `/v1/responses/compact` (`server/routes.go:2451-2452`) and keeps Codex-specific path machinery
  beside it (`internal/proxy/codex_desktop.go:29` — "Codex appends /v1/responses and related paths"); llama.cpp documents
  `/v1/responses` and `/v1/responses/input_tokens` (`tools/server/README.md:1706,1815`); vllm's is a module, not a route
  (`entrypoints/openai/responses/api_router.py:49`; protocol 1 236 + serving 1 510 + streaming_events 1 408 + utils 599 lines).
  The price is therefore the item model, the SSE event vocabulary and the stored/background response lifecycle — not the handler.
  Calibrated so this row cannot be read as "the field moved, build it": chat is still what harnesses dial. `OpenHands` and
  `aider` name `/v1/responses` zero times and `chat/completions` 11 and 3; the trees that do name Responses (opencode,
  qwen-code, goose, cline, hermes-agent) name `chat/completions` too, so they reach us today. Those are file counts, not
  traffic — they narrow the candidate, they decide nothing (`comparator-repos.md` § How to use 5).
  Honest today, and ungated because nothing claims otherwise: the miss answers with a well-formed envelope naming method
  and path and pointing at `GET /v1/capabilities`, whose `endpoints[]` enumerates every face actually registered. Adjudicated
  against cheapening this instead of filing it: printing the two dialect names inside that 404 would restate `endpoints[]`
  in a second home, and would move Codex not at all, since it has no chat wire to switch to.
  Owner call (a public promise, so not root's): build the Responses face as a translator over the existing chat pipeline —
  ollama's shape, which is the only rung here that does not add an engine path — or record that Codex-class harnesses are
  out of scope, and stop counting them in the adoption plan. **Landed, 12-01:** the face is exactly that translator
  (`ResponsesWire` only maps; kernel commit 1e3ac914 + the `response.*` stream emitter same day), and the 404 in the
  quote above is now a served turn — probe 63 live **37 passed / 0 failed**, stream arms included (contiguous
  `sequence_number`, opened=closed per item, deltas concatenate to the terminal, terminal carries items/usage/`call_id`).
  What this row still holds open, each by name and with a probe arm that would go red if it lied: the stored/background
  family (`store`, `previous_response_id`, `/responses/{id}`, `background` — refused, and §7's 404 is the tripwire).
  The **end-to-end codex measurement: closed 12-03, measured green.** `codex-cli 0.162.1` drove the live face
  (probe 64 §3): 2 engine-served `[responses]` turns, exit 0, no storm. Getting there cost a wire round the same day
  — codex always sends `include:["reasoning.encrypted_content"]` (`client.rs:1343`), `namespace`/`custom`/`web_search`
  tools, and replays `function_call` → reasoning/message items → `function_call_output` (bodies captured through a
  logging proxy); every shape met a named refusal before, and codex exits on any 400 instead of adapting (measured
  three rounds). They are now accepted as honest absences (the response carries only `usage` + `output`; only
  caller-declared `function` tools reach the engine's toolset) and the interleaved replay lands paired through
  `ResponsesWire.normalizeToolAdjacency`, leaving the shared `ToolHistory` adjacency contract the chat and Anthropic
  faces walk untouched. §4's full round-trip stays reported, not hard (checkpoint task success at k=1 is model quality);
  it did go green once on the reported arm the same day (SCRATCH/answer.txt held the exact token).
  **New owner call this row gained 12-03 (a promise fork, measured harm):** the compat faces assemble through the same
  seam the serve agent uses, so the caller's prompt also carries *our* workspace context and agent instructions. The kept
  codex transcript (probe 64 scratch, `codex.err:55/67/71`) quotes the model reading our README's probe lines, deciding
  "the task seems to be about running probes", and reporting `I just ran run.sh` — the harness's own task was displaced,
  and one earlier run wrote `answer.txt` into the battery's cwd because the injected context named that path (measured:
  §4 read `got=none` while the exact token existed there). vllm/sglang/ollama serve only what the caller sends; a stranger
  dialing our engine face today receives our repo context. Owner call: keep serve = agent-on-the-wire for all faces, or
  make the compat engine faces pure (caller sends everything, injection only on an explicit opt-in). Until adjudicated
  this stays measured-but-open; no gate was added.
  **Re-run 12-07 on the refactored tree (the two event-stream/finalize commits, LFM3 baseline): probe 64 9/9** —
  §3 one engine-served `[responses]` turn, exit 0, no storm; §4's full round-trip green again on the reported arm
  (answer.txt held the exact token). The injection seat above is **closed, and my first read of that same log line
  convicted me**: `systemChars=22982` on the codex ask is codex's *own* system prompt, not our chain — the compat
  faces have been pure by default since 7fead3ee (12-04; workspace context behind the consent env
  `OCOREAI_WIRE_WORKSPACE_INSTRUCTIONS`), and probe 65 re-run on the current tree certifies it: default 2692 chars,
  consent arm 7006 with a planted 4096 B doc (+4314 ≥ doc bytes, red in both directions by design), and
  `count_tokens` moves with the same consent (673→1752). The 12-03 owner call resolved as the pure-face half; the
  kept transcript above is history, and this row's stale "still open" framing is swept with this note.

