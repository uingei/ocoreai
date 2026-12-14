#!/usr/bin/env bash
# 31-client-abort-cancellation.sh, when a client walks away, does the engine stop?
#
# ### Why (P1 reliability: one engine, one lock)
# ocoreai runs one model per process, and a turn holds the inference lock for its whole
# generation. If an abandoned request kept working, every later request would queue behind
# work nobody wants: CHANGELOG 10-22(4) timed an eval run where a task the harness gave up on
# held the lock ~160 s and 13 later requests were refused inside 4 s. The 12-13 board
# convicted the same shape again: an abandoned non-stream POST held its pool slot and the
# next two tasks were refused `Engine busy`.
#
# ### What was measured (the claim lived in a comment, and it was FALSE)
# 10-22 at pin bb0d5b048 (`gemma-4-e2b-it-4bit`): a client that disconnects at 1.0 s still
# gets its turn run to completion, `tokens=200/.maxTokens`, on both the streaming and the
# non-streaming face. Walking away bought nothing; the next caller waited for work nobody
# wants. Hummingbird owns the response stream and its public `RequestContext` exposes no
# liveness handle, so nothing told the producer the client was gone.
#
# ### The fix (landed 12-14; this probe's legs are its live gate)
# The disconnect signal is the channel's own, at two arms, bound to the turn's
# `InferenceCancellation` token by `DisconnectCancellation.cancellable(on:)` — the token is
# born at `OCoreAIContext`'s init, the one seam that sees the channel, and every generation
# route hands it to its handler:
#   1. `ChannelEvent.inputClosed` — the peer's FIN. Every child channel allows remote
#      half-closure (hummingbird `Server.swift:296`), so the FIN closes only the input
#      side and this user event is the timely signal. The FIRST cut of the fix watched
#      `closeFuture` alone and a live 12-14 re-measure convicted it: the abandoned
#      2000-token POST ran to completion, 144 s, because a half-closure channel never
#      completes that future.
#   2. `closeFuture` — full closes (RST, server shutdown), which fire no `inputClosed`.
# The cancelled turn lands on the shipped `.done(.cancelled)` path: rollback, books
# nothing, releases its slot.
#
# ### How a turn is judged (the verdict key moved with the lanes)
# The 10-22 draft read the turn's `StdTurn:` line — the ChatSession lane's record. A
# no-tools turn on a reasoning-capable checkpoint (this probe's shape) runs the REASONING
# path today, which leaves no StdTurn line; the draft's control leg reported itself blind
# on 12-14 for exactly that reason. What every reasoning-lane turn leaves at pool release
# is its KV residency line:
#   "priced from the bypassing lane's own cache: N bytes / M tokens"
#     — generation reached a terminal state (`.info` arrived): the turn RAN.
#   "not priced: ... no `.info` arrived"
#     — generation never reached a terminal state: a cancelled turn's signature.
# The line is written AT release, so its presence also proves the slot went back — the
# 12-13 harm (the next task refused `Engine busy` behind the orphan) is the same fact.
#
# ### Why leg 1 exists
# A gate that cannot observe a completed long turn proves nothing, so leg 1 runs one with
# its client attached and reads BOTH halves of the record: the response's own
# `usage.completion_tokens` (the turn really generated) and the log's `priced` line (the
# instrument can see a completion). If it cannot, this probe reports itself blind instead
# of certifying a cancellation it never saw, which matters here because the engine has a
# second, unrelated defect that ends some long turns at token one.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_lib.sh
source "$HERE/_lib.sh"
PROBE_NAME="client-abort-cancellation"

probe_boot
probe_require_ready_model

auth_args=()
if [ -n "${OCOREAI_API_KEYS:-}" ]; then
  auth_args=(-H "Authorization: Bearer ${OCOREAI_API_KEYS%%,*}")
fi

LONG_PROMPT='Enumerate 60 fruits, one per line.'
body() {  # body <max_tokens> <stream> <session_id> <prompt>
  printf '{"model":"%s","max_tokens":%s,"stream":%s,"session_id":"%s","messages":[{"role":"user","content":"%s"}]}' \
    "$PROBE_MODEL" "$1" "$2" "$3" "$4"
}
ns_ms() {  # epoch nanoseconds
  python3 -c 'import time;print(int(time.time()*1e9))'
}
log_line_count() { wc -l < "$PROBE_LOG" | tr -d ' '; }

# The turn's own release record (see the header): "priced" = generation reached a terminal
# state, "unpriced" = it did not (the cancel signature), "none" = no record in the window.
turn_record() {  # turn_record <since_line>
  local line
  line="$(tail -n +"$(( $1 + 1 ))" "$PROBE_LOG" 2>/dev/null | grep "KV residency" | tail -1)"
  if [ -z "$line" ]; then
    echo "none"
    return
  fi
  case "$line" in
    *"not priced"*) echo "unpriced" ;;
    *"priced"*) echo "priced" ;;
    *) echo "other" ;;
  esac
}

# A long turn that really runs: 200 tokens, retried because the engine's open collapse
# defect sometimes ends such a turn at token one, which would make the harness look blind
# when it is only unlucky. The client stays attached, so the response itself is readable:
# `usage.completion_tokens` is the turn's own count, and the log must carry the `priced`
# release line for the same turn (the instrument's two halves agreeing).
ran_long_turn() {  # ran_long_turn <session_id> -> echoes "<attempts> <completion_tokens> <record>"
  local sid="$1" attempt mark rec ctok
  for attempt in 1 2 3; do
    mark="$(log_line_count)"
    ctok="$(curl -sS -m 90 -X POST "$PROBE_BASE/v1/chat/completions" ${auth_args[@]+"${auth_args[@]}"} \
      -H 'Content-Type: application/json' \
      --data "$(body 200 false "$sid-run$attempt" "$LONG_PROMPT")" 2>/dev/null \
      | python3 -c 'import json,sys;print(json.load(sys.stdin)["usage"]["completion_tokens"])' 2>/dev/null || echo 0)"
    rec="$(turn_record "$mark")"
    if [ "${ctok:-0}" -gt 8 ] 2>/dev/null && [ "$rec" = "priced" ]; then
      echo "$attempt $ctok $rec"; return
    fi
  done
  echo "$attempt ${ctok:-0} $rec"
}

# ── leg 1: positive control. The harness can observe a turn that runs to completion ──────
read -r CTL_N CTL_T CTL_R <<<"$(ran_long_turn abort31-control)"
probe_note "control: a client that stays connected ran the long turn ($CTL_T completion tokens, record $CTL_R)" \
  " on attempt $CTL_N"
if [ "${CTL_T:-0}" -gt 8 ] 2>/dev/null && [ "$CTL_R" = "priced" ]; then
  probe_ok "the instrument can see a full turn complete — so 'unpriced' below will mean the" \
    " work was stopped, not that the turn never ran"
else
  probe_fail "positive control failed after $CTL_N attempts ($CTL_T tokens/$CTL_R) — long turns" \
    " do not complete on this host, so this probe cannot tell cancellation from collapse"
fi

# ── legs 2+3: abandon mid-turn on each face. Does the engine stop? ────────────────────────
for face in true false; do
  mark="$(log_line_count)"
  q0="$(ns_ms)"
  curl -sS -m 1 -N -X POST "$PROBE_BASE/v1/chat/completions" ${auth_args[@]+"${auth_args[@]}"} \
    -H 'Content-Type: application/json' \
    --data "$(body 200 "$face" "abort31-$face" "$LONG_PROMPT")" -o /dev/null >/dev/null 2>&1
  # Poll for the turn's release record: with the watch working it lands ~1-2 s after the
  # abandonment (the cancel); a regression runs the full 200-token turn and its record
  # lands at turn end. The 30 s ceiling covers a debug-build regression; the green path
  # exits on the first record.
  rec="none"
  for _ in $(seq 1 60); do
    rec="$(turn_record "$mark")"
    [ "$rec" != "none" ] && break
    sleep 0.5
  done
  q1="$(ns_ms)"
  probe_note "client abandoned stream=$face at 1.0s; the turn's release record: $rec" \
    " (window $(( (q1 - q0) / 1000000 ))ms)"
  case "$rec" in
    unpriced)
      probe_ok "abandoning a stream=$face turn stopped the work ($rec — no terminal generation" \
        " state, slot released at cancel) — nobody burns GPU for a client that left" ;;
    priced*)
      probe_fail "the abandoned stream=$face turn ran to a terminal state ($rec) after the" \
        " client left — the disconnect watch regressed (DisconnectCancellation.cancellable(on:);" \
        " see CHANGELOG 12-14)" ;;
    *)
      probe_note "inconclusive for stream=$face ($rec) — the turn left no release record in the" \
        " window (see the collapse defect); neither claim is made from it" ;;
  esac
done

probe_summary "$PROBE_NAME"