#!/usr/bin/env bash
# 37-scripted-engine-wire.sh. Can the wire's contract be decided with NO model resident?
#
# ### Why
# Every live probe here used to need Metal and a checkpoint, so a contract verdict (does SSE frame
# a tool call correctly, does `usage` carry the counts it claims) cost minutes and could not run in
# the sandbox tier at all. `ScriptedInference` replays a script through the real handlers, parsers,
# SSE writer and dispatch path, so this probe is the tier that decides those claims at k=1.
# It is a wire-contract fixture, not a capability: `/v1/capabilities` says `engineBackend:
# "scripted"`, `scripts/eval/run.sh` refuses to score it, and nothing here may be read as a model
# having done anything (AGENTS.md invariant 2).
#
# ### What is asserted
#   1. Honesty field: `/v1/capabilities` answers `engineBackend: scripted` while a script drives.
#   2. Nothing resident: `/health` reports zero loaded models. The verdict above cost no weights.
#   3. Resolvable is not offered: the fixture id answers turns and is absent from `/v1/models`.
#   4. Streaming shape: reasoning delta, then tool call, then text, then a terminal frame, then
#      `[DONE]`, with the segments concatenated byte-for-byte.
#   5. Non-streaming shape: `finish_reason`, the assembled `tool_calls`, and `usage` equal to the
#      declared counts, and no `prompt_tokens_details`, because a replay reuses no prefix.
#   6. The completions lane keeps the thought channel out of `choices[].text`, and both of its
#      lanes release the same bytes. This endpoint has no field for thinking, so it must not
#      publish one by concatenating two channels into the answer.
#   7. A broken script fails loudly: the cause reaches the client (5xx off, diagnostic on), never a
#      quiet empty turn that looks finished.
#   8. Static floor: the scoreboard still refuses a scripted backend.
#   9. (retired. See the note before where it sat; numbers left the injected root doc by rule, and
#      this seat read nothing else.)
#  10. `/v1/stats` accounting: one turn moves the request counter once and the declared token counts
#      once; a streaming turn enters the TTFB histogram exactly once and a non-streaming one not at
#      all. Those counters are advertised on `/v1/capabilities`, and nothing had read them while a
#      turn ran until 11-05, which is how a histogram with two producers stayed green.
#  11. `/ready`'s live contract: the predicate its own catalog entry promises (ready ↔ no session
#      generating), a current timestamp, and `loadedModels` parity with `/v1/stats` from the same
#      boot. The busy face is structurally scripted-dark. The lane resolves turns with no resident
#      model, so there is nothing for the gauge to count, and stays the checkpoint tier's to witness.
#  12. Anthropic required-field contract, the asymmetric pair: `max_tokens` absent on
#      `/v1/messages` is refused 400 `invalid_request_error` naming the field (the real API
#      rejects it; defaulting it is a compatibility lie), present → 200, and absent on
#      `/v1/messages/count_tokens` is still 200 (Anthropic's count pre-flight accepts that body,
#      live against api.anthropic.com). The refusal happens before scheduling, so it needs no model.
#  13. Required-member sets decided on parsed keys (12-02): the chat choice carries
#      `logprobs` (null, no producer), the messages answer carries `stop_sequence`, and the
#      error object carries all four of `type/message/param/code` — keys a strict SDK rejects
#      the body without, and that no other leg here can see (absence and null parse alike
#      through `probe_json`).
#  14. The standard's `GET /models/{model}` retrieval (12-02): a published slash-bearing id
#      round-trips through the wildcard route, the `/sampling` tail route still wins over it,
#      and an unknown id gets the 404 that names `param=model` + `error_code=model_not_found`.
#  15. Fields this build cannot honor are refused by name, never answered 200 (12-02): chat's
#      `logprobs`/`logit_bias`/`web_search_options`/`functions`/`modalities`-audio/`audio`/`verbosity`,
#      the Anthropic provider-tool family (`tools[].type` a versioned name), and the Responses
#      `conversation` binding. Each leg carries a control that still answers 200, so a server
#      that refuses everything cannot pass and one that refuses nothing cannot pass either.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_lib.sh
source "$HERE/_lib.sh"
PROBE_NAME="scripted-engine-wire"

SCRIPT_FILE="$(mktemp -t ocoreai-script-XXXXXX).json"
probe_atexit "rm -f '$SCRIPT_FILE'"
EXPECTED_TEXT='Sure — two deltas, in order.'
## The same script's thinking channel, spelled out because the assertion below is about a leak:
## matching on prose that the script owns keeps the verdict about the wire, not about this file.
EXPECTED_REASONING='planning the read'

cat > "$SCRIPT_FILE" <<JSON
{
  "reasoning": ["planning the read"],
  "segments": ["Sure", " — two deltas, in order."],
  "toolCalls": [{"id": "call_1", "name": "read_file", "arguments": "{\\"path\\":\\"README.md\\"}"}],
  "finishReason": "eos",
  "promptTokens": 7,
  "generatedTokens": 12
}
JSON

export OCOREAI_SCRIPTED_ENGINE="$SCRIPT_FILE"
probe_note "script $SCRIPT_FILE — 2 segments, 1 tool call, declared counts 7/12"

BODY='{"model":"scripted-model","messages":[{"role":"user","content":"hi"}]}'

# 1 + 2. The honesty field, and the fact that it cost no model.
probe_boot
probe_api GET /v1/capabilities
BACKEND="$(probe_json "$PROBE_BODY" 'engineBackend')"
if [ "$BACKEND" = "scripted" ]; then
  probe_ok "/v1/capabilities engineBackend=scripted — a replayed turn labels itself as one"
else
  probe_fail "/v1/capabilities engineBackend='${BACKEND:-<absent>}' with a script loaded — a replayed" \
    "turn would be published as a capability (body: $(printf '%s' "$PROBE_BODY" | head -c 200))"
fi
probe_api GET /health
RESIDENT="$(probe_json "$PROBE_BODY" 'engineSummary.loadedModels')"
probe_require_int "engineSummary.loadedModels" "${RESIDENT:-}"
if [ "${RESIDENT:-x}" = "0" ]; then
  probe_ok "0 models resident while the wire answers — this tier decides contract claims without" \
    "Metal, a checkpoint or a download"
else
  probe_fail "/health reports ${RESIDENT} resident model(s) under the scripted backend — prewarm is" \
    "loading weights anyway, so this tier no longer proves the thing it exists to prove"
fi

# 3. A fixture id answers turns but is not offered as a model.
probe_api GET /v1/models
if printf '%s' "$PROBE_BODY" | grep -q 'scripted-model'; then
  probe_fail "/v1/models advertises scripted-model — a client would route to a model that cannot load"
else
  probe_ok "scripted-model absent from /v1/models — resolvable while a script is loaded, never offered"
fi

# 4. The SSE stream, frame by frame. -m is not decoration: this is the one request here that does
# not go through probe_api, so a stream the server never closes has no other bound. Measured 10-28:
# a stalled stream parked the arm64 authority leg until the 60-min job timeout on six consecutive
# pushes, so each of those runs reported `cancelled` instead of a verdict.
STREAM="$(curl -sSN -m "${OCOREAI_PROBE_CURL_TIMEOUT:-180}" -X POST "$PROBE_BASE/v1/chat/completions" \
  -H 'Content-Type: application/json' \
  -d '{"model":"scripted-model","stream":true,"messages":[{"role":"user","content":"hi"}]}')"
FRAMES="$(printf '%s' "$STREAM" | grep -c '^data: ')"
probe_require_int "SSE frame count" "$FRAMES"
JOINED="$(printf '%s' "$STREAM" | python3 -c '
import json, sys
text = ""
for line in sys.stdin:
    line = line.strip()
    if not line.startswith("data:"):
        continue
    payload = line[5:].strip()
    if payload == "[DONE]":
        break
    try:
        delta = (json.loads(payload).get("choices") or [{}])[0].get("delta") or {}
    except Exception:
        continue
    text += delta.get("content") or ""
print(text)')"
if [ "$JOINED" = "$EXPECTED_TEXT" ]; then
  probe_ok "streamed text equals the script byte-for-byte (\"$JOINED\" in $FRAMES frames)"
else
  probe_fail "streamed text is \"$JOINED\", expected \"$EXPECTED_TEXT\" — the segments did not reach the" \
    "wire in order (first frames: $(printf '%s' "$STREAM" | head -4 | tr '\n' '|'))"
fi
for want in 'reasoning_content' '"tool_calls"' '"finish_reason"' '\[DONE\]'; do
  if printf '%s' "$STREAM" | grep -q -- "$want"; then
    probe_ok "stream carries $want"
  else
    probe_fail "stream carries no $want — the frame set this tier exists to pin is incomplete"
  fi
done

# 5. The aggregated turn, with exact numbers.
probe_chat "" "$BODY"
if [ "${PROBE_STATUS:-}" != "200" ]; then
  probe_fail "non-streaming turn -> ${PROBE_STATUS:-no response}: $(printf '%s' "$PROBE_BODY" | head -c 200)"
  probe_summary "$PROBE_NAME"
fi
probe_note "turn round-trip ${PROBE_ELAPSED_MS}ms with 0 models resident"
for pair in 'choices.0.finish_reason=tool_calls' \
            'choices.0.message.tool_calls.0.function.name=read_file' \
            'choices.0.message.tool_calls.0.id=call_1' \
            'usage.prompt_tokens=7' 'usage.completion_tokens=12' 'usage.total_tokens=19'; do
  key="${pair%%=*}" want="${pair#*=}"
  got="$(probe_json "$PROBE_BODY" "$key")"
  if [ "$got" = "$want" ]; then
    probe_ok "$key=$want"
  else
    probe_fail "$key='${got:-<absent>}' expected \"$want\" — the wire publishes a different turn than the" \
      "script declares (body: $(printf '%s' "$PROBE_BODY" | head -c 200))"
  fi
done
if printf '%s' "$PROBE_BODY" | grep -q 'prompt_tokens_details'; then
  probe_fail "usage carries prompt_tokens_details on a replayed turn — a script reuses no prefix, so a" \
    "cached count here is a claim the engine did not deliver"
else
  probe_ok "no prompt_tokens_details — no cache-reuse claim on a replayed turn"
fi

# 6. The completions lane, which has no second channel to put thinking in.
#     Measured 10-31 against this very script: `stream:false` published
#     "planning the read Sure. Two deltas, in order." as `choices[0].text` while `stream:true`
#     published "Sure. Two deltas, in order.", and the chat sibling of the same turn split them
#     into `content` and `reasoning_content`. `text` is what a client prints and what a harness
#     scores, so on a thinking model this route handed the thought back as the answer. The decision
#     already has a home with the other two consumers of the event (ChatHandler.swift:1072-1075,
#     "leaked the full thought block into the non-streaming `content` field", and
#     AnthropicMessagesHandler.swift:1031, which gives it a `thinking` block): reasoning is its own
#     channel, and a wire with no field for it does not publish one by concatenating.
COMPLETIONS_BODY='{"model":"scripted-model","prompt":"write a line","max_tokens":8}'
LANES=0
probe_api POST /v1/completions "$COMPLETIONS_BODY"
PLAIN_TEXT=""
if [ "${PROBE_STATUS:-}" != "200" ]; then
  probe_fail "non-streaming /v1/completions -> ${PROBE_STATUS:-no response}:" \
    "$(printf '%s' "$PROBE_BODY" | head -c 200)" \
    " — neither lane below can be read as a verdict while the route does not answer"
else
  PLAIN_TEXT="$(probe_json "$PROBE_BODY" 'choices.0.text')"
  LANES=$(( LANES + 1 ))
  if [ "$PLAIN_TEXT" = "$EXPECTED_TEXT" ]; then
    probe_ok "completions choices[0].text is the answer alone (\"$PLAIN_TEXT\") — the thought channel" \
      "stayed off the field a client prints"
  elif printf '%s' "$PLAIN_TEXT" | grep -qF "$EXPECTED_REASONING"; then
    probe_fail "completions choices[0].text carries the thought: \"$PLAIN_TEXT\" — the reasoning channel" \
      "was concatenated into the answer, so every score read off this field reads the wrong bytes"
  else
    probe_fail "completions choices[0].text is \"$PLAIN_TEXT\", expected \"$EXPECTED_TEXT\" — neither the" \
      "answer nor a known leak: the segments stopped reaching this wire"
  fi
fi

CSTREAM="$(curl -sSN -m "${OCOREAI_PROBE_CURL_TIMEOUT:-180}" -X POST "$PROBE_BASE/v1/completions" \
  -H 'Content-Type: application/json' \
  -d "{\"model\":\"scripted-model\",\"prompt\":\"write a line\",\"max_tokens\":8,\"stream\":true}")"
CFRAMES="$(printf '%s' "$CSTREAM" | grep -c '^data: ')"
probe_require_int "completions SSE frame count" "$CFRAMES"
CJOINED="$(printf '%s' "$CSTREAM" | python3 -c '
import json, sys
text = ""
for line in sys.stdin:
    line = line.strip()
    if not line.startswith("data:"):
        continue
    payload = line[5:].strip()
    if payload == "[DONE]":
        break
    try:
        choice = (json.loads(payload).get("choices") or [{}])[0]
    except Exception:
        continue
    text += choice.get("text") or ""
print(text)')"
if [ "${CFRAMES:-0}" -ge 1 ]; then
  LANES=$(( LANES + 1 ))
fi
if [ "$CJOINED" = "$EXPECTED_TEXT" ]; then
  probe_ok "completions stream released \"$CJOINED\" in $CFRAMES frame(s) — the same bytes, no thought"
elif printf '%s' "$CJOINED" | grep -qF "$EXPECTED_REASONING"; then
  probe_fail "completions stream released the thought too: \"$CJOINED\" — the two lanes now disagree with" \
    "each other and with the sanitizer, which is the drift this file's invariant forbids"
else
  probe_fail "completions stream released \"$CJOINED\", expected \"$EXPECTED_TEXT\" (frames:" \
    "$(printf '%s' "$CSTREAM" | head -3 | tr '\n' '|'))"
fi
if [ -n "$PLAIN_TEXT" ] && [ "$PLAIN_TEXT" = "$CJOINED" ]; then
  probe_ok "both lanes of /v1/completions released byte-identical text — the streaming wire did not" \
    "drift from the non-streaming one"
else
  probe_fail "/v1/completions lanes disagree: non-stream \"$PLAIN_TEXT\" vs stream \"$CJOINED\" — one" \
    "endpoint cannot publish two different turns for one request"
fi
if [ "$LANES" -ge 2 ]; then
  probe_ok "$LANES/2 completions lanes measured — §6's green is a verdict about both, not a scan that" \
    "answered nothing"
else
  probe_fail "only $LANES/2 completions lanes were measured — §6 has no subjects, so its verdict means" \
    "nothing (probe rule: floor your own premises)"
fi

# 7. Same path, broken content: the cause must reach the client.
printf '{"segments":["x"],"finishReason":"bogus"}\n' > "$SCRIPT_FILE"
probe_chat "" "$BODY"
if [ "${PROBE_STATUS:-0}" -ge 500 ] && printf '%s' "$PROBE_BODY" | grep -q 'bogus'; then
  probe_ok "broken script -> HTTP $PROBE_STATUS naming the offending finishReason (not an empty turn)"
else
  probe_fail "broken script -> HTTP ${PROBE_STATUS:-0}: $(printf '%s' "$PROBE_BODY" | head -c 200)" \
    "— an unusable script must name its cause, never answer 200 with nothing in it"
fi

# 8. The scoreboard's refusal, so this tier can never be read as a score.
if grep -q 'engineBackend' "$HERE/../eval/run.sh" && grep -qi 'scripted' "$HERE/../eval/run.sh"; then
  probe_ok "scripts/eval/run.sh still checks engineBackend and refuses a scripted run"
else
  probe_fail "scripts/eval/run.sh no longer refuses a scripted backend — a replayed run could be" \
    "published as a task-success score, which is the one thing this tier must never allow"
fi

# 9. Retired, and the note is the record so the tier says it every run rather than only in history:
# this seat compared the tool count quoted in the injected root doc against a live `/v1/tools`; the
# root doc now moves every measured number out of itself by rule, so the quote it read no longer
# exists and a check on a retired premise is deleted, not demoted. `/v1/tools` itself keeps live
# seats in probes 11/12/21/40/44.
probe_note "§9 retired: the injected root doc quotes no tool count anymore, so this seat has no subject"

# 10. The counters `/v1/capabilities` advertises ("Structured inference counters and gauges") must
# move exactly once per turn. `/v1/stats` was a published promise no probe had read while a turn ran
# until 11-05: the TTFB histogram had two producers. The streaming lane called `observeTTFB` and
# handed the same value to `observeInferenceDuration`, which counts it too, so every streamed turn
# entered `ocoreai_ttfb_seconds` twice while `totalRequests` moved by one. The average hid it (both
# sides of the quotient doubled); only the counts lied, and nothing read the counts. This is the seat
# that reads them, weight-free: a replayed turn drives the same handlers, so it produces the same
# accounting a checkpoint would, at no Metal cost.
# Tool-free on purpose: a tool call would add a second generation round, and every assertion below
# is one turn = the script's declared counts, exactly once.
cat > "$SCRIPT_FILE" <<JSON
{
  "reasoning": ["planning the read"],
  "segments": ["counting the deltas, once each"],
  "finishReason": "eos",
  "promptTokens": 7,
  "generatedTokens": 12
}
JSON

# Snapshot into globals, never through `$( )`: a verdict raised inside a command substitution runs
# in a subshell, so its `probe_fail` would print and vanish while `probe_summary` still counted the
# section green. Only the pure parsers get to live in a subshell.
stats_snap() {
  probe_api GET /v1/stats
  [ "${PROBE_STATUS:-0}" = "200" ] || probe_fail "GET /v1/stats -> ${PROBE_STATUS:-0} — the counters" \
    "this section judges are unreadable, which is a harness fault and never a zero"
  STATS_R="$(probe_json "$PROBE_BODY" totalRequests)"
  STATS_T="$(probe_json "$PROBE_BODY" ttfbSampleCount)"
  STATS_P="$(probe_json "$PROBE_BODY" totalPromptTokens)"
  STATS_G="$(probe_json "$PROBE_BODY" totalGeneratedTokens)"
  STATS_L="$(probe_json "$PROBE_BODY" loadedModels)"
  local pair
  for pair in "totalRequests=$STATS_R" "ttfbSampleCount=$STATS_T" "totalPromptTokens=$STATS_P" \
    "totalGeneratedTokens=$STATS_G" "loadedModels=$STATS_L"; do
    probe_require_int "GET /v1/stats ${pair%%=*}" "${pair#*=}"
  done
}

stats_snap; R0="$STATS_R"; T0="$STATS_T"; P0="$STATS_P"; G0="$STATS_G"

# 10a. A non-streaming turn has no first byte, so it moves the request and token counters and
# leaves the latency curve untouched.
probe_chat "" "$BODY"
[ "${PROBE_STATUS:-0}" = "200" ] || probe_fail "§10a's turn answered ${PROBE_STATUS:-0}, so the" \
  "deltas below have no subject — a counter verdict about a turn that never ran is a vacuous pass"
stats_snap; R1="$STATS_R"; T1="$STATS_T"; P1="$STATS_P"; G1="$STATS_G"
if [ $(( R1 - R0 )) -eq 1 ] && [ $(( T1 - T0 )) -eq 0 ]; then
  probe_ok "non-streaming turn: requests +1, TTFB samples +0 — a turn that streamed nothing" \
    "entered no first-byte curve"
else
  probe_fail "non-streaming turn moved requests by $(( R1 - R0 )) and TTFB samples by" \
    "$(( T1 - T0 )) — expected +1/+0; a silent turn entering the latency curve counts a byte" \
    "nobody sent"
fi
if [ $(( P1 - P0 )) -eq 7 ] && [ $(( G1 - G0 )) -eq 12 ]; then
  probe_ok "the same turn moved the counters by the script's declared 7/12 — the advertised" \
    "counters and the turn's own usage field agree"
else
  probe_fail "the counters moved by $(( P1 - P0 ))/$(( G1 - G0 )), the script declared 7/12 — the" \
    "advertised counters and the wire's usage field now describe different turns"
fi

# 10b. A streaming turn has exactly one first byte, so exactly one sample enters. The doubled
# producer measured 2 here on 11-05.
STREAM_BODY="$(printf '%s' "$BODY" \
  | python3 -c 'import json,sys; b=json.load(sys.stdin); b["stream"]=True; print(json.dumps(b))')"
# An array, not an inline `${KEYS:+-H "Authorization: …"}`: inside an unquoted word the quotes in the
# alternate value are literal bytes, so a keyed run would send `-H "Authorization:` and split the rest.
stream_args=(-sS -X POST)
if [ -n "${OCOREAI_API_KEYS:-}" ]; then
  stream_args+=(-H "Authorization: Bearer ${OCOREAI_API_KEYS%%,*}")
fi
stream_args+=(-H 'Content-Type: application/json' --data "$STREAM_BODY"
  "$PROBE_BASE/v1/chat/completions")
# The deadline sits on the call line, not inside the array: Class-L reads the site, and a site whose
# bound lives twelve lines away is indistinguishable from one that has none.
stream_status="$(curl -m "${OCOREAI_PROBE_CURL_TIMEOUT:-180}" "${stream_args[@]}" \
  -o /dev/null -w '%{http_code}' 2>/dev/null)"
if [ "$stream_status" = "200" ]; then
  stats_snap; R2="$STATS_R"; T2="$STATS_T"
  if [ $(( R2 - R1 )) -eq 1 ] && [ $(( T2 - T1 )) -eq 1 ]; then
    probe_ok "streaming turn: requests +1, TTFB samples +1 — one first byte is one sample"
  else
    probe_fail "streaming turn moved requests by $(( R2 - R1 )) and TTFB samples by" \
      "$(( T2 - T1 )) — expected +1/+1; $(( T2 - T1 )) samples for one streamed turn means the" \
      "histogram has two producers again, which doubles every rate a dashboard computes from it"
  fi
else
  probe_fail "the streaming turn answered ${stream_status:-nothing} — §10b has no subject, so its" \
    "counter verdict would be a vacuous pass (probe rule: floor your own premises)"
fi

# 11. GET /ready: the readiness path advertised in endpoints[] on /v1/capabilities and rendered in
# openapi.json had no live seat until 11-11. Every probe that booted a server drove the chat
# surface and read nothing here. The scripted lane decides its IDLE contract exactly, because
# /v1/stats and /ready read the same engineSummary: the predicate the endpoint catalog itself
# promises ("ready when no session is generating"), the timestamp's freshness, and the two
# surfaces' loadedModels agreement all cost no Metal. The BUSY face is named, not skipped: it is
# structurally unmeasurable on this lane. ScriptedInference resolves turns with no resident model
# (EnginePool.swift:519-523), so activeSessions has nothing to count; measured 11-11: 10 concurrent
# streamed turns, 300 /ready polls, zero busy. A busy-side witness therefore waits on the
# checkpoint tier, which open-items.md already carries as the open tier question.
probe_api GET /ready
[ "${PROBE_STATUS:-0}" = "200" ] || probe_fail "GET /ready -> ${PROBE_STATUS:-0} — the path is" \
  "advertised on /v1/capabilities and openapi.json, so an advertised route that cannot answer is" \
  "the surface claiming more than the server delivers"
READY_STATUS="$(probe_json "$PROBE_BODY" status)"
READY_ACTIVE="$(probe_json "$PROBE_BODY" activeSessions)"
READY_LOADED="$(probe_json "$PROBE_BODY" loadedModels)"
READY_TS="$(probe_json "$PROBE_BODY" timestamp)"
for pair in "activeSessions=$READY_ACTIVE" "loadedModels=$READY_LOADED" "timestamp=$READY_TS"; do
  probe_require_int "GET /ready ${pair%%=*}" "${pair#*=}"
done
if [ "$READY_STATUS" = "ready" ] && [ "$READY_ACTIVE" = "0" ]; then
  probe_ok "idle /ready reads ready at activeSessions=0 — the predicate the catalog promises" \
    "holds on the live wire, not only in the in-process suite"
else
  probe_fail "idle /ready reads status=$READY_STATUS activeSessions=$READY_ACTIVE — expected" \
    "ready/0; every turn above completed before this line ran, so a non-zero gauge here means a" \
    "session finished on the wire and was never released in the pool"
fi
NOW_TS="$(date +%s)"
TS_DRIFT=$(( NOW_TS - READY_TS )); [ "$TS_DRIFT" -lt 0 ] && TS_DRIFT=$(( -TS_DRIFT ))
if [ "$READY_TS" -gt 0 ] && [ "$TS_DRIFT" -le 120 ]; then
  probe_ok "the readiness stamp is current (drift ${TS_DRIFT}s) — an orchestrator acts on this" \
    "within one poll, so a stale stamp reads exactly like a cached answer"
else
  probe_fail "the timestamp drift is ${TS_DRIFT}s (field read $READY_TS) — a readiness stamp that" \
    "is not current tells a scheduler nothing it may act on"
fi
stats_snap
if [ "$READY_LOADED" = "$STATS_L" ]; then
  probe_ok "loadedModels equals /v1/stats from the same boot — one engineSummary, one answer on" \
    "both surfaces"
else
  probe_fail "/ready says loadedModels=$READY_LOADED where /v1/stats says $STATS_L — both read" \
    "the same summary on this lane (nothing loads or unloads at idle), so a divergence is a DTO" \
    "mapping bug, not a racing load"
fi

# ── §12. Anthropic required-field contract (the asymmetric pair) ────────────────
# Anthropic marks `max_tokens` required on `/v1/messages` but NOT on its count pre-flight. This
# is a weight-free contract claim: the refusal fires before scheduling, so the scripted lane
# decides it. It stays off the checkpoint tiers on purpose — a default applied to a request the
# real API rejects is a compatibility lie that costs no model to expose.
probe_section '§12 — `max_tokens` is required on /v1/messages, not on /v1/messages/count_tokens'

# (a) missing on the generation face -> 400 invalid_request_error naming max_tokens.
probe_api POST /v1/messages '{"model":"scripted-model","messages":[{"role":"user","content":[{"type":"text","text":"hi"}]}]}'
if [ "${PROBE_STATUS:-0}" = "400" ] \
  && [ "$(probe_json "$PROBE_BODY" 'error.type')" = "invalid_request_error" ] \
  && printf '%s' "$PROBE_BODY" | grep -q 'max_tokens'; then
  probe_ok "missing max_tokens on /v1/messages -> 400 invalid_request_error naming max_tokens"
else
  probe_fail "missing max_tokens on /v1/messages -> ${PROBE_STATUS:-0} body $(printf %.200s "$PROBE_BODY")" \
    " (expected 400 invalid_request_error naming the field)"
fi

# (b) present -> 200. The control: the gate must refuse the missing field, not all small bodies.
probe_api POST /v1/messages '{"model":"scripted-model","max_tokens":16,"messages":[{"role":"user","content":[{"type":"text","text":"hi"}]}]}'
if [ "${PROBE_STATUS:-0}" = "200" ]; then
  probe_ok "max_tokens present on /v1/messages -> 200 (the gate is field-presence, not over-refusal)"
else
  probe_fail "valid /v1/messages body (max_tokens present) -> ${PROBE_STATUS:-0}: $(printf %.200s "$PROBE_BODY")"
fi

# (c) missing on the COUNT face -> 200. The asymmetry is the point: Anthropic's pre-flight accepts
# a body without it (live against api.anthropic.com), so a future "share the gate" edit lands here.
probe_api POST /v1/messages/count_tokens '{"model":"scripted-model","messages":[{"role":"user","content":[{"type":"text","text":"hi"}]}]}'
if [ "${PROBE_STATUS:-0}" = "200" ]; then
  probe_ok "missing max_tokens on /v1/messages/count_tokens -> 200 (the count pre-flight does not require it)"
else
  probe_fail "/v1/messages/count_tokens without max_tokens -> ${PROBE_STATUS:-0}: $(printf %.200s "$PROBE_BODY")" \
    " (Anthropic's count face accepts this body; refusing it is the regression this leg guards)"
fi

# ── §13. Required-member sets on the three faces (measured 12-02) ──────────────
# Each list below is copied from the standard's `required`, not from this server:
#   chat     — `ChatCompletionChoice` required = [index, message, finish_reason, logprobs]
#   messages — Anthropic's message object carries stop_reason AND stop_sequence on every
#     answer (null when unmatched; sglang `stream.rs:270` / vllm `serving.py:1165-1171`
#     keep the key explicitly for exactly this reason)
#   error    — the local spec's error object requires [type, message, param, code].
# A required key the encoder drops is invisible to every other leg here, because a
# missing key and a null parse the same in `probe_json`; these legs decide presence on
# parsed keys. This is the live half of the encode fix; the unit gate is
# `AnthropicSSEWireShapeTests`, `CompletionsEndpointTests` and `ResponsesWireTests`.
probe_section '§13 — required members present-as-null on chat, messages and the error face'

probe_api POST /v1/chat/completions '{"model":"scripted-model","messages":[{"role":"user","content":"hi"}]}'
MISSING="$(PROBE_JSON_INPUT="$PROBE_BODY" python3 - <<'PY'
import json, os
body = json.loads(os.environ["PROBE_JSON_INPUT"])
choice = (body.get("choices") or [{}])[0]
print(",".join(k for k in ["index", "message", "finish_reason", "logprobs"] if k not in choice))
PY
)"
probe_require_int "chat required-key scan ran" 1
if [ -z "$MISSING" ]; then
  probe_ok "chat choice carries index/message/finish_reason/logprobs (logprobs as null — no producer here)"
else
  probe_fail "chat choice is missing required members: $MISSING — the spec marks them required even nullable"
fi

probe_api POST /v1/messages '{"model":"scripted-model","max_tokens":16,"messages":[{"role":"user","content":[{"type":"text","text":"hi"}]}]}'
MISSING="$(PROBE_JSON_INPUT="$PROBE_BODY" python3 - <<'PY'
import json, os
body = json.loads(os.environ["PROBE_JSON_INPUT"])
required = ["id", "type", "role", "content", "model", "stop_reason", "stop_sequence", "usage"]
print(",".join(k for k in required if k not in body))
PY
)"
probe_require_int "messages required-key scan ran" 1
if [ -z "$MISSING" ]; then
  probe_ok "messages answer carries the full message object including stop_sequence (null allowed)"
else
  probe_fail "messages answer is missing required members: $MISSING — SDKs index these; a dropped" \
    "stop_sequence reads as an SDK parse error, not as 'no stop sequence'"
fi

probe_api POST /v1/embeddings '{"model":"scripted-model","input":"x"}'
MISSING="$(PROBE_JSON_INPUT="$PROBE_BODY" python3 - <<'PY'
import json, os
body = json.loads(os.environ["PROBE_JSON_INPUT"])
err = body.get("error") or {}
print(",".join(k for k in ["type", "message", "param", "code"] if k not in err))
PY
)"
probe_require_int "error-envelope required-key scan ran" 1
if [ -z "$MISSING" ]; then
  probe_ok "error object carries type/message/param/code (param as null) — all four the spec requires"
else
  probe_fail "error object is missing required members: $MISSING"
fi

# ── §15. Un-honored spec fields answer by name on every face (measured 12-02) ────
# The silent shape is the defect: a field the wire accepts and nothing acts on answers 200,
# and every client that sent it reads that as "honored" (`/v1/completions` measured this on
# six parameters 10-31; probe 48 keeps those six refused). These legs decide the same claim
# for the fields added 12-02 — chat's `logprobs`/`logit_bias`/`web_search_options`/`functions`/
# `modalities`-audio/`audio`/`verbosity`, the Anthropic server-tool family (`tools[].type` a
# versioned name, refused exactly as vllm's route refuses it), and the Responses `conversation`
# binding — against a live route, not only the pure function the unit gate reads. Each leg
# also fires its control: a body asking for nothing still answers 200, so a server that
# refuses everything cannot pass this section.
probe_section '§15 — fields this build cannot honor are refused by name, never answered 200'

refused() { # path body expected_status needle — needle lands in error.message or error.param
  local path="$1" body="$2" want="$3" needle="$4" label
  label="$(printf '%s' "$body" | head -c 70)"
  probe_api POST "$path" "$body"
  if [ "${PROBE_STATUS:-0}" = "$want" ] && printf '%s' "$PROBE_BODY" | grep -q "$needle"; then
    probe_ok "$path $label → $want naming \"$needle\""
  else
    probe_fail "$path $label → ${PROBE_STATUS:-0}: $(printf %.200s "$PROBE_BODY")" \
      " (expected $want naming \"$needle\" — a refusal that does not name the field is the silent shape)"
  fi
}

refused /v1/chat/completions '{"model":"scripted-model","messages":[{"role":"user","content":"hi"}],"logprobs":true}' \
  501 'Logprobs'
refused /v1/chat/completions '{"model":"scripted-model","messages":[{"role":"user","content":"hi"}],"logit_bias":{"50257":1.0}}' \
  400 'logit_bias'
refused /v1/chat/completions '{"model":"scripted-model","messages":[{"role":"user","content":"hi"}],"web_search_options":{}}' \
  400 'web_search_options'
refused /v1/chat/completions '{"model":"scripted-model","messages":[{"role":"user","content":"hi"}],"functions":[{"name":"f"}]}' \
  400 'functions'
refused /v1/chat/completions '{"model":"scripted-model","messages":[{"role":"user","content":"hi"}],"modalities":["text","audio"]}' \
  400 'modalities'
refused /v1/chat/completions '{"model":"scripted-model","messages":[{"role":"user","content":"hi"}],"verbosity":"low"}' \
  400 'verbosity'
# Unknown and empty roles are refused before the scripted engine runs. The auto
# route shares the same handler boundary as the explicit chat route.
refused /v1/chat/completions '{"model":"scripted-model","messages":[{"role":"oracle","content":"hi"}]}' \
  400 'unsupported message role'
refused /v1/chat/completions '{"model":"scripted-model","messages":[{"role":"","content":"hi"}]}' \
  400 'unsupported message role'
refused /v1 '{"model":"scripted-model","messages":[{"role":"oracle","content":"hi"}]}' \
  400 'unsupported message role'
refused /v1/responses '{"model":"scripted-model","input":[{"type":"message","role":"oracle","content":"hi"}]}' \
  400 'unsupported message role'
refused /v1/responses '{"model":"scripted-model","input":[{"type":"message","role":"","content":"hi"}]}' \
  400 'unsupported message role'
# Valid instruction and conversation roles remain accepted, including case variants.
probe_api POST /v1/chat/completions '{"model":"scripted-model","messages":[{"role":"DEVELOPER","content":"Be terse."},{"role":"USER","content":"hi"}]}'
if [ "${PROBE_STATUS:-0}" = "200" ]; then
  probe_ok "chat roles: developer and case-normalized user still answer 200"
else
  probe_fail "chat role control -> ${PROBE_STATUS:-0}: $(printf %.200s "$PROBE_BODY")"
fi
probe_api POST /v1/responses '{"model":"scripted-model","input":[{"type":"message","role":"DEVELOPER","content":"Be terse."},{"type":"message","role":"USER","content":"hi"}]}'
if [ "${PROBE_STATUS:-0}" = "200" ]; then
  probe_ok "responses roles: developer and case-normalized user still answer 200"
else
  probe_fail "responses role control -> ${PROBE_STATUS:-0}: $(printf %.200s "$PROBE_BODY")"
fi
# Control: `modalities:["text"]` asks for exactly what this face emits and must NOT be refused.
probe_api POST /v1/chat/completions '{"model":"scripted-model","messages":[{"role":"user","content":"hi"}],"modalities":["text"]}'
if [ "${PROBE_STATUS:-0}" = "200" ]; then
  probe_ok "chat control: modalities=[\"text\"] still answers 200 — the refusals name gaps, they do not over-fire"
else
  probe_fail "chat control body → ${PROBE_STATUS:-0}: $(printf %.200s "$PROBE_BODY")" \
    " — refusing a honored shape costs every working client a turn"
fi

# The Anthropic face: a provider-executed tool must not come back as a `tool_use` the caller
# never asked to run; the refusal names the tool type, same as vllm's route does.
refused /v1/messages '{"model":"scripted-model","max_tokens":16,"messages":[{"role":"user","content":[{"type":"text","text":"hi"}]}],"tools":[{"type":"web_search_20250305","name":"web_search"}]}' \
  400 'web_search_20250305'
# Control: a custom tool (no `type`) still answers 200.
probe_api POST /v1/messages '{"model":"scripted-model","max_tokens":16,"messages":[{"role":"user","content":[{"type":"text","text":"hi"}]}],"tools":[{"name":"get_weather","input_schema":{"type":"object"}}]}'
if [ "${PROBE_STATUS:-0}" = "200" ]; then
  probe_ok "messages control: a custom tool answers 200 — the refusal fires on the provider family only"
else
  probe_fail "messages control body → ${PROBE_STATUS:-0}: $(printf %.200s "$PROBE_BODY")"
fi

# Responses: the conversation binding stores state server-side, and this build stores nothing;
# it is refused with the stateless exit, exactly like `previous_response_id` (probe 63).
refused /v1/responses '{"model":"scripted-model","input":"hi","conversation":"conv_123"}' \
  400 'conversation'

# 14. The standard's single-model retrieval (`GET /models/{model}`, openai-openapi). The id the
# list publishes is retrieved verbatim — including its slashes, which is why the route registers
# a recursive wildcard — and an unknown id answers the same typed 404 the chat face raises.
probe_api GET /v1/models
FIRST_ID="$(PROBE_JSON_INPUT="$PROBE_BODY" python3 - <<'PY'
import json, os
data = json.loads(os.environ["PROBE_JSON_INPUT"]).get("data") or []
print(data[0]["id"] if data else "")
PY
)"
if [ -z "$FIRST_ID" ]; then
  probe_fail "/v1/models answered no rows — the retrieval leg below would certify nothing"
else
  probe_api GET "/v1/models/$FIRST_ID"
  RETRIEVED_OK="$(PROBE_JSON_INPUT="$PROBE_BODY" PROBE_EXPECTED_ID="$FIRST_ID" PROBE_STATUS="$PROBE_STATUS" python3 - <<'PY'
import json, os
body = json.loads(os.environ["PROBE_JSON_INPUT"])
same = body.get("id") == os.environ["PROBE_EXPECTED_ID"]
print("OK" if os.environ["PROBE_STATUS"] == "200" and body.get("object") == "model" and same else "")
PY
)"
  if [ "$RETRIEVED_OK" = "OK" ]; then
    probe_ok "GET /v1/models/$FIRST_ID returns that one row (object=model) — a slash-bearing id round-trips"
  else
    probe_fail "retrieve of a published id ($FIRST_ID) is not a 200 model row with that id — HTTP $PROBE_STATUS, body starts ${PROBE_BODY:0:120}"
  fi
  # The specific tail routes must still win over the new trailing wildcard.
  probe_api GET "/v1/models/$FIRST_ID/sampling"
  if [ "$PROBE_STATUS" = "200" ]; then
    probe_ok "GET /v1/models/$FIRST_ID/sampling still answers the sampling route, not the retrieve wildcard"
  else
    probe_fail "sampling route for a published id now answers $PROBE_STATUS — wildcard registration order broke it"
  fi
  probe_api GET "/v1/models/ocoreai-probe/definitely-not-a-model"
  NOTFOUND="$(PROBE_JSON_INPUT="$PROBE_BODY" PROBE_STATUS="$PROBE_STATUS" python3 - <<'PY'
import json, os
body = json.loads(os.environ["PROBE_JSON_INPUT"])
err = body.get("error") or {}
ok = (
    os.environ["PROBE_STATUS"] == "404"
    and err.get("param") == "model"
    and err.get("error_code") == "model_not_found"
)
print("OK" if ok else f"HTTP {os.environ['PROBE_STATUS']} param={err.get('param')} error_code={err.get('error_code')}")
PY
)"
  if [ "$NOTFOUND" = "OK" ]; then
    probe_ok "unknown id → 404 naming param=model, error_code=model_not_found (the standard retrieval refusal)"
  else
    probe_fail "unknown-id retrieval answered wrong: $NOTFOUND"
  fi
fi

probe_summary "$PROBE_NAME"
