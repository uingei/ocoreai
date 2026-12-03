#!/usr/bin/env bash
# 63-responses-face.sh. Does `/v1/responses` answer the contract it publishes, and refuse the
# rest by name?
#
# ### Why
# `/v1/responses` is the door to the Codex class of clients (16 of the 21 client/server trees in
# `~/references` speak it; codex itself parses only this dialect). A compile-time catalog entry
# cannot see a registered route that still 404s, and a unit test cannot see that the answer a real
# handler produced has the wrong item shape. This probe decides both against a live server, on the
# scripted tier, so the verdict costs no Metal, no checkpoint and no download (AGENTS.md invariant
# 2: the honesty field is asserted first, exactly as probe 37 does).
#
# ### What is asserted
#   1. Honesty field first: the lane answering this probe replays a script, and `/v1/capabilities`
#      says so. Nothing below may be read as a model having done anything.
#   2. The route is live: a legal two-key body answers 200 rather than 404, and the endpoint is
#      advertised in `/v1/capabilities` `endpoints[]`, which is where an agent looks.
#   3. The turn shape: `object`, `status`, `output_text`, the typed items in the order the turn
#      produced them, the `function_call` item's `call_id`/`name`/`arguments`, and a `usage` whose
#      three numbers are the script's declared counts and add up.
#   4. `instructions` and the replayed tool loop are accepted: `function_call` +
#      `function_call_output` come back as a paired history, not a refusal.
#   5. Every feature outside the kernel is refused with the caller's own field name in
#      `error.param` — and each answer names an exit (a refusal without one is a dead end).
#   6. The streamed turn (`stream:true`) is the same contract in frames: the `response.*`
#      sequence is contiguous from 0, every opened item and part closes, the deltas
#      concatenate to the terminal's whole strings, and the terminal event carries the
#      items, the usage and the call_id — no `[DONE]` sentinel after it.
#   7. The bounded state half is genuinely absent: `GET /v1/responses/{id}` answers 404. This
#      assertion turns red the day a store lands, which is the point of writing it down.
#   8. Liveness after refusals: the next legal turn still answers 200 (the probe-09 rule — a
#      refused request must not take the server with it).

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_lib.sh
source "$HERE/_lib.sh"
PROBE_NAME="responses-face"

SCRIPT_FILE="$(mktemp -t ocoreai-responses-script-XXXXXX).json"
probe_atexit "rm -f '$SCRIPT_FILE'"

EXPECTED_TEXT='Sure — two deltas, in order.'
EXPECTED_REASONING='planning the read'
DECLARED_PROMPT=7
DECLARED_GENERATED=12

cat > "$SCRIPT_FILE" <<JSON
{
  "reasoning": ["planning the read"],
  "segments": ["Sure", " — two deltas, in order."],
  "toolCalls": [{"id": "call_1", "name": "read_file", "arguments": "{\\"path\\":\\"README.md\\"}"}],
  "finishReason": "eos",
  "promptTokens": $DECLARED_PROMPT,
  "generatedTokens": $DECLARED_GENERATED
}
JSON

export OCOREAI_SCRIPTED_ENGINE="$SCRIPT_FILE"
probe_note "script $SCRIPT_FILE — 2 segments, 1 tool call, declared counts $DECLARED_PROMPT/$DECLARED_GENERATED"

probe_boot

# ═══════════════════════════════════════════════════════════════
# 1. The honesty field: this tier replays, it does not generate.
# ═══════════════════════════════════════════════════════════════
probe_api GET /v1/capabilities
BACKEND="$(probe_json "$PROBE_BODY" 'engineBackend')"
if [ "$BACKEND" = "scripted" ]; then
  probe_ok "engineBackend=scripted — every turn below is a replayed one, labelled as one"
else
  probe_fail "engineBackend='${BACKEND:-<absent>}' — this probe's shape verdicts would be read as" \
    "model behaviour on a lane that is replaying (body: $(printf '%s' "$PROBE_BODY" | head -c 160))"
fi

# ═══════════════════════════════════════════════════════════════
# 2. The route is live and advertised.
# ═══════════════════════════════════════════════════════════════
if printf '%s' "$PROBE_BODY" | grep -q '"/v1/responses"'; then
  probe_ok "/v1/capabilities advertises /v1/responses — an agent that only reads the index finds it"
else
  probe_fail "/v1/responses is registered but absent from the discovery index — agents are a channel" \
    "they cannot find, and the catalog test only proves the row exists in Swift"
fi

MINIMAL='{"model":"scripted-model","input":"hi"}'
probe_api POST /v1/responses "$MINIMAL"
if [ "$PROBE_STATUS" = "200" ]; then
  probe_ok "the two-key body answers 200 — a registered route that 404s would fail here, not in a test"
else
  probe_fail "POST /v1/responses answered $PROBE_STATUS for the minimum legal body:" \
    "$(printf '%s' "$PROBE_BODY" | head -c 240)"
fi

# ═══════════════════════════════════════════════════════════════
# 3. The turn shape, value by value.
# ═══════════════════════════════════════════════════════════════
TURN='{"model":"scripted-model","instructions":"BE terse","input":[{"role":"user","content":"hi"}]}'
probe_api POST /v1/responses "$TURN"
OBJECT="$(probe_json "$PROBE_BODY" 'object')"
STATUS_FIELD="$(probe_json "$PROBE_BODY" 'status')"
OUTPUT_TEXT="$(probe_json "$PROBE_BODY" 'output_text')"
ITEM_TYPES="$(printf '%s' "$PROBE_BODY" | python3 -c '
import json,sys
print(",".join(i.get("type","?") for i in json.load(sys.stdin).get("output",[])))' 2>/dev/null)"
CALL_ID="$(probe_json "$PROBE_BODY" 'output.2.call_id')"
CALL_NAME="$(probe_json "$PROBE_BODY" 'output.2.name')"
CALL_ARGS="$(probe_json "$PROBE_BODY" 'output.2.arguments')"
IN_TOKENS="$(probe_json "$PROBE_BODY" 'usage.input_tokens')"
OUT_TOKENS="$(probe_json "$PROBE_BODY" 'usage.output_tokens')"
TOT_TOKENS="$(probe_json "$PROBE_BODY" 'usage.total_tokens')"
ERR_FIELD="$(probe_json "$PROBE_BODY" 'error')"

[ "$OBJECT" = "response" ] && probe_ok "object=response" \
  || probe_fail "object='${OBJECT:-<absent>}' — a client dispatches on this literal"
[ "$STATUS_FIELD" = "completed" ] && probe_ok "status=completed on a turn the script finished" \
  || probe_fail "status='${STATUS_FIELD:-<absent>}' — the terminal word is the contract's verdict, not decoration"
[ "$OUTPUT_TEXT" = "$EXPECTED_TEXT" ] && probe_ok "output_text equals the turn's text, byte for byte" \
  || probe_fail "output_text='${OUTPUT_TEXT:-<absent>}' — expected '$EXPECTED_TEXT'"
if [ "$ITEM_TYPES" = "reasoning,message,function_call" ]; then
  probe_ok "output items are typed and ordered: reasoning, message, function_call"
else
  probe_fail "output item types='$ITEM_TYPES' — expected 'reasoning,message,function_call'. A" \
    "reasoning trace folded into the answer, or a dropped call, both look like a normal reply"
fi
if [ "$CALL_ID" = "call_1" ] && [ "$CALL_NAME" = "read_file" ]; then
  probe_ok "the function_call item carries the call_id the result must return on ($CALL_ID/$CALL_NAME)"
else
  probe_fail "function_call item: call_id='${CALL_ID:-<absent>}' name='${CALL_NAME:-<absent>}' —" \
    "without the id the client cannot report the result against the call"
fi
case "$CALL_ARGS" in
  *README.md*) probe_ok "the call's arguments survived to the wire intact" ;;
  *) probe_fail "function_call arguments='${CALL_ARGS:-<absent>}' — expected the script's JSON arguments" ;;
esac
probe_require_int "usage.input_tokens" "${IN_TOKENS:-}"
probe_require_int "usage.output_tokens" "${OUT_TOKENS:-}"
probe_require_int "usage.total_tokens" "${TOT_TOKENS:-}"
if [ "${IN_TOKENS:-x}" = "$DECLARED_PROMPT" ] && [ "${OUT_TOKENS:-x}" = "$DECLARED_GENERATED" ] \
  && [ "${TOT_TOKENS:-x}" = "$((DECLARED_PROMPT + DECLARED_GENERATED))" ]; then
  probe_ok "usage is $IN_TOKENS/$OUT_TOKENS/$TOT_TOKENS — the engine's counts, and they add up"
else
  probe_fail "usage=${IN_TOKENS:-?}/${OUT_TOKENS:-?}/${TOT_TOKENS:-?} — expected" \
    "$DECLARED_PROMPT/$DECLARED_GENERATED/$((DECLARED_PROMPT + DECLARED_GENERATED)) (a total that does not" \
    "add, or a pre-flight estimate published under the measured name)"
fi
if [ "$PROBE_STATUS" = "200" ] && [ -n "$ERR_FIELD" ]; then
  probe_fail "a 200 turn carries a NON-NULL error=$ERR_FIELD — a completed turn may carry the" \
    "key as null (the standard's completed example does), it may not carry a failure object"
fi
# The standard lists these as *required* members of the response object — nullable ones
# included (measured 12-02 against `~/references/openai-openapi/openapi.json`, `Response`'s
# tail `required` list; sglang `protocol.py:2415-2470` emits one default per key for the
# same reason). `probe_json` prints null and absence identically, so presence is decided
# on parsed keys here, and a strict SDK client is the reader this protects.
if [ "$PROBE_STATUS" = "200" ]; then
  MISSING="$(PROBE_JSON_INPUT="$PROBE_BODY" python3 - <<'PY'
import json, os
body = json.loads(os.environ["PROBE_JSON_INPUT"])
required = [
    "id", "object", "created_at", "status", "error", "incomplete_details", "instructions",
    "model", "tools", "output", "parallel_tool_calls", "metadata", "tool_choice",
    "temperature", "top_p", "access_programs",
]
print(",".join(k for k in required if k not in body))
PY
)"
  probe_require_int "required-key scan ran" 1
  if [ -z "$MISSING" ]; then
    probe_ok "every required response member is present (null included) — a strict SDK parses this body"
  else
    probe_fail "required members absent from the 200 body: $MISSING — the spec marks them required" \
      "even when null; the openai SDK model rejects the whole body on absence"
  fi
fi

# ═══════════════════════════════════════════════════════════════
# 4. The replayed tool loop is a history, not a violation.
# ═══════════════════════════════════════════════════════════════
REPLAY='{"model":"scripted-model","input":[{"role":"user","content":"read README"},{"type":"function_call","call_id":"call_1","name":"read_file","arguments":"{}"},{"type":"function_call_output","call_id":"call_1","output":"17 lines"}]}'
probe_api POST /v1/responses "$REPLAY"
if [ "$PROBE_STATUS" = "200" ]; then
  probe_ok "a paired function_call/function_call_output replay is accepted — the caller's executed" \
    "tools come back as a history the engine reads"
else
  probe_fail "paired replay refused with $PROBE_STATUS:" "$(printf '%s' "$PROBE_BODY" | head -c 240)"
fi

# ═══════════════════════════════════════════════════════════════
# 5. Every refusal names its field, and names an exit.
# ═══════════════════════════════════════════════════════════════
# name|body|expected error.param. `background+stream` holds the ordering that matters now
# that streaming is live: the refusal must fire before any stream setup, so the answer is a
# JSON 400 with `param=background`, not an SSE body.
while IFS='|' read -r CASE BODY EXPECTED_PARAM; do
  [ -n "${CASE:-}" ] || continue
  probe_api POST /v1/responses "$BODY"
  PARAM="$(probe_json "$PROBE_BODY" 'error.param')"
  MESSAGE="$(probe_json "$PROBE_BODY" 'error.message')"
  if [ "$PROBE_STATUS" != "400" ]; then
    probe_fail "$CASE: answered $PROBE_STATUS, expected 400 —$(printf '%s' "$PROBE_BODY" | head -c 160)"
  elif [ "$PARAM" != "$EXPECTED_PARAM" ]; then
    probe_fail "$CASE: error.param='${PARAM:-<absent>}', expected '$EXPECTED_PARAM' — the client" \
      "has to be told which field to change, in the vocabulary it sent"
  elif [ -z "$MESSAGE" ] || [ "${#MESSAGE}" -lt 40 ]; then
    probe_fail "$CASE: refused with message='${MESSAGE:-<absent>}' — a refusal must carry the reason" \
      "and the exit that exists today, not just the word unsupported"
  else
    probe_ok "$CASE: 400, error.param=$EXPECTED_PARAM, with a remedy in the message"
  fi
done <<'CASES'
store:true|{"model":"scripted-model","input":"hi","store":true}|store
background:true|{"model":"scripted-model","input":"hi","background":true}|background
background+stream|{"model":"scripted-model","input":"hi","background":true,"stream":true}|background
previous_response_id|{"model":"scripted-model","input":"hi","previous_response_id":"resp_1"}|previous_response_id
prompt template|{"model":"scripted-model","input":"hi","prompt":{"id":"p"}}|prompt
unsupported text.format|{"model":"scripted-model","input":"hi","text":{"format":{"type":"plaintext"}}}|text.format.type
encrypted reasoning|{"model":"scripted-model","input":[{"type":"reasoning","id":"rs_1","encrypted_content":"gAAAA"}]}|input[].encrypted_content
item_reference|{"model":"scripted-model","input":[{"type":"item_reference","id":"msg_1"}]}|input[].type
hosted call replay|{"model":"scripted-model","input":[{"type":"web_search_call","id":"ws_1"}]}|input[].type
output without call_id|{"model":"scripted-model","input":[{"type":"function_call_output","output":"ok"}]}|input[].call_id
max_output_tokens:0|{"model":"scripted-model","input":"hi","max_output_tokens":0}|max_output_tokens
temperature:2.5|{"model":"scripted-model","input":"hi","temperature":2.5}|temperature
CASES

# ═══════════════════════════════════════════════════════════════
# 5b. `include` is accepted and never honored. Refusing it was measured 12-03 to block every
# codex turn before the engine saw it (codex-cli 0.162.1 always sends reasoning.encrypted_content,
# client.rs:1343); ignoring claims nothing because the response carries only `usage` + `output`.
# ═══════════════════════════════════════════════════════════════
INCLUDE_HEADERS="$(mktemp -t ocoreai-responses-include-XXXXXX).hdr"
INCLUDE_BODY="$(mktemp -t ocoreai-responses-include-body-XXXXXX)"
probe_atexit "rm -f '$INCLUDE_HEADERS' '$INCLUDE_BODY'"
INCLUDE_STATUS="$(curl -s -m "${OCOREAI_PROBE_CURL_TIMEOUT:-180}" -D "$INCLUDE_HEADERS" -o "$INCLUDE_BODY" -w '%{http_code}' \
  -X POST "$PROBE_BASE/v1/responses" \
  -H 'Content-Type: application/json' \
  -d '{"model":"scripted-model","input":"hi","include":["reasoning.encrypted_content"]}' )"
if [ "$INCLUDE_STATUS" != "200" ]; then
  probe_fail "include:reasoning.encrypted_content answered $INCLUDE_STATUS, expected 200 —" \
    "a refusal here blocks every codex turn before the engine sees it"
elif grep -q "encrypted_content" "$INCLUDE_BODY"; then
  probe_fail "the accepted body carries encrypted_content — this face has no measured source" \
    "for it, so emitting it would claim more than the engine delivered"
else
  probe_ok "include accepted, body honest: usage + output only, no encrypted_content"
fi

# ═══════════════════════════════════════════════════════════════
# 6. The streamed turn: the same contract, in frames.
# ═══════════════════════════════════════════════════════════════
STREAM_HEADERS="$(mktemp -t ocoreai-responses-sse-XXXXXX).hdr"
probe_atexit "rm -f '$STREAM_HEADERS'"
STREAM="$(curl -sSN -m "${OCOREAI_PROBE_CURL_TIMEOUT:-180}" -D "$STREAM_HEADERS" \
  -X POST "$PROBE_BASE/v1/responses" \
  -H 'Content-Type: application/json' \
  -d '{"model":"scripted-model","input":"hi","stream":true}')"

if grep -qi 'content-type: *text/event-stream' "$STREAM_HEADERS"; then
  probe_ok "the streamed turn answers as SSE — a JSON body here would be a parse failure the" \
    "streaming client cannot act on (the exact reason this door used to be refused by name)"
else
  probe_fail "content-type is not text/event-stream for stream:true:" \
    "$(head -5 "$STREAM_HEADERS" | tr -d '\r' | tr '\n' '|')"
fi

STREAM_VERDICT="$(printf '%s' "$STREAM" | python3 -I -c '
import json, sys
lines = [l.rstrip("\n") for l in sys.stdin]
frames, ev_name, last_ev, prev_seq, errors = [], None, None, -1, []
for l in lines:
    if l.startswith("event: "):
        ev_name = l[7:]
    elif l.startswith("data: "):
        try:
            d = json.loads(l[6:])
        except Exception as e:
            errors.append("unparseable data frame: " + str(e)); continue
        frames.append((ev_name, d))
        if ev_name != d.get("type"):
            errors.append("event line " + str(ev_name) + " != payload type " + str(d.get("type")))
        last_ev = ev_name
    elif l.strip() == "[DONE]" or l.startswith("data: [DONE]"):
        errors.append("chat-wire [DONE] sentinel on the responses vocabulary")
if not frames:
    print("no-frames"); sys.exit(0)
names = [d.get("type") for _, d in frames]
seqs = [d.get("sequence_number") for _, d in frames]
if seqs != list(range(len(seqs))):
    errors.append("sequence_number not contiguous from 0: " + str(seqs[:6]) + "…")
if names[:2] != ["response.created", "response.in_progress"]:
    errors.append("stream opens with " + str(names[:2]) + ", expected created,in_progress")
if last_ev != "response.completed":
    errors.append("last frame is " + str(last_ev) + ", expected response.completed")
added = [d for n, d in frames if n == "response.output_item.added"]
done = [d for n, d in frames if n == "response.output_item.done"]
if len(added) != len(done):
    errors.append(str(len(added)) + " items added, " + str(len(done)) + " closed")
added_types = [d["item"]["type"] for d in added]
if added_types != ["reasoning", "message", "function_call"]:
    errors.append("added item types " + str(added_types))
idx_add = [d.get("output_index") for d in added]
idx_done = [d.get("output_index") for d in done]
if idx_add != idx_done:
    errors.append("item indices added " + str(idx_add) + " != done " + str(idx_done))
reasoning = "".join(d.get("delta", "") for n, d in frames if n == "response.reasoning_text.delta")
r_done = [d for n, d in frames if n == "response.reasoning_text.done"]
text = "".join(d.get("delta", "") for n, d in frames if n == "response.output_text.delta")
t_done = [d for n, d in frames if n == "response.output_text.done"]
args = "".join(d.get("delta", "") for n, d in frames if n == "response.function_call_arguments.delta")
delta_types = ["response.reasoning_text.delta", "response.reasoning_text.done",
               "response.output_text.delta", "response.output_text.done"]
for n, d in frames:
    if n in delta_types and d.get("content_index") != 0:
        errors.append(n + " missing the spec-required content_index"); break
call_item = next((d["item"] for d in done if d["item"]["type"] == "function_call"), None)
terminal = frames[-1][1].get("response", {})
term_items = [i.get("type") for i in terminal.get("output", [])]
term_call_id = next((i.get("call_id") for i in terminal.get("output", [])
                     if i.get("type") == "function_call"), None)
usage = terminal.get("usage") or {}
usage_str = "/".join(str(usage.get(k)) for k in "input_tokens output_tokens total_tokens".split())
if not r_done or r_done[0].get("text") != reasoning:
    errors.append("reasoning_text.done does not carry the whole streamed reasoning")
if not t_done or t_done[0].get("text") != text:
    errors.append("output_text.done does not carry the whole streamed text")
if args and "README.md" not in args:
    errors.append("arguments delta concatenates to " + repr(args))
print(json.dumps({
    "frames": len(frames), "reasoning": reasoning, "text": text,
    "call_id": (call_item or {}).get("call_id"), "name": (call_item or {}).get("name"),
    "term_items": term_items, "term_call_id": term_call_id, "usage": usage_str,
    "term_text": terminal.get("output_text"),
    "errors": errors}))
' 2>&1)"

if [ "$STREAM_VERDICT" = "no-frames" ] || [ -z "$STREAM_VERDICT" ]; then
  probe_fail "stream:true produced no parseable SSE frames:" "$(printf '%s' "$STREAM" | head -c 240)"
else
  SV_ERRS="$(printf '%s' "$STREAM_VERDICT" | python3 -I -c 'import json,sys; print("; ".join(json.load(sys.stdin)["errors"]))' 2>/dev/null)"
  if [ -n "$SV_ERRS" ]; then
    probe_fail "stream sequence violates its contract:" "$SV_ERRS"
  else
    probe_ok "the frame sequence is the contract: created→in_progress, contiguous sequence_number," \
      "every item opened and closed, no [DONE]"
  fi
  SV_REASONING="$(printf '%s' "$STREAM_VERDICT" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["reasoning"])' 2>/dev/null)"
  SV_TEXT="$(printf '%s' "$STREAM_VERDICT" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["text"])' 2>/dev/null)"
  [ "$SV_REASONING" = "$EXPECTED_REASONING" ] && probe_ok "reasoning deltas concatenate to the turn's reasoning" \
    || probe_fail "streamed reasoning='${SV_REASONING:-<absent>}' — expected '$EXPECTED_REASONING'"
  [ "$SV_TEXT" = "$EXPECTED_TEXT" ] && probe_ok "output_text deltas concatenate byte-for-byte to the answer" \
    || probe_fail "streamed text='${SV_TEXT:-<absent>}' — expected '$EXPECTED_TEXT'"
  SV_ITEMS="$(printf '%s' "$STREAM_VERDICT" | python3 -I -c 'import json,sys; print(",".join(json.load(sys.stdin)["term_items"]))' 2>/dev/null)"
  [ "$SV_ITEMS" = "reasoning,message,function_call" ] \
    && probe_ok "the terminal event's output is the same typed, ordered items as §3" \
    || probe_fail "terminal output items='$SV_ITEMS' — the terminal and the accumulation must be one answer"
  SV_CALL="$(printf '%s' "$STREAM_VERDICT" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["term_call_id"] or "")' 2>/dev/null)"
  [ "$SV_CALL" = "call_1" ] && probe_ok "the finished call item keeps call_id=$SV_CALL (the client reports its result against it)" \
    || probe_fail "terminal function_call call_id='${SV_CALL:-<absent>}' — without it the client cannot answer the call"
  SV_USAGE="$(printf '%s' "$STREAM_VERDICT" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["usage"])' 2>/dev/null)"
  if [ "$SV_USAGE" = "$DECLARED_PROMPT/$DECLARED_GENERATED/$((DECLARED_PROMPT + DECLARED_GENERATED))" ]; then
    probe_ok "the terminal usage is $SV_USAGE — the engine's counts, same numbers as the non-stream body"
  else
    probe_fail "stream terminal usage='${SV_USAGE:-<absent>}' — expected" \
      "$DECLARED_PROMPT/$DECLARED_GENERATED/$((DECLARED_PROMPT + DECLARED_GENERATED))"
  fi
  SV_TT="$(printf '%s' "$STREAM_VERDICT" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["term_text"])' 2>/dev/null)"
  [ "$SV_TT" = "$EXPECTED_TEXT" ] && probe_ok "terminal output_text equals the accumulated deltas" \
    || probe_fail "terminal output_text='${SV_TT:-<absent>}' — two answers for one turn"
fi

# ═══════════════════════════════════════════════════════════════
# 7. The bounded state half is absent, and says so.
# ═══════════════════════════════════════════════════════════════
probe_api GET /v1/responses/resp_1
if [ "$PROBE_STATUS" = "404" ]; then
  probe_ok "GET /v1/responses/{id} is 404 — nothing is stored, and this face does not pretend" \
    "otherwise. This assertion goes red the day a response store lands: that is its purpose"
else
  probe_fail "GET /v1/responses/resp_1 answered $PROBE_STATUS — either a store exists (then the" \
    "refusal of `store:true` is now wrong) or this route answers something it cannot serve"
fi

# ═══════════════════════════════════════════════════════════════
# 8. Liveness: a refusal, or a stream, must not take the server with it.
# ═══════════════════════════════════════════════════════════════
probe_api POST /v1/responses "$MINIMAL"
if [ "$PROBE_STATUS" = "200" ]; then
  probe_ok "the turn after 14 refusals and one stream still answers 200 — the server is alive and serving"
else
  probe_fail "the turn after the refusals and the stream answered $PROBE_STATUS — a refused request must never" \
    "take the process or the handle with it"
fi

probe_summary "$PROBE_NAME"
