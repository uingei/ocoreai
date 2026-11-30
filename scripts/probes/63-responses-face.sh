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
#   6. The bounded state half is genuinely absent: `GET /v1/responses/{id}` answers 404. This
#      assertion turns red the day a store lands, which is the point of writing it down.
#   7. Liveness after refusals: the next legal turn still answers 200 (the probe-09 rule — a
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
if [ "$PROBE_STATUS" = "200" ] && [ -n "$ERR_FIELD" ] && [ "$ERR_FIELD" != "None" ]; then
  probe_fail "a 200 turn carries error=$ERR_FIELD — a completed turn must not publish a failure field"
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
# name|body|expected error.param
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
stream:true|{"model":"scripted-model","input":"hi","stream":true}|stream
previous_response_id|{"model":"scripted-model","input":"hi","previous_response_id":"resp_1"}|previous_response_id
prompt template|{"model":"scripted-model","input":"hi","prompt":{"id":"p"}}|prompt
include[]|{"model":"scripted-model","input":"hi","include":["file_search_call.results"]}|include
hosted tool|{"model":"scripted-model","input":"hi","tools":[{"type":"web_search"}]}|tools[].type
unsupported text.format|{"model":"scripted-model","input":"hi","text":{"format":{"type":"plaintext"}}}|text.format.type
encrypted reasoning|{"model":"scripted-model","input":[{"type":"reasoning","id":"rs_1","encrypted_content":"gAAAA"}]}|input[].encrypted_content
item_reference|{"model":"scripted-model","input":[{"type":"item_reference","id":"msg_1"}]}|input[].type
hosted call replay|{"model":"scripted-model","input":[{"type":"web_search_call","id":"ws_1"}]}|input[].type
output without call_id|{"model":"scripted-model","input":[{"type":"function_call_output","output":"ok"}]}|input[].call_id
max_output_tokens:0|{"model":"scripted-model","input":"hi","max_output_tokens":0}|max_output_tokens
temperature:2.5|{"model":"scripted-model","input":"hi","temperature":2.5}|temperature
CASES

# ═══════════════════════════════════════════════════════════════
# 6. The bounded state half is absent, and says so.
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
# 7. Liveness: a refusal must not take the server with it.
# ═══════════════════════════════════════════════════════════════
probe_api POST /v1/responses "$MINIMAL"
if [ "$PROBE_STATUS" = "200" ]; then
  probe_ok "the turn after 14 refusals still answers 200 — the server is alive and serving"
else
  probe_fail "the turn after the refusals answered $PROBE_STATUS — a refused request must never" \
    "take the process or the handle with it"
fi

probe_summary "$PROBE_NAME"
