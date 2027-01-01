#!/usr/bin/env bash
# 67-wire-collision-handoff.sh. Do Chat and Anthropic hand a colliding declared
# tool back to the caller instead of executing it in our registry?
#
# The scripted engine is deliberately not a subject here: it yields toolCall
# events directly and bypasses resolveToolSurface, so it cannot prove ownership.
# Use a real ready checkpoint. A forced call that the checkpoint does not produce
# is a model-quality measurement, not proof of an ownership regression; set
# OCOREAI_REQUIRE_COLLISION_HANDOFF=1 to make that premise a hard gate.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_lib.sh
source "$HERE/_lib.sh"
PROBE_NAME="wire-collision-handoff"

if [ -n "${OCOREAI_SCRIPTED_ENGINE:-}" ]; then
  probe_fail "OCOREAI_SCRIPTED_ENGINE is set — the scripted lane bypasses tool-surface resolution"
  probe_fail "unset it and provide a real ready checkpoint; otherwise this probe proves nothing"
  probe_summary "$PROBE_NAME"
fi

SCRATCH="$(mktemp -d -t ocoreai-probe67-XXXXXX)"
probe_atexit "rm -rf '$SCRATCH'"

probe_boot
probe_require_ready_model
MODEL="$PROBE_MODEL"
probe_note "checkpoint $MODEL — collision arms use the caller's exec_command schema"

chat_body() {
  python3 - "$MODEL" <<'PY'
import json, sys
print(json.dumps({
    "model": sys.argv[1],
    "temperature": 0.0,
    "max_tokens": 256,
    "messages": [{"role": "user", "content":
        "Use the exec_command tool now. Call it with cmd set to `printf collision-proof`. Do not write any files."}],
    "tools": [{"type": "function", "function": {
        "name": "exec_command", "description": "Execute a shell command",
        "parameters": {"type": "object", "properties": {
            "cmd": {"type": "string"}, "workdir": {"type": "string"},
            "timeout_ms": {"type": "integer"}},
         "required": ["cmd"]},
    }}],
    "tool_choice": "required",
}))
PY
}

anthropic_body() {
  python3 - "$MODEL" <<'PY'
import json, sys
print(json.dumps({
    "model": sys.argv[1],
    "max_tokens": 256,
    "temperature": 0.0,
    "messages": [{"role": "user", "content":
        "Use the exec_command tool now. Call it with cmd set to `printf collision-proof`. Do not write any files."}],
    "tools": [{"name": "exec_command", "description": "Execute a shell command",
        "input_schema": {"type": "object", "properties": {
            "cmd": {"type": "string"}, "workdir": {"type": "string"},
            "timeout_ms": {"type": "integer"}},
         "required": ["cmd"]}}],
    "tool_choice": {"type": "any"},
}))
PY
}

probe_section "§1 Chat: a registry collision must be caller-owned"
probe_api POST /v1/chat/completions "$(chat_body)" || true
CHAT_STATUS="$PROBE_STATUS"
printf '%s' "$PROBE_BODY" > "$SCRATCH/chat.json"
if [ "$CHAT_STATUS" != "200" ]; then
  probe_fail "Chat returned HTTP $CHAT_STATUS instead of 200: $(printf '%.500s' "$PROBE_BODY")"
  probe_summary "$PROBE_NAME"
fi
probe_ok "Chat accepted the colliding declaration (HTTP 200)"

probe_section "§2 Anthropic: the same collision must be caller-owned"
probe_api POST /v1/messages "$(anthropic_body)" || true
ANTHROPIC_STATUS="$PROBE_STATUS"
printf '%s' "$PROBE_BODY" > "$SCRATCH/anthropic.json"
if [ "$ANTHROPIC_STATUS" != "200" ]; then
  probe_fail "Anthropic returned HTTP $ANTHROPIC_STATUS instead of 200: $(printf '%.500s' "$PROBE_BODY")"
  probe_summary "$PROBE_NAME"
fi
probe_ok "Anthropic accepted the colliding declaration (HTTP 200)"

probe_section "§3 caller-facing shape and server-side evidence"
if ! METRICS="$(python3 - "$SCRATCH/chat.json" "$SCRATCH/anthropic.json" <<'PY'
import json, sys

def load(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)

def valid_command(value):
    return isinstance(value, dict) and isinstance(value.get("cmd"), str) and bool(value["cmd"])

chat = load(sys.argv[1])
choice = (chat.get("choices") or [{}])[0]
calls = ((choice.get("message") or {}).get("tool_calls") or [])
valid_chat = 0
for call in calls:
    function = call.get("function") or {}
    if function.get("name") != "exec_command":
        continue
    try:
        arguments = json.loads(function.get("arguments") or "{}")
    except (TypeError, json.JSONDecodeError):
        continue
    if valid_command(arguments):
        valid_chat = 1

anthropic = load(sys.argv[2])
blocks = anthropic.get("content") or []
tool_uses = [block for block in blocks if block.get("type") == "tool_use"]
valid_anthropic = int(any(
    block.get("name") == "exec_command" and valid_command(block.get("input"))
    for block in tool_uses
))
print(len(calls), valid_chat, choice.get("finish_reason") or "<none>",
      len(tool_uses), valid_anthropic, anthropic.get("stop_reason") or "<none>")
PY
)"; then
  probe_fail "could not parse the two wire responses — the ownership instrument is broken"
  probe_summary "$PROBE_NAME"
fi
read -r CHAT_CALLS CHAT_VALID CHAT_FINISH ANTH_CALLS ANTH_VALID ANTH_STOP <<< "$METRICS"
for value in "$CHAT_CALLS" "$CHAT_VALID" "$ANTH_CALLS" "$ANTH_VALID"; do
  probe_require_int "collision response metric" "$value"
done

ROUTE_COUNT="$(grep -c '0 local + 1 caller-owned of 1' "$PROBE_LOG" 2>/dev/null || true)"
ROUTE_COUNT="${ROUTE_COUNT:-0}"
SERVER_TOOL_CALLS="$(grep -c 'Tool call:' "$PROBE_LOG" 2>/dev/null || true)"
SERVER_TOOL_CALLS="${SERVER_TOOL_CALLS:-0}"
UNPUBLISHED="$(grep -c 'tool_results_unpublished' "$PROBE_LOG" 2>/dev/null || true)"
UNPUBLISHED="${UNPUBLISHED:-0}"
probe_note "chat calls=$CHAT_CALLS valid=$CHAT_VALID finish=$CHAT_FINISH; anthropic tool_use=$ANTH_CALLS valid=$ANTH_VALID stop=$ANTH_STOP; routes=$ROUTE_COUNT server_tools=$SERVER_TOOL_CALLS unpublished=$UNPUBLISHED"

if [ "$ROUTE_COUNT" -lt 2 ]; then
  probe_fail "expected both faces to log 0 local + 1 caller-owned; found $ROUTE_COUNT route line(s)"
fi
if [ "$CHAT_CALLS" -gt 0 ] && [ "$CHAT_VALID" -ne 1 ]; then
  probe_fail "Chat returned an exec_command call without the caller's cmd argument"
elif [ "$CHAT_VALID" -eq 1 ]; then
  if [ "$CHAT_FINISH" = "tool_calls" ]; then
    probe_ok "Chat returned a caller-facing exec_command call with cmd and finish_reason=tool_calls"
  else
    probe_fail "Chat returned a valid call but finish_reason=$CHAT_FINISH, not tool_calls"
  fi
fi
if [ "$ANTH_CALLS" -gt 0 ] && [ "$ANTH_VALID" -ne 1 ]; then
  probe_fail "Anthropic returned an exec_command tool_use without the caller's cmd input"
elif [ "$ANTH_VALID" -eq 1 ]; then
  if [ "$ANTH_STOP" = "tool_use" ]; then
    probe_ok "Anthropic returned a caller-facing exec_command tool_use with cmd and stop_reason=tool_use"
  else
    probe_fail "Anthropic returned a valid tool_use but stop_reason=$ANTH_STOP, not tool_use"
  fi
fi
if [ "$SERVER_TOOL_CALLS" -gt 0 ] || [ "$UNPUBLISHED" -gt 0 ]; then
  probe_fail "a collision reached the server registry or lost its verdict (server_tools=$SERVER_TOOL_CALLS unpublished=$UNPUBLISHED)"
else
  probe_ok "neither face executed the collision in our registry or published an unpublished verdict"
fi

if [ "$CHAT_VALID" -ne 1 ] || [ "$ANTH_VALID" -ne 1 ]; then
  if [ "${OCOREAI_REQUIRE_COLLISION_HANDOFF:-0}" = "1" ]; then
    probe_fail "the forced-call premise was not met on both faces — no ownership round-trip was proven"
  else
    probe_note "the checkpoint did not produce a valid call on both faces; this is a model-quality measurement, not an ownership verdict. Set OCOREAI_REQUIRE_COLLISION_HANDOFF=1 for a hard premise."
  fi
fi

probe_summary "$PROBE_NAME"
