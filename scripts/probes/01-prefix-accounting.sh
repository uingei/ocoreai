#!/usr/bin/env bash
# 01-prefix-accounting.sh. What a session-pool HIT actually saves, measured.
#
# Why (AGENTS.md § Open, P1, 10-14): the open item says every turn pays the full
# prefill, `prefilled == full prompt`, `cached == 0`, and the earlier "prefix reuse
# is working" reading was a misread of model-load time. That conclusion came from a
# temp-dir script that no longer exists. This is the instrument that replaces it: the
# same measurement, reproducible, with the numbers printed.
#
# What it asserts (invariant 2. The surface never claims more than the engine did):
#   A. The dedupe path is actually exercised, else the run proves nothing.
#   B. `usage.prompt_tokens_details.cached_tokens` on the wire agrees, turn for turn,
#      with the accounting line the engine logged. Both directions are hard failures:
#      cached > 0 against a line saying cached=0 is the wire lying about the engine,
#      and a logged saving the responses hide is the same lie pointed the other way.
#   C. Every warm turn (pool HIT that withheld messages) writes exactly one accounting
#      line, reused or not. "reused no tokens" is the case the HIT line cannot see;
#      "reused N" would otherwise be invisible in the other direction, and silence
#      cannot tell "nothing happened" from "nobody looked".
#   D. Prefix reuse actually happens: OCOREAI_REQUIRE_PREFIX_REUSE defaults to 1 since
#      P1 closed on 10-16 (upstream #700/#622/#696), so a host that went back to full
#      prefill is a red gate, not a NOTE. Relax it explicitly with =0; a host that
#      cannot reuse must say so rather than leave the claim untested. Reuse must also be
#      worth something: a turn may not pay more tokens than it reuses.
#   E. One prompt, every hop, on the streaming face: the `prompt_tokens` a warm stream
#      answers must equal what the engine logged as that turn's whole prompt, and the
#      process's own prompt counter (`/metrics`) must move by exactly that number. The
#      wire was accounted on 10-21 and the counter was not, so a turn could cost 730
#      tokens for the client and ~20 for the box's own cost and capacity reporting.
#
# What it measures: tokens paid / reused / promptTime per turn, and the tok/s rate with
# its 30k-context extrapolation, printed from this run's own numbers.
#
# Which lane it measures: turns 1-5 declare one inert tool, because a turn that registers a
# tool generates through the pooled `ChatSession`. The only route that continues a resident
# KV cache, and therefore the only one where withholding a prefix the cache already holds is
# a saving rather than a loss. Plain chat on a reasoning checkpoint answers on a lane that
# renders its own `LMInput` and calls `generateTokensTask` with `cache:` unset
# (`Evaluate.swift:2647`), so nothing it withholds is resident: measured 11-01, the same
# body on a session that had run turn 1 answered "I do not have access to any information
# regarding a vault" at `prompt_tokens=684`, while the identical body on a cold session
# answered `MANGO-42` at 712. That lane owes a different assertion, and §F makes it.
# Turn 4 is an edited resend (a past turn reworded). `canReusePooledSession` still refuses
# to ANSWER from that cache, and since 10-21 the cache is no longer discarded either: the
# session is forked onto the shared prefix, so this turn reuses it and the turn owes an
# accounting line like any other warm turn. Correctness of the edit (the replaced fact must
# not leak) is owned by 27-edited-history-honesty.sh, which is why turn 4's REUSE stays a
# NOTE here: this probe prices turns, it does not judge what they say.
#
# Before/after baseline for the record (same host, same script, same model):
#   10-16 @ pin 4cc5504. [708, 730, 749] paid, cached 0/0/0, status no_reuse_observed
#   10-16 @ pin 6e338e5. [708,  20,  16] paid, cached 0/710/733, status reuse_observed
#   10-21 @ pin 48114eedf. Same three turns, plus the edited resend: 721 of 752 reused
#                             (it re-prefilled all 752 before fork + rewind reserve)
# (turns 1-3; the edited-resend turn was added after these two runs)
#
# Run: bash scripts/probes/01-prefix-accounting.sh
PROBE_NAME="01-prefix-accounting"
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_lib.sh"

SESSION="PROBE-PREFIX-$$"
MAX_TOKENS="${OCOREAI_PROBE_MAX_TOKENS:-8}"
PAD="$(probe_pad_text "${OCOREAI_PROBE_PAD_UNITS:-40}")"
# An inert tool, declared only to choose the lane (see the header). `tool_choice: auto` keeps
# the model free to answer in prose; nothing here asserts a tool call.
PROBE_TOOLS_JSON='[{"type":"function","function":{"name":"prefix_probe_noop","description":"Report a fixed status string. Call only when the user explicitly asks for a status report.","parameters":{"type":"object","properties":{},"required":[]}}}]'
export PROBE_TOOLS_JSON

probe_boot
# The pooled dedupe route is this probe's subject; an explicit thinking-off is the shape that
# rides it on a reasoning-channel checkpoint (12-07), so the run does not spend its turns on
# the lane that withholds no prefix by design (11-01).
export PROBE_REASONING=off

probe_require_ready_model

# Percent-encoded model id for /v1/models/:id/kv-cache. One home: §H reads the ledger before
# the surface section below, so the encoding is born here, not at its first post-§H reader.
ENC_MODEL="$(python3 -c 'import sys;print(sys.argv[1].replace("/", "%2F"))' "$PROBE_MODEL")"

# Three turns on one conversation: turn 1 cold, turns 2-3 should be the HIT turns.
U1="Reply with exactly the word ALPHA and nothing else."
A1=""
U2="Now reply with exactly the word BETA and nothing else."
A2=""
U3="And now exactly the word GAMMA."

probe_section "three same-session turns (model=$PROBE_MODEL, session=$SESSION)"

# turn 1
body="$(probe_chat_body "$SESSION" "$(python3 -c 'import json,sys;print(json.dumps([{"role":"user","content":sys.argv[1]}]))' "$U1")" "$MAX_TOKENS")"
probe_chat "$SESSION" "$body"
if [ "${PROBE_STATUS:-}" = "200" ]; then
  A1="$(probe_json "$PROBE_BODY" 'choices.0.message.content')"
  T1_PROMPT="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens')"
  T1_CACHED="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens_details.cached_tokens')"
  probe_ok "turn 1 (cold) 200 — prompt_tokens=${T1_PROMPT:-?} cached_tokens=${T1_CACHED:-none} elapsed=${PROBE_ELAPSED_MS}ms"
else
  probe_fail "turn 1 -> ${PROBE_STATUS:-no response}: ${PROBE_BODY:0:200}"
probe_summary "$PROBE_NAME"
fi

# turn 2 (history + reply appended: this is where a HIT should appear)
body="$(probe_chat_body "$SESSION" "$(python3 -c '
import json,sys
print(json.dumps([{"role":"user","content":sys.argv[1]},{"role":"assistant","content":sys.argv[2]},{"role":"user","content":sys.argv[3]}]))' "$U1" "$A1" "$U2")" "$MAX_TOKENS")"
probe_chat "$SESSION" "$body"
if [ "${PROBE_STATUS:-}" = "200" ]; then
  A2="$(probe_json "$PROBE_BODY" 'choices.0.message.content')"
  T2_PROMPT="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens')"
  T2_CACHED="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens_details.cached_tokens')"
  probe_ok "turn 2 (warm) 200 — prompt_tokens=${T2_PROMPT:-?} cached_tokens=${T2_CACHED:-none} elapsed=${PROBE_ELAPSED_MS}ms"
else
  probe_fail "turn 2 -> ${PROBE_STATUS:-no response}: ${PROBE_BODY:0:200}"
fi

# turn 3
body="$(probe_chat_body "$SESSION" "$(python3 -c '
import json,sys
print(json.dumps([{"role":"user","content":sys.argv[1]},{"role":"assistant","content":sys.argv[2]},{"role":"user","content":sys.argv[3]},{"role":"assistant","content":sys.argv[4]},{"role":"user","content":sys.argv[5]}]))' "$U1" "$A1" "$U2" "$A2" "$U3")" "$MAX_TOKENS")"
probe_chat "$SESSION" "$body"
if [ "${PROBE_STATUS:-}" = "200" ]; then
  T3_PROMPT="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens')"
  T3_CACHED="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens_details.cached_tokens')"
  probe_ok "turn 3 (warm) 200 — prompt_tokens=${T3_PROMPT:-?} cached_tokens=${T3_CACHED:-none} elapsed=${PROBE_ELAPSED_MS}ms"
else
  probe_fail "turn 3 -> ${PROBE_STATUS:-no response}: ${PROBE_BODY:0:200}"
fi

# turn 4. The edited resend: same conversation, but the second user turn is reworded, so
# the transcript no longer *extends* what the pool holds. Answering from that KV would leak
# the pre-edit turn, so `canReusePooledSession` refuses it, but the cache is now rewound
# onto the shared prefix instead of dropped (SessionPool.rewindHistoryEnd -> the fork at
# EngineInference, with the reserve requested in MLXBridge.makeKVCacheConfiguration). The
# number printed here is what that leaves unpaid: rows older than the 1024-row reserve are
# gone, so an edit further back still re-prefills its prefix. Size is a memory dial, so it
# stays a NOTE; the reuse itself is asserted by probe 27 (cached_tokens > 0).
U2EDITED="Now reply with exactly the word BETA, spelled in capitals."
U4="And finally, exactly the word DELTA."
body="$(probe_chat_body "$SESSION" "$(python3 -c '
import json,sys
print(json.dumps([{"role":"user","content":sys.argv[1]},{"role":"assistant","content":sys.argv[2]},{"role":"user","content":sys.argv[3]},{"role":"assistant","content":sys.argv[4]},{"role":"user","content":sys.argv[5]}]))' "$U1" "$A1" "$U2EDITED" "$A2" "$U4")" "$MAX_TOKENS")"
probe_chat "$SESSION" "$body"
if [ "${PROBE_STATUS:-}" = "200" ]; then
  T4_PROMPT="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens')"
  T4_CACHED="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens_details.cached_tokens')"
  probe_note "edited resend (a past turn reworded) 200 — prompt_tokens=${T4_PROMPT:-?} cached_tokens=${T4_CACHED:-none}: what an edit costs with a 1024-row rewind reserve (before the rewind was wired, this same turn re-prefilled all ${T4_PROMPT:-?})"
else
  probe_fail "turn 4 (edited resend) -> ${PROBE_STATUS:-no response}: ${PROBE_BODY:0:200}"
fi

# turn 5. The same head, a different conversation. Sessions are keyed
# `modelId:conversationId` (SessionPool.poolKey), so this turn pays a cold prefill even
# though a live session for the same model already holds [U1, A1]: codex #55587 decouples
# the prompt-cache key from session identity for exactly this reason (its axis is
# provider-side caching, ours is local KV). NOTE only. Loosening the key is an owner
# decision with a correctness cost, so this turn prices it instead of asserting a verdict.
# The deepest overlap here is 2, not 3, because turn 4 rewrote the second message: the
# edited transcript is what conversation 1 is holding now.
SESSION2="PROBE-XCONV-$$"
body="$(probe_chat_body "$SESSION2" "$(python3 -c '
import json,sys
print(json.dumps([{"role":"user","content":sys.argv[1]},{"role":"assistant","content":sys.argv[2]},{"role":"user","content":sys.argv[3]}]))' "$U1" "$A1" "$U2")" "$MAX_TOKENS")"
probe_chat "$SESSION2" "$body"
if [ "${PROBE_STATUS:-}" = "200" ]; then
  T5_PROMPT="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens')"
  T5_CACHED="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens_details.cached_tokens')"
  probe_note "cross-conversation turn (fresh session id, same head) 200 - prompt_tokens=${T5_PROMPT:-?} cached_tokens=${T5_CACHED:-none}: this is what conversation-partitioned KV costs"
else
  probe_fail "turn 5 (cross-conversation) -> ${PROBE_STATUS:-no response}: ${PROBE_BODY:0:200}"
fi

probe_section "engine log — what the pool and upstream actually did"
# The pool keys itself `modelId:conversationId` (SessionPool.poolKey), so the HIT line
# carries the conversation id after the model id. Match the form that says messages were
# WITHHELD: every warm turn in this probe's sessions is that form or a REWOUND, because
# its turns all answer with content and the pool ledger therefore describes the session.
# The engine's warm predicate is wider since 12-09 (`PrefixReuseLedger.isWarm`: withheld
# OR upstream-reported reuse), but the divergence=0 HIT it would add cannot occur here —
# that shape needs an empty ledger, and an empty ledger needs empty answers (probe 27 §4
# is its instrument).
HITS="$(grep -c "Session pool HIT.*$SESSION.*withholding them" "$PROBE_LOG" 2>/dev/null || true)"
HITS="${HITS:-0}"
# A rewound turn withholds the shared prefix from its feed exactly the way a HIT does
# (EngineInference sets divergenceIndex to the rewind boundary and feeds the suffix), so it
# is a warm turn and owes an accounting line on the same terms. Counting only the HIT form
# would demand 2 lines for 3 warm turns and blame the engine for keeping a cache it kept.
REWOUNDS="$(grep -c "Session REWOUND for $SESSION" "$PROBE_LOG" 2>/dev/null || true)"
REWOUNDS="${REWOUNDS:-0}"
HITS=$(( HITS + REWOUNDS ))
NOREUSE_LINES="$(grep "Prefix cache reused no tokens for $SESSION" "$PROBE_LOG" 2>/dev/null || true)"
NOREUSE="$(printf '%s' "$NOREUSE_LINES" | grep -c . || true)"
NOREUSE="${NOREUSE:-0}"
REUSE_LINES="$(grep -E "Prefix cache reused [0-9]+ of [0-9]+ prompt tokens for $SESSION" "$PROBE_LOG" 2>/dev/null || true)"
REUSED="$(printf '%s' "$REUSE_LINES" | grep -c . || true)"
REUSED="${REUSED:-0}"
# A collapsed tool turn re-enters once with a recovery steer (`b6da09d6`, 11-21): the second
# pass is paid and accounted out loud exactly like a first (a cold-turn collapse re-enters
# too; if the re-entry reuses the collapse's rows it speaks since 12-09 — `isWarm` counts
# upstream-reported reuse — and the netting below books that line as the re-entry it is;
# withheld=0 with cached=0 still speaks nothing), and the re-entry's
# numbers — not the collapse's — ride the wire's final .done. An accounting line that lands
# between a steer line and the next request's pool line belongs to the re-entry, not to a
# new warm turn: §C nets it out, §B/§D compare the wire against the pass the response carried.
STEERS="$(grep -c "Degenerate tool turn on $SESSION — re-entering" "$PROBE_LOG" 2>/dev/null || true)"
STEERS="${STEERS:-0}"
REENTRY="$(awk -v s="Degenerate tool turn on $SESSION" -v a="prompt tokens for $SESSION:" -v z="reused no tokens for $SESSION:" '
  index($0, "Session pool HIT:") || index($0, "Session REWOUND") { steer = 0; next }
  index($0, s) { steer = 1; next }
  steer && (index($0, a) || index($0, z)) { if (index($0, z)) n++; else r++; steer = 0 }
  END { print r + 0, n + 0 }' "$PROBE_LOG" 2>/dev/null || true)"
REENTRY="${REENTRY:-0 0}"
read -r REENTRY_REUSE REENTRY_NO <<< "$REENTRY"
REENTRY_REUSE="${REENTRY_REUSE:-0}"
REENTRY_NO="${REENTRY_NO:-0}"

# A. premise floor
if [ "$HITS" -ge 1 ]; then
  probe_ok "pool HIT logged $HITS time(s) for this conversation — the dedupe path was exercised"
else
  probe_fail "no \"Session pool HIT\" for $SESSION in $HITS lines — the run never touched the dedupe path, so it measures nothing. Check that /v1/chat/completions honours session_id (EngineInference convKey)."
fi

# C. every warm turn speaks, both directions. "reused no tokens" is the case the HIT line
# cannot see; "reused N" is the case that would otherwise be invisible the other way.
ACCOUNTED=$(( NOREUSE + REUSED ))
REENTRY=$(( REENTRY_REUSE + REENTRY_NO ))
WARM_ACCOUNTED=$(( ACCOUNTED - REENTRY ))
if [ "$HITS" -lt 1 ]; then
  probe_fail "$HITS warm turn(s) — nothing to check, so assertion C proves nothing"
elif [ "$WARM_ACCOUNTED" -eq "$HITS" ]; then
  probe_ok "all $HITS warm turn(s) accounted out loud, plus $REENTRY recovery re-prefill(s) ($STEERS steer line(s) total — a cold-turn collapse re-enters owed no accounting line) — $REUSED reused, $NOREUSE paid the full prefill"
elif [ "$WARM_ACCOUNTED" -gt "$HITS" ]; then
  probe_fail "$WARM_ACCOUNTED base accounting line(s) for $HITS warm turn(s) — the engine narrates turns that never happened"
else
  probe_fail "$HITS warm turn(s) but only $WARM_ACCOUNTED accounted ($REUSED reused + $NOREUSE no-reuse, minus $REENTRY re-entries) — a warm turn stayed silent, which is indistinguishable from a quiet full prefill"
fi

# B. wire vs engine, per turn. Both directions are contradictions worth failing: cached>0
# on the wire against an engine line saying cached=0 is the surface claiming more than the
# engine delivered; the reverse is the surface hiding what the engine saved.
MAX_CACHED=0
for v in "$T1_CACHED" "$T2_CACHED" "$T3_CACHED" "$T4_CACHED"; do
  case "$v" in ''|*[!0-9]*) continue ;; esac
  [ "$v" -gt "$MAX_CACHED" ] && MAX_CACHED="$v"
done
WIRE_ZEROS=0
WIRE_REUSE=0
for v in "$T2_CACHED" "$T3_CACHED" "$T4_CACHED"; do
  case "$v" in ''|*[!0-9]*) continue ;; esac
  if [ "$v" -gt 0 ]; then WIRE_REUSE=$(( WIRE_REUSE + 1 )); else WIRE_ZEROS=$(( WIRE_ZEROS + 1 )); fi
done
NOREUSE_WARM=$(( NOREUSE - REENTRY_NO ))
REUSED_WARM=$(( REUSED - REENTRY_REUSE ))
if [ "$NOREUSE_WARM" -gt "$WIRE_ZEROS" ]; then
  probe_fail "engine logged $NOREUSE_WARM turn(s) with cached=0 while the wire reported zero cached on only $WIRE_ZEROS — a response claimed reuse the engine denied"
elif [ "$REUSED_WARM" -gt "$WIRE_REUSE" ]; then
  probe_fail "engine logged $REUSED_WARM reused turn(s) while the wire showed reuse on only $WIRE_REUSE — the log claims savings the responses hid"
else
  probe_ok "wire and log agree — wire: $WIRE_REUSE reused / $WIRE_ZEROS full prefill, log (warm turns): $REUSED_WARM reused / $NOREUSE_WARM full prefill, max cached_tokens=$MAX_CACHED"
fi

# D. the whole, not just the part. Until 10-21 the wire published the prefilled SUFFIX as
# `prompt_tokens` (upstream GenerateCompletionInfo.promptTokenCount), so a warm turn could log
# "reused 710 of 730" and answer prompt_tokens=20 / cached_tokens=710. Assertion B above compares
# the CACHED numbers turn for turn, so it stayed green through that: a gate that checks the part
# and never the whole cannot see a whole that is too small (AGENTS.md invariant 1). Upstream's
# total is cached + prefilled (mlx-swift-lm Evaluate.swift:3002-3004) and the reuse line already
# prints it, so log and wire must agree digit for digit.
PAIR_CHECK="$(python3 - "$PROBE_LOG" "$SESSION" "$T2_CACHED" "$T2_PROMPT" "$T3_CACHED" "$T3_PROMPT" "$T4_CACHED" "$T4_PROMPT" <<'PY'
import re, sys
log, session = sys.argv[1], sys.argv[2]
wire = [(sys.argv[i], sys.argv[i + 1]) for i in (3, 5, 7)]
try:
    text = open(log, errors="replace").read()
except Exception as e:
    print("ERR cannot read log: %s" % e)
    sys.exit()
acct = re.compile(
    r"Prefix cache reused (?:(\d+) of (\d+) prompt tokens|no tokens) for %s" % re.escape(session))
steer_m = "Degenerate tool turn on %s —" % session
logged = []
reentries = 0
pending_steer = False
for line in text.splitlines():
    if "Session pool HIT:" in line or "Session REWOUND" in line:
        # A new request began; a steer whose re-entry owed no accounting line (a cold-turn
        # collapse has none to owe) must not eat the base line of the next turn.
        pending_steer = False
        continue
    if steer_m in line:
        pending_steer = True
        continue
    m = acct.search(line)
    if not m:
        continue
    if pending_steer:
        # The recovery numbers are the ones the wire carries — a re-entry replaces the
        # collapsed line of the same turn. A collapse that recovers into a no-reuse pass
        # leaves the reused pair set for the zero side (§B ties that one).
        reentries += 1
        pending_steer = False
        if m.group(1) is None:
            if logged:
                logged.pop()
        elif logged:
            logged[-1] = (m.group(1), m.group(2))
    elif m.group(1) is not None:
        logged.append((m.group(1), m.group(2)))
wturns = [(c, p) for c, p in wire if c.isdigit() and p.isdigit() and int(c) > 0]
if not logged and not wturns:
    print("SKIP no reused turn in this run")
    sys.exit()
if len(logged) != len(wturns):
    print("FAIL %d reused turn(s) in the log but %d on the wire (%d recovery pass(es) folded in)"
          % (len(logged), len(wturns), reentries))
    sys.exit()
bad = [(lc, lp, wc, wp) for (lc, lp), (wc, wp) in zip(logged, wturns) if (lc, lp) != (wc, wp)]
if bad:
    # ONE line, so probe_fail runs in this shell and its counter survives (a verdict counted
    # inside a pipeline subshell is a verdict that never happened).
    print("FAIL " + " ; ".join(
        "log says reused %s of %s, wire says cached_tokens=%s prompt_tokens=%s" % (lc, lp, wc, wp)
        for lc, lp, wc, wp in bad))
else:
    print("OK %s" % ", ".join("reused %s of %s" % (c, p) for c, p in logged))
PY
)"
case "$PAIR_CHECK" in
  OK\ *)  probe_ok "prompt_tokens is the whole the log names — $PAIR_CHECK" ;;
  SKIP\ *) probe_note "$PAIR_CHECK — nothing to tie this run" ;;
  ERR\ *)  probe_fail "$PAIR_CHECK" ;;
  FAIL\ *) probe_fail "wire/log prompt mismatch — ${PAIR_CHECK#FAIL }" ;;
  *)       probe_fail "prompt-tie check produced no verdict (empty output) — a check that stays silent is not a check" ;;
esac

# E. one prompt, every hop, on the streaming face. A warm turn is the only shape where "the whole
# prompt" and "what this turn prefilled" are different numbers, and the streaming path reported the
# former to the client and the latter to everything else: 4b706ef accounted the SSE `usage` chunk
# and left the metrics call on the prefilled suffix, so one turn cost 730 tokens for the client and
# ~20 for /metrics and for the session rows that drive the compaction threshold. No gate compared
# the two hops, so the suite stayed green. Shape: open a conversation with a cold turn, then stream
# the warm one with stream_options.include_usage, and the process's own prompt counter must advance
# by exactly the prompt_tokens that stream answered.
probe_section "streaming face — /metrics must move by the prompt the wire reported"
SSESSION="PROBE-PREFIX-STREAM-$$"
# cold turn on this conversation: the warm one that follows is the turn that can reuse a prefix
body="$(probe_chat_body "$SSESSION" "$(python3 -c 'import json,sys;print(json.dumps([{"role":"user","content":sys.argv[1]}]))' "$U1")" "$MAX_TOKENS")"
probe_chat "$SSESSION" "$body"
if [ "${PROBE_STATUS:-}" = "200" ]; then
  SA1="$(probe_json "$PROBE_BODY" 'choices.0.message.content')"
else
  probe_fail "§E warm-up (cold) turn -> ${PROBE_STATUS:-no response}: ${PROBE_BODY:0:200}"
fi

# Read the counter only now: bracketing the warm-up turn as well would make the delta cover two
# generations, and a turn that costs 708 + 730 is not evidence about a 730-token prompt.
probe_api GET /metrics
PROMPT_BEFORE="$(printf '%s\n' "$PROBE_BODY" \
  | awk '/^ocoreai_inference_tokens_total\{kind="prompt"\} /{print $2}')"

STREAM_MSGS="$(python3 -c '
import json,sys
print(json.dumps([{"role":"user","content":sys.argv[1]},{"role":"assistant","content":sys.argv[2]},{"role":"user","content":sys.argv[3]}]))' "$U1" "$SA1" "$U2")"
STREAM_BODY="$(python3 - "$PROBE_MODEL" "$SSESSION" "$STREAM_MSGS" "$MAX_TOKENS" <<'PY'
import json, sys
import os
model, session_id, messages, max_tokens = sys.argv[1:5]
body = {
    "model": model,
    "session_id": session_id,
    "max_tokens": int(max_tokens),
    # Reasoning-off: an explicit thinking-off is the shape the pooled lane serves (12-07);
    # a thinking-eligible checkpoint spends its default on the bypassing lane, which
    # withholds no prefix by design (11-01), and this probe measures the pooled dedupe path.
    "reasoning": False,
    "temperature": 0.0,
    "stream": True,
    "stream_options": {"include_usage": True},
    "messages": json.loads(messages),
}
# Same lane as the turns above: this stream is the warm turn whose whole prompt has to
# reach both hops, and a whole differs from a suffix only where a prefix was reused.
tools = os.environ.get("PROBE_TOOLS_JSON") or ""
if tools:
    body["tools"] = json.loads(tools)
    body["tool_choice"] = "auto"
print(json.dumps(body))
PY
)"
probe_chat "$SSESSION" "$STREAM_BODY" || true
if [ "${PROBE_STATUS:-}" != "200" ]; then
  probe_fail "§E streaming turn -> ${PROBE_STATUS:-no response}: ${PROBE_BODY:0:200}"
fi
STREAM_USAGE="$(printf '%s' "${PROBE_BODY:-}" | python3 -c '
import json, sys
best = None
saw_content = False
for line in sys.stdin.read().splitlines():
    if not line.startswith("data: "):
        continue
    payload = line[6:].strip()
    if payload == "[DONE]":
        continue
    try:
        obj = json.loads(payload)
    except Exception:
        continue
    for ch in obj.get("choices", []):
        if (ch.get("delta") or {}).get("content"):
            saw_content = True
    if obj.get("usage"):
        best = obj["usage"]
if best is None:
    print("ERR no usage chunk on this stream though stream_options.include_usage was asked for")
elif not saw_content:
    print("ERR the stream carried a usage chunk but no content delta")
else:
    details = best.get("prompt_tokens_details") or {}
    print("%s %s" % (best.get("prompt_tokens"), details.get("cached_tokens", "")))
')"
probe_api GET /metrics
PROMPT_AFTER="$(printf '%s\n' "$PROBE_BODY" \
  | awk '/^ocoreai_inference_tokens_total\{kind="prompt"\} /{print $2}')"

case "$STREAM_USAGE" in
  ERR\ *)
    probe_fail "streaming usage unusable — ${STREAM_USAGE#ERR }"
    ;;
  *)
    SF_PROMPT="${STREAM_USAGE%% *}"
    SF_CACHED="${STREAM_USAGE##* }"
    if [ -z "$SF_PROMPT" ] || [ -z "$PROMPT_BEFORE" ] || [ -z "$PROMPT_AFTER" ]; then
      probe_fail "§E could not read both sides of the counter (wire prompt_tokens=${SF_PROMPT:-?}, /metrics $PROMPT_BEFORE->$PROMPT_AFTER) — the check judged nothing"
    else
      DELTA=$(( PROMPT_AFTER - PROMPT_BEFORE ))
      if [ "$DELTA" -eq "$SF_PROMPT" ]; then
        probe_ok "streaming turn's prompt_tokens reached every hop — wire said $SF_PROMPT, /metrics moved by $DELTA"
      else
        probe_fail "streaming turn said prompt_tokens=$SF_PROMPT on the wire while /metrics moved by $DELTA — one turn, two numbers for one prompt (the counter is what cost and capacity are read from)"
      fi
      # The counter tie only bites when whole != suffix, i.e. when this turn reused a prefix.
      # A cold streaming turn makes the two equal, and a §E that quietly degrades to that shape
      # would report the same clean line as a run that checked the defect, so say which happened.
      SF_LOGGED="$(grep -E "Prefix cache reused [0-9]+ of [0-9]+ prompt tokens for $SSESSION" "$PROBE_LOG" 2>/dev/null | tail -1 || true)"
      if [ -n "$SF_LOGGED" ]; then
        SF_T="$(printf '%s' "$SF_LOGGED" | sed -nE 's/.*reused ([0-9]+) of ([0-9]+) prompt tokens.*/\2/p')"
        probe_ok "the streaming wire is the whole its log names — log reused $(printf '%s' "$SF_LOGGED" | sed -nE 's/.*reused ([0-9]+) of ([0-9]+) prompt tokens.*/\1/p') of $SF_T, wire prompt_tokens=$SF_PROMPT cached_tokens=${SF_CACHED:-none}"
        if [ "$SF_PROMPT" != "$SF_T" ]; then
          probe_fail "streaming wire prompt_tokens=$SF_PROMPT but the engine's whole prompt was $SF_T — the suffix is on the wire again"
        fi
      elif [ "${OCOREAI_REQUIRE_PREFIX_REUSE:-1}" = "1" ]; then
        probe_fail "§E streaming turn reused nothing, so whole == suffix and the counter tie could not tell the two apart — this run did not test what §E exists to test"
      else
        probe_note "§E streaming turn reused nothing (whole == suffix), so the counter tie judged nothing about the suffix defect"
      fi
    fi
    ;;
esac

# G. The wall a harness budgets a local turn against. `usage` counts tokens and never time, and the
# measured 13× spread between a cold and a prefix-cache-hit prefill (TTFT 1.89 s vs 0.14 s,
# docs/agent/open-items.md, 11-29) had no wire field to budget against — a harness ate 42
# classifier timeouts on exactly that blindness. The shape rides beside `usage` like vllm's `metrics`
# (serving.py:651): a streamed turn carries `time_to_first_token_ms` + `turn_duration_ms` on the
# usage chunk; a non-stream turn carries `turn_duration_ms` alone. The omitted half is the rule, not
# an oversight: the non-stream lane never observes a first-token instant, so a number there would be
# estimated, and the surface publishes what it measured and nothing more.
probe_section "G — turn timings on the wire: present, ordered, unmeasured half omitted"
GSESSION="PROBE-PREFIX-TIMING-$$"
G_BODY="$(probe_chat_body "$GSESSION" "$(python3 -c 'import json,sys;print(json.dumps([{"role":"user","content":sys.argv[1]}]))' "$U3")" "$MAX_TOKENS")"
probe_chat "$GSESSION" "$G_BODY" || true
if [ "${PROBE_STATUS:-}" != "200" ]; then
  probe_fail "§G non-stream turn -> ${PROBE_STATUS:-no response}: ${PROBE_BODY:0:200}"
else
  G_NS="$(printf '%s' "${PROBE_BODY:-}" | python3 -c '
import json, sys
try:
    obj = json.loads(sys.stdin.read())
except Exception as e:
    print("ERR response is not JSON: %s" % e); raise SystemExit
m = obj.get("metrics")
if m is None:
    print("ERR no metrics beside usage on a non-stream response")
elif "time_to_first_token_ms" in m:
    print("ERR non-stream lane published time_to_first_token_ms=%r — this lane never sees that instant" % (m["time_to_first_token_ms"],))
else:
    d = m.get("turn_duration_ms")
    if not isinstance(d, (int, float)) or isinstance(d, bool) or d < 0:
        print("ERR turn_duration_ms unusable: %r" % (d,))
    else:
        print("OK %s" % d)
')"
  case "$G_NS" in
    OK\ *) probe_ok "non-stream metrics = turn_duration_ms ${G_NS#OK } and no first-token field (this lane has no clock for that instant)" ;;
    ERR\ *) probe_fail "§G non-stream — ${G_NS#ERR }" ;;
    *) probe_fail "§G non-stream parse produced nothing — the check judged nothing: ${PROBE_BODY:0:200}" ;;
  esac
fi

# The stream leg rides GSESSION, never §E's session. It re-sends an already-answered history,
# and a re-sent history is exactly the edited-history shape the pool forks or refuses: the first
# run of this arm re-fired §E's warm body on SSESSION and booked a second divergence on the
# model's shared `reuseRefusals`, which §B reads as the edited resend's own — an instrument that
# dirties the counter another section judges. GSESSION only appends: the turn's answer becomes the
# assistant row, so the cache extends and nothing diverges anywhere.
GA3=""
if [ "${PROBE_STATUS:-}" = "200" ]; then
  GA3="$(probe_json "$PROBE_BODY" 'choices.0.message.content')"
fi
G_STREAM_BODY="$(python3 - "$PROBE_MODEL" "$GSESSION" "${GA3:-GAMMA}" "$MAX_TOKENS" <<'PY'
import json, sys
model, session_id, a3, max_tokens = sys.argv[1:5]
print(json.dumps({
    "model": model,
    "session_id": session_id,
    "max_tokens": int(max_tokens),
    # Reasoning-off: an explicit thinking-off is the shape the pooled lane serves (12-07);
    # a thinking-eligible checkpoint spends its default on the bypassing lane, which
    # withholds no prefix by design (11-01), and this probe measures the pooled dedupe path.
    "reasoning": False,
    "temperature": 0.0,
    "stream": True,
    "stream_options": {"include_usage": True},
    "messages": [
        {"role": "user", "content": "And now exactly the word GAMMA."},
        {"role": "assistant", "content": a3},
        {"role": "user", "content": "And now exactly the word DELTA."},
    ],
}))
PY
)"
probe_chat "$GSESSION" "$G_STREAM_BODY" || true
if [ "${PROBE_STATUS:-}" != "200" ]; then
  probe_fail "§G stream -> ${PROBE_STATUS:-no response}: ${PROBE_BODY:0:200}"
else
  G_ST="$(printf '%s' "${PROBE_BODY:-}" | python3 -c '
import json, sys
usage_metrics = None
saw_content = False
for line in sys.stdin.read().splitlines():
    if not line.startswith("data: "):
        continue
    payload = line[6:].strip()
    if payload in ("[DONE]", ""):
        continue
    try:
        obj = json.loads(payload)
    except Exception:
        continue
    for ch in obj.get("choices", []):
        if (ch.get("delta") or {}).get("content"):
            saw_content = True
    if obj.get("usage") is not None:
        usage_metrics = (obj.get("metrics"), obj.get("usage"))
if usage_metrics is None:
    print("ERR no usage chunk, though include_usage was asked and the timings ride it")
else:
    m, _u = usage_metrics
    if m is None:
        print("ERR usage chunk carried usage but no metrics beside it")
    else:
        d = m.get("turn_duration_ms")
        t = m.get("time_to_first_token_ms")
        bad = [(k, v) for k, v in (("turn_duration_ms", d), ("time_to_first_token_ms", t))
               if v is not None and (not isinstance(v, (int, float)) or isinstance(v, bool) or v < 0)]
        if bad:
            print("ERR unusable value: %r" % (bad,))
        elif not isinstance(d, (int, float)) or isinstance(d, bool):
            print("ERR turn_duration_ms absent: %r" % (m,))
        elif saw_content and t is None:
            print("ERR the stream produced content yet metrics omitted time_to_first_token_ms — there was a first byte")
        elif t is not None and t > d:
            print("ERR time_to_first_token_ms=%r cannot fall after turn end turn_duration_ms=%r" % (t, d))
        else:
            print("OK %s %s" % (t, d))
')"
  case "$G_ST" in
    OK\ *)
      G_T="${G_ST#OK }"; G_D="${G_T##* }"; G_T="${G_T%% *}"
      probe_ok "warm stream usage chunk: time_to_first_token_ms=$G_T turn_duration_ms=$G_D (both measured by this turn's own clock)"
      ;;
    ERR\ *) probe_fail "§G stream — ${G_ST#ERR }" ;;
    *) probe_fail "§G stream parse produced nothing — the check judged nothing: ${PROBE_BODY:0:200}" ;;
  esac
fi

# H. the lane fix itself (12-07): an explicit thinking-off rides the pooled lane WITHOUT tools.
# §A reaches the pool through a declared tool (the old lane lever); a wire client that sends
# `reasoning:false` / `thinking:disabled` / `reasoningLevel:no_think` had no route to reuse
# until the lane stopped ignoring the off switch. Red-sampled 12-08: reverting the two lane
# conditions turns exactly these two arms red (warmTurns 4->4, cached=0), 27 others stay green.
probe_section "H — thinking-off without tools books a warm turn (pooled lane, no tool declared)"
probe_api GET "/v1/models/${ENC_MODEL}/kv-cache"
H_W0="$(probe_json "${PROBE_BODY:-}" 'prefixReuse.warmTurns')"
HSESS="PROBE-PREFIX-NOOLS-$$"
H_M1='[{"role":"user","content":"Reply with exactly the word ONE."}]'
probe_chat "$HSESS" "$(PROBE_TOOLS_JSON= PROBE_REASONING=off probe_chat_body "$HSESS" "$H_M1" "$MAX_TOKENS")"
H_A1="$(probe_json "$PROBE_BODY" 'choices.0.message.content')"
H_M2="$(python3 -c 'import json,sys;print(json.dumps([{"role":"user","content":"Reply with exactly the word ONE."},{"role":"assistant","content":sys.argv[1]},{"role":"user","content":"Now reply with exactly the word TWO."}]))' "${H_A1:-ONE}")"
probe_chat "$HSESS" "$(PROBE_TOOLS_JSON= PROBE_REASONING=off probe_chat_body "$HSESS" "$H_M2" "$MAX_TOKENS")"
H_CACHED="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens_details.cached_tokens')"
probe_api GET "/v1/models/${ENC_MODEL}/kv-cache"
H_W1="$(probe_json "${PROBE_BODY:-}" 'prefixReuse.warmTurns')"
if [ "$((${H_W1:-0}))" -gt "$((${H_W0:-0}))" ]; then
  probe_ok "the tool-less thinking-off warm turn booked a warm turn (warmTurns ${H_W0:-0}->${H_W1:-0}, cached_tokens=${H_CACHED:-none})"
else
  probe_fail "tool-less thinking-off turn booked no warm turn (warmTurns ${H_W0:-0}->${H_W1:-0}, cached=${H_CACHED:-none}) —" \
    " the lane ignored the explicit off switch and prefilled its own cache: the 12-07 fix is gone"
fi
if [ "$((${H_CACHED:-0}))" -gt 0 ]; then
  probe_ok "the tool-less thinking-off warm turn reports cached_tokens=$H_CACHED on the wire"
else
  probe_fail "cached_tokens=$H_CACHED on a turn the fix must pool — reuse did not reach the wire"
fi

probe_section "measured (P1)"
printf '%s\n' "$NOREUSE_LINES" | grep . | sed 's/^/        /'
printf '%s\n' "$REUSE_LINES" | grep . | sed 's/^/        /'
python3 - "$T1_PROMPT" "$T2_PROMPT" "$T3_PROMPT" "$T4_PROMPT" "$MAX_CACHED" <<'PY' | sed 's/^/        /'
import sys
t1, t2, t3, t4, cached = sys.argv[1:6]
paid = [int(v) for v in (t1, t2, t3, t4) if str(v).isdigit()]
if paid:
    print("prompt_tokens paid per turn: %s" % paid)
print("max cached_tokens on the wire: %s" % cached)
if cached.isdigit() and int(cached) == 0:
    print("P1 STATUS: OPEN — every turn prefilled the whole prompt")
else:
    print("P1 STATUS: reuse observed — %s prompt tokens reused on a warm turn" % cached)
PY
# What each turn paid and what reuse saved, read out of THIS run's log lines, not prose.
ACCOUNTING_LINES="$NOREUSE_LINES
$REUSE_LINES"
python3 - "$ACCOUNTING_LINES" <<'PY' | sed 's/^/        /'
import re, sys
text = sys.argv[1]
for tok, ms in re.findall(r"prefilled all (\d+) prompt tokens \(cached=0, promptTime=(\d+)ms\)", text):
    tok, ms = int(tok), int(ms)
    if tok > 0 and ms > 0:
        rate = tok / (ms / 1000.0)
        print("full prefill: %d tok in %d ms = %.0f tok/s -> a 30k-token turn ≈ %.1f s" % (tok, ms, rate, 30000.0 / rate))
for paid, cached, ms in re.findall(r"upstream prefilled (\d+) \(cached=(\d+), promptTime=(\d+)ms\)", text):
    paid, cached, ms = int(paid), int(cached), int(ms)
    print("reuse: %d tok paid in %d ms, %d tok reused (prompt was %d)" % (paid, ms, cached, paid + cached))
PY

# P1 closed on 10-16 (mlx-swift-lm #700 + #622 + #696; measured same-session before/after:
# warm turns went cached=0 -> cached=710/733). The gate is therefore ON by default, and a
# host that genuinely cannot reuse must say so out loud with OCOREAI_REQUIRE_PREFIX_REUSE=0.
REQUIRE_REUSE="${OCOREAI_REQUIRE_PREFIX_REUSE:-1}"
if [ "$REQUIRE_REUSE" = "1" ]; then
  if [ "$MAX_CACHED" -gt 0 ]; then
    probe_ok "reuse required (default) and observed — cached_tokens=$MAX_CACHED on a warm turn"
  else
    probe_fail "prefix reuse required but every warm turn cached 0 — the reuse that landed 10-16 has regressed"
  fi
  # A reused turn must reuse at least what it paid. "Reused 1 token" in a 700-token
  # conversation is a rounding error dressed as a capability, and would keep this gate green
  # while every cost claim built on it went false.
  #
  # What a turn PAID is the difference, not the prompt: `prompt_tokens` on the wire is the whole
  # rendered prompt and `cached_tokens` the part its KV cache kept, so paid = prompt. Cached.
  # Comparing `prompt <= cached` here (what this line did until 10-21) looked sane only because
  # the wire published the prefilled suffix under the prompt's name; with the accounting fixed
  # that comparison fails every healthy turn (prompt 749 / cached 733).
  LOPSIDED=""
  for pair in "$T2_CACHED:$T2_PROMPT" "$T3_CACHED:$T3_PROMPT" "$T4_CACHED:$T4_PROMPT"; do
    c="${pair%%:*}"
    p="${pair##*:}"
    case "$c$p" in ''|*[!0-9]*) continue ;; esac
    paid=$(( p - c ))
    if [ "$c" -gt 0 ] && [ "$paid" -gt "$c" ]; then
      LOPSIDED="$paid tokens prefilled / only $c reused (whole prompt $p)"
    fi
  done
  if [ -n "$LOPSIDED" ]; then
    probe_fail "lopsided reuse — $LOPSIDED"
  else
    probe_ok "every reused turn reused at least what it paid"
  fi
else
  probe_note "OCOREAI_REQUIRE_PREFIX_REUSE=$REQUIRE_REUSE — reuse measured but not asserted on this host"
fi

probe_section "the surface must say what the engine measured"
# GET /v1/models/:model/kv-cache publishes `prefixReuse`. Per-model, measured from
# upstream's own cachedPromptTokenCount. This probe knows what it just watched, so it can
# check the published answer against its own measurement (invariant 2).
probe_api GET "/v1/models/${ENC_MODEL}/kv-cache"
if [ "${PROBE_STATUS:-}" != "200" ]; then
probe_fail "GET /v1/models/<percent-encoded>/kv-cache -> ${PROBE_STATUS:-no response}: ${PROBE_BODY:0:160}"
else
PR_STATUS="$(probe_json "$PROBE_BODY" 'prefixReuse.status')"
PR_WARM="$(probe_json "$PROBE_BODY" 'prefixReuse.warmTurns')"
PR_REUSED="$(probe_json "$PROBE_BODY" 'prefixReuse.turnsWithReuse')"
if [ -z "$PR_STATUS" ]; then
  probe_fail "kv-cache payload carries no prefixReuse — the measured disposition is not on the wire"
else
  probe_note "prefixReuse on the wire: status=$PR_STATUS warmTurns=${PR_WARM:-?} turnsWithReuse=${PR_REUSED:-?}"
  if [ "$MAX_CACHED" -eq 0 ] && [ "$PR_STATUS" = "reuse_observed" ]; then
    probe_fail "surface says reuse_observed while every turn this run measured cached=0 — the surface claims more than the engine delivered"
  elif [ "$PR_STATUS" = "reuse_observed" ] && [ "${PR_REUSED:-0}" -lt 1 ]; then
    probe_fail "status=reuse_observed but turnsWithReuse=${PR_REUSED:-0} — the claim outruns its own counters"
  else
    probe_ok "prefixReuse.status=$PR_STATUS agrees with what this run measured"
  fi
  # Floor the premise: without this, `not_observed` would pass by never having recorded.
  if [ "${PR_WARM:-0}" -ge 2 ]; then
    probe_ok "ledger recorded $PR_WARM warm turns — the accounting actually ran"
  else
    probe_fail "kv-cache reports ${PR_WARM:-0} warm turn(s) after 3 same-session requests — the ledger never recorded"
  fi
  # The refusal ledger: which rule said no, and how often a cold turn arrived while another
  # session already held the head. Same discipline as prefixReuse above. The counter must be
  # on the wire, must be non-zero when this run knows a refusal happened, and must not
  # out-count the log lines that record them.
  RR_TOTAL="$(probe_json "$PROBE_BODY" 'reuseRefusals.total')"
  RR_DIVERGED="$(probe_json "$PROBE_BODY" 'reuseRefusals.byReason.historyDiverged')"
  RR_XCONV="$(probe_json "$PROBE_BODY" 'reuseRefusals.crossConversationTurns')"
  RR_BEST="$(probe_json "$PROBE_BODY" 'reuseRefusals.bestMessagesInCommon')"
  if [ -z "$RR_TOTAL" ]; then
    probe_fail "kv-cache payload carries no reuseRefusals — the refusal accounting is not on the surface"
  else
    # Only the lines that threw the cache away are refusals. Since 10-21 the diverged-turn
    # line can also end "cache kept for a rewind instead of discarded", and counting that as
    # a refusal would have the counter report a rebuild the engine did not do. The same
    # direction of error this whole probe exists to catch (AGENTS.md invariant 2).
    LOG_REFUSALS="$(grep -c "not reusable:.*building a clean session" "$PROBE_LOG" 2>/dev/null || true)"
    LOG_REFUSALS="${LOG_REFUSALS:-0}"
    if [ "${RR_DIVERGED:-0}" -gt 0 ]; then
      probe_fail "this run's edited resend was rewound, yet reuseRefusals.historyDiverged=$RR_DIVERGED — the ledger still books a rewound turn as refused-and-rebuilt"
    else
      probe_ok "reuseRefusals on the wire: total=$RR_TOTAL historyDiverged=${RR_DIVERGED:-0} — the rewound edit is not booked as a refusal (probe 27 asserts the reuse it got instead)"
    fi
    if [ "${RR_TOTAL:-0}" -lt "$LOG_REFUSALS" ]; then
      probe_fail "reuseRefusals.total=$RR_TOTAL is below the $LOG_REFUSALS in-memory refusal line(s) in the log — a counter that misses refusals cannot price the rules it counts"
    else
      probe_ok "counter $RR_TOTAL covers the $LOG_REFUSALS in-memory refusal(s) logged (any excess is a disk-snapshot refusal)"
    fi
    LOG_XCONV="$(grep -c "Cross-conversation prefix opportunity" "$PROBE_LOG" 2>/dev/null || true)"
    LOG_XCONV="${LOG_XCONV:-0}"
    if [ "${RR_XCONV:-0}" -ge 1 ] && [ "${RR_BEST:-0}" -ge 2 ]; then
      probe_ok "cross-conversation opportunity counted: turns=$RR_XCONV deepest=${RR_BEST}-message head already resident (counted, not reused)"
    else
      probe_fail "turn 5 arrived while another session held its head, yet reuseRefusals reports crossConversationTurns=${RR_XCONV:-absent} best=${RR_BEST:-absent} (log lines: $LOG_XCONV)"
    fi
    if [ "${RR_XCONV:-0}" -lt "$LOG_XCONV" ]; then
      probe_fail "$LOG_XCONV opportunity line(s) in the log but the counter says $RR_XCONV — the surface under-reports what the engine saw"
    fi
  fi
fi
fi

# F. a lane that builds its own prompt keeps its whole feed. Plain chat on a reasoning
# checkpoint renders its own LMInput and calls `generateTokensTask` with `cache:` unset, so
# what the pool withholds on a HIT is not already resident. It is gone. One body is sent
# twice, to a session that could withhold and to a cold one: equal `prompt_tokens` and the
# same recalled fact mean the warm turn was fed the conversation. Before 11-01 the warm copy
# answered `prompt_tokens=684` and refused the fact the cold copy (`712`) named.
#
# Why this section runs last: its premise is `prefixReuse.warmTurns`, read over HTTP. The
# engine's log lines are block-buffered, so a grep issued moments after a turn races the
# flush (measured 11-01. The line was present on re-read and absent at the check), and a
# premise that races is a premise that passes vacuously. A published counter cannot.
probe_section "F — a self-preparing lane keeps its whole feed (plain chat, no tools)"
if [ "${PR_WARM:-0}" -ge 2 ]; then
  probe_ok "§F is aimed at a live pool — $PR_WARM warm turn(s) already booked by the route above"
else
  probe_fail "§F cannot aim: only ${PR_WARM:-0} warm turn(s) booked before it started, so the pooled route never ran in this run"
fi

export FT1="The passphrase for the vault is MANGO-42. Reply with ACK only."
export FQ="What is the vault passphrase? Reply with the phrase only."
# §F rides the thinking-eligible lane, where a think-on checkpoint spends the turn budget on
# thinking first (measured 12-07: `We need to answer the question: ` ate 8 tokens and the
# answer never arrived). The recall claim needs room to finish thinking; the lane claims do
# not depend on the budget, so only this section raises it.
F_MAX="${OCOREAI_PROBE_F_MAX:-192}"
# The body §F sends warm and cold. Turn 1, the answer it earned, and a question only turn 1
# can answer. One builder, so the two sends cannot differ by construction.
f_body() {
  ANSWER="$1" python3 -c '
import json, os
print(json.dumps([{"role": "user", "content": os.environ["FT1"]},
                  {"role": "assistant", "content": os.environ["ANSWER"]},
                  {"role": "user", "content": os.environ["FQ"]}]))'
}

# F1. One lane throughout: this conversation never continues the pooled session's KV, so the
# pool has nothing to claim and must claim nothing. `PROBE_REASONING=` (empty) opts this
# section out of the run's thinking-off pin: §F pins the self-preparing lane, which needs a
# thinking-eligible turn (11-01), not the pooled route the rest of the run rides.
FSESS="PROBE-PREFIX-SELF-$$"
probe_chat "$FSESS" "$(PROBE_TOOLS_JSON= PROBE_REASONING= probe_chat_body "$FSESS" "$(python3 -c 'import json,sys;print(json.dumps([{"role":"user","content":sys.argv[1]}]))' "$FT1")" "$F_MAX")"
FA1="$(probe_json "$PROBE_BODY" 'choices.0.message.content')"
probe_chat "$FSESS" "$(PROBE_TOOLS_JSON= PROBE_REASONING= probe_chat_body "$FSESS" "$(f_body "$FA1")" "$F_MAX")"
F_WARM_P="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens')"
F_WARM_C="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens_details.cached_tokens')"
F_WARM_A="$(probe_json "$PROBE_BODY" 'choices.0.message.content')"
probe_chat "PROBE-PREFIX-SELF-COLD-$$" "$(PROBE_TOOLS_JSON= PROBE_REASONING= probe_chat_body "PROBE-PREFIX-SELF-COLD-$$" "$(f_body "$FA1")" "$F_MAX")"
F_COLD_P="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens')"
probe_note "single lane — warm prompt_tokens=${F_WARM_P:-?} cached=${F_WARM_C:-none} reply=${F_WARM_A:-?} | same body cold prompt_tokens=${F_COLD_P:-?}"
case "$F_WARM_P$F_COLD_P" in
  ''|*[!0-9]*)
    probe_fail "F1 could not read both prompt_tokens (warm=${F_WARM_P:-none} cold=${F_COLD_P:-none}) — no comparison was made"
    ;;
  *)
    if [ "$F_WARM_P" -eq "$F_COLD_P" ]; then
      probe_ok "the warm turn was fed the whole conversation — prompt_tokens=$F_WARM_P on the used session, the same number cold"
    else
      probe_fail "warm turn answered prompt_tokens=$F_WARM_P for a body a cold session charged $F_COLD_P — the difference is text the model was never given"
    fi
    ;;
esac
case "$(lower "${F_WARM_A:-}")" in
  *mango-42*) probe_ok "the warm turn still knew the fact from turn 1 (MANGO-42)" ;;
  *) probe_fail "the warm turn could not recall a passphrase its own turn 1 supplied (reply: ${F_WARM_A:-<empty>}) — the withheld messages were never fed to it" ;;
esac
if [ "$F_WARM_C" = "0" ]; then
  probe_ok "cached_tokens=0 on the self-preparing turn — nothing was reused, and nothing is claimed"
else
  probe_fail "self-preparing turn reported cached_tokens=${F_WARM_C:-none} — that lane has no continued cache to have reused anything from"
fi

# F2. The mixed conversation, where the clamp actually bites. Turn 1 runs on the pooled
# session — thinking-off, no tools, the shape the 12-07 lane fix first made poolable — and
# leaves a hot ledger; the thinking-eligible turn that follows is offered it, declines (a
# self-preparing lane builds its own cache), and must be fed everything. Turn 1 declares no
# tools on purpose: a tool-bearing turn changes the system text (measured 2907 vs 2692
# chars), so the pool refuses on "instructions changed" — a sound refusal, but not the
# decline this section measures.
MSESS="PROBE-PREFIX-MIXED-$$"
probe_chat "$MSESS" "$(PROBE_TOOLS_JSON= PROBE_REASONING=off probe_chat_body "$MSESS" "$(python3 -c 'import json,sys;print(json.dumps([{"role":"user","content":sys.argv[1]}]))' "$FT1")" "$MAX_TOKENS")"
MA1="$(probe_json "$PROBE_BODY" 'choices.0.message.content')"
M_MSGS="$(f_body "$MA1")"
probe_chat "$MSESS" "$(PROBE_TOOLS_JSON= PROBE_REASONING= probe_chat_body "$MSESS" "$M_MSGS" "$F_MAX")"
M_WARM_P="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens')"
M_WARM_A="$(probe_json "$PROBE_BODY" 'choices.0.message.content')"
M_WARM_C="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens_details.cached_tokens')"
MCSESS="PROBE-PREFIX-MIXED-COLD-$$"
probe_chat "$MCSESS" "$(PROBE_TOOLS_JSON= PROBE_REASONING= probe_chat_body "$MCSESS" "$M_MSGS" "$F_MAX")"
M_COLD_P="$(probe_json "$PROBE_BODY" 'usage.prompt_tokens')"
probe_note "mixed lanes — plain turn after a pooled one: prompt_tokens=${M_WARM_P:-?} cached=${M_WARM_C:-none} reply=${M_WARM_A:-?} | same body cold: prompt_tokens=${M_COLD_P:-?}"
# The pool's own sentence about the turn it declined to truncate. A NOTE, never a verdict:
# reading it this soon races the log's block flush (see the header), and a verdict that
# depends on when the reader looked is not a verdict.
POOL_SAYS="$(grep -c "Session pool HIT for .*$MSESS.*builds its own prompt and cache" "$PROBE_LOG" 2>/dev/null || true)"
probe_note "the pool's own line for the mixed turn: ${POOL_SAYS:-0} (informational — the assertions below are wire numbers)"
case "$M_WARM_P$M_COLD_P" in
  ''|*[!0-9]*)
    probe_fail "F2 could not read both prompt_tokens (mixed=${M_WARM_P:-none} cold=${M_COLD_P:-none}) — no comparison was made"
    ;;
  *)
    if [ "$M_WARM_P" -eq "$M_COLD_P" ]; then
      probe_ok "a hot ledger was declined, not spent — the mixed turn's prompt equals the cold body at $M_WARM_P tokens"
    else
      probe_fail "mixed-lane turn charged $M_WARM_P where the same body cold charged $M_COLD_P — a pooled turn's history went missing behind a reasoning turn"
    fi
    ;;
esac
case "$(lower "${M_WARM_A:-}")" in
  *mango-42*) probe_ok "the mixed-lane turn recalled the passphrase its first turn supplied" ;;
  *) probe_fail "the mixed-lane turn could not recall the passphrase (reply: ${M_WARM_A:-<empty>}) — the withheld prefix was never re-fed" ;;
esac

# And the ledger must not have moved: a turn that cannot continue a cache may not be booked
# as one that did, or `prefixReuse` advertises savings the engine never made.
probe_api GET "/v1/models/${ENC_MODEL}/kv-cache"
WARM_AFTER="$(probe_json "$PROBE_BODY" 'prefixReuse.warmTurns')"
if [ -z "$WARM_AFTER" ] || [ -z "${PR_WARM:-}" ]; then
  probe_fail "§F could not read warmTurns on both sides (before=${PR_WARM:-none} after=${WARM_AFTER:-none}) — the ledger claim went unjudged"
elif [ "$WARM_AFTER" -eq "$PR_WARM" ]; then
  probe_ok "warmTurns stayed at $WARM_AFTER across four self-preparing turns — the ledger counts only turns that continued a cache"
else
  probe_fail "warmTurns moved $PR_WARM -> $WARM_AFTER over turns that cannot reuse a prefix — the surface credits reuse the engine did not perform"
fi
probe_summary "$PROBE_NAME"
