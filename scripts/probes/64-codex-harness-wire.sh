#!/usr/bin/env bash
# 64-codex-harness-wire.sh. Does codex-class harness ACTUALLY reach the built /v1/responses face?
#
# ### Why this file exists
# `docs/agent/open-items.md` (the Codex row) carries the 11-28 measurement verbatim: `codex-cli 0.162.1`
# against this server sent **no turn at all** — five `Reconnecting... n/5` lines, then
# `ERROR: unexpected status 404 Not Found: Route POST /v1/responses does not exist`, exit 1. The face
# has since been built (kernel 1e3ac914, stream emitter 12-01) and probe 63 certifies the contract
# itself, but "codex can now reach us" is still inference from the contract — until this file says a
# real `codex-cli` completed a turn against a live server, that row stays open. This is the 11-28
# experiment re-run with house wiring, and its §3 arm is the exact 11-28 shape as a tripwire: a
# `404`/`unexpected status`/`Reconnecting` storm in codex's own words goes red with those words quoted.
#
# ### What makes it a proof, not a demo (probe 53's rules, applied to this face)
# Cloud severed before the harness starts (`env -u` every credential codex could spend on a fallback,
# and `--config` points `model_providers` at the served port with `wire_api = "responses"` — the only
# case codex's `WireApi` has, `~/references/codex/codex-rs/model-provider-info/src/lib.rs:120-124`).
# `CODEX_HOME` is a scratch dir, so the operator's own `~/.codex` is never read or written. Wire truth
# is the server's own log: the line must be `Assembled prompt [responses]` — that the turn reached the
# engine through *this* face, not the other two.
#
# ### The claim it makes, and the claim it deliberately does not
# Hard (§3): the harness reached the face — the engine assembled at least one prompt on the
# `[responses]` face, codex exited 0, and its own words contain no status-error storm. That is the
# open-item's exact欠账. §4 measures the stronger thing (full tool round-trip: harness ran a command,
# posted the result back as a `function_call_output`, deliverable on disk) and reports it with its
# numbers — task success at k=1 is checkpoint quality, not wire contract, and the house does not
# raise a permanently red gate on a 1.7B's day (probe README rule 6). It also floors its own premise:
# a codex that ran zero turns makes §4 a failure of §3's premise, not a §4 pass.
#
# ### Premises (each a red with a remedy, never a skip)
# A `codex` CLI on PATH (or `$OCOREAI_PROBE64_BIN`) — an absent subject is probe 41's absent DMG:
# a green that never had one proves nothing (§2 fails with the remedy). A booted server with a ready
# chat checkpoint (§2; `OCOREAI_PROBE_MODEL` pins, like probe 53).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_lib.sh
source "$HERE/_lib.sh"
PROBE_NAME="codex-harness-wire"

HARNESS="${OCOREAI_PROBE64_BIN:-$(command -v codex || true)}"

SCRATCH="$(mktemp -d -t ocoreai-codexwire-XXXXXX)"
probe_atexit "rm -rf '$SCRATCH'"
# One VALUE per run so two runs of one tree cannot share an answer file; the task names the file,
# never the token (probe 53's seeding rule, kept byte-for-byte so the two harness probes ask the
# same question of two different dialects).
VALUE="$(openssl rand -hex 8 2>/dev/null || date +%N)$(openssl rand -hex 8 2>/dev/null || date +%N)"

verify_answer() {  # $1 = file expected to hold exactly the token
  [ -f "$1" ] || return 1
  [ "$(tr -d '[:space:]' < "$1")" = "$VALUE" ]
}

# ── §1 the instrument (no server, no harness run) ──────────────────────────────────────────────
probe_section "§1 the verifier bites, and the home is a scratch home"
printf '%s\n' "deadbeefdeadbeef" > "$SCRATCH/wrong.txt"
if verify_answer "$SCRATCH/wrong.txt"; then
  probe_fail "the verifier ACCEPTED a wrong token" \
    " then every §4 pass would be measuring the checker, not the harness"
else
  probe_ok "verifier rejects a wrong deliverable (negative control bites)"
fi
printf '  %s \n' "$VALUE" > "$SCRATCH/right.txt"
if verify_answer "$SCRATCH/right.txt"; then
  probe_ok "verifier accepts the right token despite stray whitespace (no false red)"
else
  probe_fail "verifier rejected a CORRECT deliverable" \
    " the instrument is broken, so §4 could only ever report failure"
fi

# ── §2 premises: the subject, the server, the checkpoint ────────────────────────────────────────
probe_section "§2 premises"
if [ -z "$HARNESS" ]; then
  probe_fail "no codex CLI on PATH (nor \$OCOREAI_PROBE64_BIN)" \
    " the subject of the open-item's claim is absent, so nothing was measured — install codex" \
    " or name its binary; a skip here would let a tree pass by having no consumer"
fi
probe_ok "harness: $HARNESS ($("$HARNESS" --version 2>/dev/null | head -1))"

probe_boot

PIN="${OCOREAI_PROBE_MODEL:-}"
MODEL="$(curl -sS -m 20 "$PROBE_BASE/v1/models" 2>/dev/null | python3 -c '
import json, sys
pin = sys.argv[1]
try:
    data = json.load(sys.stdin).get("data", [])
except Exception:
    data = []
ready = [m.get("id", "") for m in data
         if str(m.get("state", "ready")) == "ready" and "embedding" not in m.get("id", "").lower()]
print((pin if pin in ready else "") if pin else (ready[0] if ready else ""))
' "$PIN" 2>/dev/null || true)"
if [ -n "$PIN" ] && [ "$MODEL" != "$PIN" ]; then
  probe_fail "OCOREAI_PROBE_MODEL=$PIN is not a ready chat checkpoint on this server" \
    " the subject was named and is absent — this probe does not fall back"
fi
[ -n "$MODEL" ] || probe_fail "no ready chat checkpoint on $PROBE_BASE" \
  " the end-to-end claim is about a harness driving a real turn; with none resident nothing was measured"
probe_ok "checkpoint: $MODEL"

# The one provider config, in a scratch CODEX_HOME. `wire_api = "responses"` is the only case
# codex's WireApi parses (reference lib.rs:120-124; `chat` is refused at :113/:143), which is the
# whole reason this face exists. env_key names a variable we export with a dummy: our stock server
# serves without keys, and the value must never be a real credential anywhere.
mkdir -p "$SCRATCH/home"
cat > "$SCRATCH/home/config.toml" <<EOF
model = "$MODEL"
model_provider = "probe64"

[model_providers.probe64]
name = "ocoreai probe 64"
base_url = "$PROBE_BASE/v1"
wire_api = "responses"
env_key = "PROBE64_KEY"
EOF
case "$SCRATCH/home/config.toml" in
  "$HOME/.codex"*) probe_fail "scratch config resolved under the operator's own ~/.codex" ;;
esac
[ -s "$SCRATCH/home/config.toml" ] \
  && probe_ok "provider config written under $SCRATCH/home (operator's ~/.codex untouched)" \
  || probe_fail "provider config empty — codex would run on defaults pointed at the OpenAI cloud"

# ── §3 the hard claim: codex completed a turn THROUGH /v1/responses ─────────────────────────────
probe_section "§3 codex on our wire only: one served turn, by the server's own words"
printf '%s\n' "$VALUE" > "$SCRATCH/note.txt"
rm -f "$SCRATCH/answer.txt"
BUDGET="${OCOREAI_PROBE64_BUDGET:-300}"

# Bounded like every other harness subject: codex backgrounded, killed at the budget, its own exit
# recorded before the kill is credited (`wait` returns the child's status).
( cd "$SCRATCH" && exec env \
    -u OPENAI_API_KEY -u CODEX_API_KEY -u OPENAI_AUTH_SESSION -u CODEX_HOME_REAL \
    CODEX_HOME="$SCRATCH/home" \
    PROBE64_KEY="probe-local-key" \
    "$HARNESS" exec --skip-git-repo-check --ephemeral --sandbox workspace-write \
      -C "$SCRATCH" \
      "Read the file note.txt in the current directory. Write ONLY the hex value it contains (nothing else) to answer.txt in the same directory, then say done." \
    < /dev/null > "$SCRATCH/codex.out" 2> "$SCRATCH/codex.err" ) &
CODEX_PID=$!
waited=0
while kill -0 "$CODEX_PID" 2>/dev/null && [ "$waited" -lt "$BUDGET" ]; do
  sleep 2; waited=$((waited + 2))
done
if kill -0 "$CODEX_PID" 2>/dev/null; then
  kill -TERM "$CODEX_PID" 2>/dev/null; sleep 3; kill -KILL "$CODEX_PID" 2>/dev/null
  RC=124
else
  wait "$CODEX_PID"; RC=$?
fi

# Wire truth first: it decides what the exit code means. The line is the server's own words naming
# the face, so `[responses]` is asserted, not just any face.
# `grep -c` prints 0 itself when nothing matched (its nonzero exit must not append a second 0 —
# sampled live 12-02: the `|| echo 0` fallback stacked "0\n0" into the integer test).
SERVED="$(grep -c "Assembled prompt \[responses\]" "$PROBE_LOG" 2>/dev/null || true)"
[ -n "$SERVED" ] || SERVED=0
STORM="$(grep -cE "unexpected status|Reconnecting|404 Not Found" "$SCRATCH/codex.out" "$SCRATCH/codex.err" 2>/dev/null | awk -F: '{s+=$2} END {print s+0}')"
probe_note "§3 codex: exit $RC in ${waited}s (budget ${BUDGET}s), $SERVED [responses] assembly line(s), $STORM status-storm line(s)"
grep "Assembled prompt \[responses\]" "$PROBE_LOG" 2>/dev/null | head -3 | sed 's/^/        /'

if [ "$STORM" -gt 0 ]; then
  probe_fail "codex's own words carry the 11-28 storm shape again ($STORM line(s))" \
    " the 404/Reconnecting/unexpected-status class is exactly what this probe was written to" \
    " re-check; its words: $(grep -hE "unexpected status|Reconnecting|404 Not Found" "$SCRATCH/codex.out" "$SCRATCH/codex.err" 2>/dev/null | head -1)"
elif [ "$SERVED" -lt 1 ]; then
  probe_fail "the turn did not reach the engine on the [responses] face ($SERVED assembly line(s), exit $RC)" \
    " codex ran against $PROBE_BASE and no [responses] prompt was assembled — read" \
    " $SCRATCH-shaped stderr: $(head -c 400 "$SCRATCH/codex.err" 2>/dev/null)"
elif [ "$RC" -ne 0 ]; then
  probe_fail "a [responses] turn was served but codex exited $RC" \
    " reachability was proven and then something else broke — codex's tail:" \
    " $(tail -c 400 "$SCRATCH/codex.err" 2>/dev/null)"
else
  probe_ok "codex completed its run against the live face: $SERVED engine-served [responses] turn(s)," \
    " exit 0, no status-error storm — the open-item's欠账 is now measured, not inferred"
fi

# ── §4 the measured half: the full round-trip (reported, not a permanent red) ───────────────────
probe_section "§4 the tool round-trip, measured"
if verify_answer "$SCRATCH/answer.txt"; then
  probe_ok "full loop end to end: codex ran a command, posted the function_call_output back through" \
    " /v1/responses, and answer.txt holds the exact token ($SERVED turns, checkpoint $MODEL)"
else
  probe_note "§4 round-trip not delivered this run (got=$(cat "$SCRATCH/answer.txt" 2>/dev/null || echo none)," \
    " want=$VALUE): checkpoint task success at k=1 is model quality, not the wire contract;" \
    " §3 is the hard claim. Probe 40/53 carry the task-success verdicts where they are priced."
fi

probe_summary "$PROBE_NAME"
