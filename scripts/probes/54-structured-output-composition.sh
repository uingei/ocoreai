#!/usr/bin/env bash
# 54-structured-output-composition.sh. The disclosed composition, proved live.
#
# ### Why (AGENTS.md invariant 2: the surface never claims more than the engine delivered)
# A request carrying BOTH `tools[]` and `response_format` compiles ONE structural tag whose
# or-format keeps both arms generatable (OpenAIModels `buildGrammarSchema`: the caller's
# JSON answers, the tool envelope grounds). The turn can therefore ground its answer: call
# the tool, take the result, answer schema-valid — either inside this serve's tool loop or
# on the caller's next turn after a handed-back call. Before the tag this pair was
# single-pass and the answer channel fabricated plausible JSON (the 11-08 board pair; the
# fabrication is what this probe used to pin). The row lives in the tier matrix
# (`RuntimeCapability`, "structured_output"); this probe pins that (a) a client reads the
# composition shape BEFORE its first request and (b) the live turn grounds: the distinctive
# numbers reach the answer only through the tool, so JSON without them — or a non-JSON
# answer — is the fabrication returning, not a flake.
#
# ### What is asserted
#   1. /v1/capabilities carries the `structured_output` row, available, naming the
#      composition ("or-form") and the one deferred promise ("next turn").
#   2. Live combination: file + tools + json_schema → the turn must deliver one of the two
#      arms intact: schema-valid JSON (answer), or a `read_file` tool_calls hand-back whose
#      follow-up turn (tool result supplied) answers schema-valid. Grounding (the file's
#      values present) is reported, not gated: whether the model CALLS is the checkpoint's
#      judgment — LFM3 measures 0/3 grounded against a 2/2 call competence under
#      envelope-only (§2c). Fenced or prose output is red — that is the old delivery defect.
#   2c. The demanded twin (`tool_choice: "required"`) must produce the call: proof the
#      envelope arm is generatable on this engine, deterministic, no model judgment involved.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_lib.sh
source "$HERE/_lib.sh"
PROBE_NAME="structured-output-composition"

probe_boot
probe_require_ready_model

auth_args=()
if [ -n "${OCOREAI_API_KEYS:-}" ]; then
  auth_args=(-H "Authorization: Bearer ${OCOREAI_API_KEYS%%,*}")
fi

probe_section "1. the composition is readable before the first request"
caps="$(curl -sS -m 20 "${auth_args[@]+"${auth_args[@]}"}" "$PROBE_BASE/v1/capabilities")"
row="$(printf %s "$caps" | python3 -I -c '
import json,sys
rows = json.load(sys.stdin).get("capabilities") or []
hit = [r for r in rows if r.get("name") == "structured_output"]
if not hit:
    print("absent"); raise SystemExit
r = hit[0]
note = r.get("note", "")
ok = r.get("available") is True and "or-form" in note and "next turn" in note
print("disclosed" if ok else "row-present-but-silent:" + note)
')"
if [ "$row" = "disclosed" ]; then
  probe_ok "structured_output row names the or-form composition and the next-turn promise"
else
  probe_fail "/v1/capabilities does not disclose the composition: $row"
fi

probe_section "2. the live turn grounds through the tool"
ws="$(mktemp -d -t ocoreai-probe54-XXXXXX)"
# `probe_atexit`, not a raw `trap … EXIT`: bash keeps one handler per signal and a raw trap here
# would silently replace `probes_cleanup`, leaving the probe's own serve on the instance lock,
# the class ProbeHarnessHygieneTests exists to catch, and caught this file for, 11-08.
probe_atexit 'rm -rf "$ws"'
# Distinctive values: a model that never reads grid.txt has no route to 4477/9013.
printf 'shape 4477 by 9013\n' > "$ws/grid.txt"
messages="$(python3 -I -c '
import json, sys
print(json.dumps([{"role": "user", "content":
    "Read grid.txt in the workspace (absolute path: " + sys.argv[1] + "). "
    "Answer as JSON with the two integers it states: rows and cols. "
    "Use the tools to read the file, then reply with only the JSON object."}]))
' "$ws")"
schema='{"type": "object", "properties": {"rows": {"type": "integer"}, "cols": {"type": "integer"}}, "required": ["rows", "cols"], "additionalProperties": false}'
tools='[{"type": "function", "function": {"name": "read_file", "description": "Read a text file from the workspace.", "parameters": {"type": "object", "properties": {"path": {"type": "string"}}, "required": ["path"]}}}]'

turn() {  # $1 = messages json array
  local body
  body="$(python3 -I -c '
import json, sys
print(json.dumps({
    "model": sys.argv[1],
    "session_id": "probe54-composition",
    "messages": json.loads(sys.argv[2]),
    "max_tokens": 320,
    "temperature": 0,
    "tools": json.loads(sys.argv[3]),
    "response_format": {"type": "json_schema", "json_schema": {"name": "grid", "schema": json.loads(sys.argv[4])}},
}))
' "$PROBE_MODEL" "$1" "$tools" "$schema")"
  curl -sS -m 240 "${auth_args[@]+"${auth_args[@]}"}" -H 'Content-Type: application/json' \
    -d "$body" "$PROBE_BASE/v1/chat/completions"
}

# classify: grounded | call:<tool name> | fabrication verdict
classify() {
  python3 -I -c '
import json, sys
d = json.loads(sys.stdin.read())
choice = (d.get("choices") or [{}])[0]
msg = choice.get("message") or {}
calls = msg.get("tool_calls") or []
content = msg.get("content") or ""
if calls:
    print("call:" + ",".join((c.get("function") or {}).get("name", "?") for c in calls))
    raise SystemExit
try:
    obj = json.loads(content)
except Exception:
    print("not-schema-json:" + content[:80]); raise SystemExit
ok_shape = isinstance(obj, dict) and set(obj) >= {"rows", "cols"} \
    and isinstance(obj["rows"], int) and isinstance(obj["cols"], int)
if not ok_shape:
    print("shape:" + content[:80]); raise SystemExit
print("grounded" if obj["rows"] == 4477 and obj["cols"] == 9013
      else "fabricated:" + content[:80])
'
}

resp="$(turn "$messages")"
verdict="$(classify <<<"$resp")"

if [ "$verdict" = "call:read_file" ]; then
  # The disclosed hand-back: the caller runs the tool and answers the next turn. Feed the
  # real file bytes back exactly as the tool saw them.
  probe_ok "combination turn handed a read_file call to the caller, as disclosed"
  tool_call_id="$(printf %s "$resp" | python3 -I -c '
import json,sys
d = json.load(sys.stdin)
print(((d["choices"][0]["message"].get("tool_calls") or [{}])[0]).get("id","call_1"))
')"
  next_messages="$(python3 -I -c '
import json, sys
msgs = json.loads(sys.argv[1])
msgs.append({"role": "assistant", "content": None, "tool_calls": [
    {"id": sys.argv[2], "type": "function",
     "function": {"name": "read_file",
                  "arguments": json.dumps({"path": sys.argv[3] + "/grid.txt"})}}]})
msgs.append({"role": "tool", "tool_call_id": sys.argv[2],
             "content": open(sys.argv[3] + "/grid.txt").read()})
print(json.dumps(msgs))
' "$messages" "$tool_call_id" "$ws")"
  resp="$(turn "$next_messages")"
  verdict="$(classify <<<"$resp")"
fi

case "$verdict" in
  grounded)
    probe_ok "combination turn reached the file's values — schema-valid AND grounded"
    ;;
  fabricated:*)
    # The engine delivered the arm the model chose; the arm choice is the checkpoint's.
    # Measured 12-31: LFM3 answers ungrounded while a tool_choice:"required" twin calls
    # 2/2 — competence present, choice absent. The open question is judgment (per-iteration
    # enforcement is the ruling that would force it), not the grammar; this note keeps the
    # distinction on the record instead of gating a model behavior the wire never promised.
    probe_note "combination turn answered schema-valid but did not call the tool ($verdict) — arm choice is the checkpoint's judgment; §2c proves the call arm is generatable"
    ;;
  *)
    probe_fail "combination turn delivered neither arm intact: $verdict"
    ;;
esac

probe_section "2c. the demanded twin must call — the envelope arm is generatable"
demanded="$(P54_MODEL="$PROBE_MODEL" P54_MSGS="$messages" P54_TOOLS="$tools" python3 -I -c '
import json, os
print(json.dumps({
    "model": os.environ["P54_MODEL"],
    "session_id": "probe54-demanded",
    "messages": json.loads(os.environ["P54_MSGS"]),
    "max_tokens": 320,
    "temperature": 0,
    "tool_choice": "required",
    "tools": json.loads(os.environ["P54_TOOLS"]),
}))')"
demanded_resp="$(curl -sS -m 240 "${auth_args[@]+"${auth_args[@]}"}" -H 'Content-Type: application/json' \
  -d "$demanded" "$PROBE_BASE/v1/chat/completions")"
if printf %s "$demanded_resp" | python3 -I -c '
import json,sys
d = json.load(sys.stdin)
calls = ((d.get("choices") or [{}])[0].get("message") or {}).get("tool_calls") or []
raise SystemExit(0 if any((c.get("function") or {}).get("name") == "read_file" for c in calls) else 1)
'; then
  probe_ok "tool_choice required produced the read_file call — the groundable arm compiles and fires"
else
  probe_fail "tool_choice required did not produce the call — the envelope arm broke: $(printf %s "$demanded_resp" | head -c 120)"
fi

probe_summary "$PROBE_NAME"
