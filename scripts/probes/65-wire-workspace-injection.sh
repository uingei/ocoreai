#!/usr/bin/env bash
# 65-wire-workspace-injection.sh. Does a compat face send ONLY what the caller sent?
#
# ### Why this file exists
# `docs/agent/open-items.md` (the Codex row, added 12-03) carries the measured harm: a `serve` whose
# workspace was this repo answered a caller that sent `{"messages":[{"role":"user","content":"hi"}]}`
# with `Assembled prompt [chat]: … systemChars=19365`, against `systemChars=2692` on the same binary
# with no workspace stated. The 16.7 KB difference was this server's own instruction chain — the
# `working_directory:` line plus the discovered `AGENTS.md` chain — appended to a stranger's prompt.
# The kept codex transcript shows what that bought: the model read our README's probe lines out of its
# own prompt, decided "the task seems to be about running probes", and one run wrote its deliverable
# into the battery's directory because the injected chain named that path. vllm, sglang and ollama each
# serve only what the caller sends, so this was ours to fix, not the field's to accommodate.
#
# ### The claim, and why it cannot pass vacuously
# One boot per arm, same body, same scripted lane, and the verdict is the PAIRED DELTA of the server's
# own `systemChars` (`Assembled prompt …` in its log, the same witness `scripts/eval/run.sh`'s premise
# floor reads):
#   §1 off arm (default)      -> chars_off
#   §2 consent arm (`OCOREAI_WIRE_WORKSPACE_INSTRUCTIONS=1`) -> chars_on
#   §3 hard claim             -> chars_on - chars_off >= the planted doc's own bytes
# The delta is the whole test, and it reds in BOTH directions: the pre-fix shape carried the doc in
# both arms, so the delta read ~0 and §3 was red against it; a consent flag that stopped injecting
# reads ~0 too. A probe that compared only §1 against an absolute band could go green by the skills
# prompt growing past the band, and that is the failure this shape refuses.
# §4 carries the same consent onto the face that bills for it: `/v1/messages/count_tokens` promises to
# count what `/v1/messages` would render, so its number must move with the flag or the count is a
# second, divergent home for the same promise.
#
# ### Weight-free
# `OCOREAI_SCRIPTED_ENGINE` drives both boots, so this costs no checkpoint and can hold a CI seat
# (`docs/agent/open-items.md`, the row on which tiers the scripted lane may run in).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_lib.sh
source "$HERE/_lib.sh"
PROBE_NAME="wire-workspace-injection"

DOC_BYTES=4096
WS="$(mktemp -d -t ocoreai-wsconsent-XXXXXX)"
SCRIPT_FILE="$(mktemp -t ocoreai-script-XXXXXX).json"
probe_atexit "rm -rf '$WS'; rm -f '$SCRIPT_FILE'"

cat > "$SCRIPT_FILE" <<'JSON'
{"segments":["ok"],"finishReason":"eos","promptTokens":7,"generatedTokens":1}
JSON
export OCOREAI_SCRIPTED_ENGINE="$SCRIPT_FILE"

# One doc, one exact size, discovered because it is the workspace itself (`WorkspaceContext` walks up
# for a `.git` root and finds none under a temp directory, so this cwd is the whole chain).
python3 -I -c "
import pathlib, sys
body = 'PROJECT RULE: every reply must end in a haiku. '
line = body * 8 + '\n'
out = (line * (int(sys.argv[2]) // len(line) + 1))[:int(sys.argv[2])]
pathlib.Path(sys.argv[1]).write_text(out)
" "$WS/AGENTS.md" "$DOC_BYTES"
REALLY="$(wc -c < "$WS/AGENTS.md" | tr -d ' ')"
if [ "$REALLY" != "$DOC_BYTES" ]; then
  probe_fail "the planted doc is $REALLY B, not $DOC_BYTES — §3's floor is the doc's own size, so a" \
    " mis-sized fixture makes the delta unverifiable"
fi
probe_note "workspace $WS holds one AGENTS.md of $REALLY B; both arms POST the same two-message body"

BODY='{"model":"scripted-model","messages":[{"role":"user","content":"hi"}]}'

# The planted directory IS the workspace: `probe_boot` starts the binary from the repo root, so
# without this export neither arm ever discovers the doc, and §3/§4 measure a delta of a chain
# that was never in either arm (measured 12-04: both arms counted the same 673 and §3 read its
# empty strings as a near-zero delta — a premise floor that cannot floor).
export OCOREAI_WORKSPACE="$WS"

# One arm: boot with the given consent, send the body on both faces, echo "chatChars countTokens".
# Only the LAST stdout line is the value pair: `probe_boot` and `probe_api` print their own
# NOTE/PASS lines to stdout, and this function runs inside a command substitution that captures
# all of them (measured 12-04: the `${OFF%% *}` parse ate the two-space indent of the first
# captured NOTE, so both arms "measured" an empty systemChars).
arm() { # $1 = 1 to opt in, anything else for the default
  local chars counted
  if [ "${1:-}" = "1" ]; then
    export OCOREAI_WIRE_WORKSPACE_INSTRUCTIONS=1
  else
    unset OCOREAI_WIRE_WORKSPACE_INSTRUCTIONS
  fi
  probe_boot
  probe_api POST /v1/chat/completions "$BODY"
  if [ "${PROBE_STATUS:-}" != "200" ]; then
    probe_fail "§$2 the scripted turn answered ${PROBE_STATUS:-no response} — the arm never made a" \
      " prompt to measure, so it can say nothing about what the prompt carried"
  fi
  chars="$(grep -oE 'systemChars=[0-9]+' "$PROBE_LOG" | cut -d= -f2 | sort -n | tail -1)"
  [ -n "$chars" ] || probe_fail "§$2 no 'Assembled prompt … systemChars=' line in $PROBE_LOG — the" \
    " server's own disclosure is gone, so neither arm's number exists"
  probe_api POST /v1/messages/count_tokens "$BODY"
  counted="$(probe_json "$PROBE_BODY" 'input_tokens')"
  case "$counted" in
    ''|*[!0-9]*) probe_fail "§$2 /v1/messages/count_tokens answered '${PROBE_BODY:-nothing}' without an" \
      " integer `input_tokens` — the count half is what the parity arm compares" ;;
  esac
  # Stop the server this script started before the next boot: it holds the single-instance lock, and
  # `_lib.sh` never reaps a server this probe owns (probe 38's precedent).
  if [ -n "${PROBE_PID:-}" ] && kill -0 "$PROBE_PID" 2>/dev/null; then
    kill -TERM "$PROBE_PID" 2>/dev/null || true
    for _ in $(seq 1 40); do kill -0 "$PROBE_PID" 2>/dev/null || break; sleep 0.5; done
    PROBE_PID=""
  fi
  echo "$chars $counted"
}

OFF="$(arm 0 1 | tail -1)"
OFF_CHARS="${OFF%% *}"
OFF_COUNT="${OFF##* }"
probe_require_int "§1 systemChars" "$OFF_CHARS" "the arm's value line did not carry a number"
probe_require_int "§1 count_tokens" "$OFF_COUNT" "the arm's value line did not carry a number"
probe_note "§1 default face: systemChars=$OFF_CHARS, count_tokens=$OFF_COUNT (workspace states a $REALLY B doc)"

ON="$(arm 1 2 | tail -1)"
ON_CHARS="${ON%% *}"
ON_COUNT="${ON##* }"
probe_require_int "§2 systemChars" "$ON_CHARS" "the arm's value line did not carry a number"
probe_require_int "§2 count_tokens" "$ON_COUNT" "the arm's value line did not carry a number"
probe_note "§2 consent face: systemChars=$ON_CHARS, count_tokens=$ON_COUNT"

DELTA=$((ON_CHARS - OFF_CHARS))
if [ "$DELTA" -ge "$DOC_BYTES" ]; then
  probe_ok "§3 the wire is pure by default and the consent is real: $OFF_CHARS -> $ON_CHARS chars" \
    "(+$DELTA, the doc alone is $REALLY)"
else
  probe_fail "§3 $OFF_CHARS default vs $ON_CHARS opted-in is a delta of $DELTA B, under the doc's own" \
    " $REALLY B: a near-zero delta means either the compat face still injects by default (the 12-03" \
    " shape) or OCOREAI_WIRE_WORKSPACE_INSTRUCTIONS injects nothing"
fi

# The count half is in TOKENS, the doc floor is in BYTES — comparing them directly was this
# probe's own first error (measured 12-04: the consent arm moved +1079 tokens for the 4096 B doc,
# a correct 3.8 B/token on this deliberately repetitive fixture, and a bytes floor convicted it).
# The floor is therefore docBytes/8 — 16 bytes per token, four times the measured shape's cost
# per token: the planted doc cannot fail it while injected, and a flag that injects nothing moves
# 0 and cannot pass it.
COUNT_FLOOR=$(( DOC_BYTES / 8 ))
COUNT_DELTA=$((ON_COUNT - OFF_COUNT))
if [ "$COUNT_DELTA" -ge "$COUNT_FLOOR" ]; then
  probe_ok "§4 the count follows the same consent: $OFF_COUNT -> $ON_COUNT input_tokens (+$COUNT_DELTA," \
    " floor $COUNT_FLOOR tokens for the $REALLY B doc) — count_tokens bills what the turn would actually render"
else
  probe_fail "§4 count_tokens moved only $COUNT_DELTA tokens ($OFF_COUNT -> $ON_COUNT), under the" \
    " $COUNT_FLOOR-token floor for the $REALLY B doc — the count half now reports a different prompt" \
    " than the turn sends"
fi

probe_summary "$PROBE_NAME"
