#!/usr/bin/env bash
# repeat.sh. Run the scoreboard k times and report the noise floor before any "improvement".
#
# One run of the scoreboard is a sample, not a measurement. Until the spread of repeated
# identical runs is known, every delta reported from it. Including one produced by a change
# this repo just shipped. Is unattributable (AGENTS.md: a claim is worth the gate that goes
# red when it breaks; a number with no spread answers no question).
#
#   bash scripts/eval/repeat.sh                       # k=3
#   OCOREAI_EVAL_REPEATS=5 bash scripts/eval/repeat.sh
#   OCOREAI_EVAL_REPEAT_ROOT=/tmp/eval-a ... ; OCOREAI_EVAL_REPEAT_ROOT=/tmp/eval-b ...
#   python3 scripts/eval/_repeat_stats.py /tmp/eval-a   # per-config floor
#
# Each run boots its own serve (run.sh owns that) and lands in $ROOT/run-<k>/results.tsv;
# _repeat_stats.py aggregates them into noise.json.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${OCOREAI_EVAL_REPEATS:=3}"
WORST=0
ROOT="${OCOREAI_EVAL_REPEAT_ROOT:-$(mktemp -d -t ocoreai-eval-repeat-XXXXXX)}"
mkdir -p "$ROOT"

if [ "$OCOREAI_EVAL_REPEATS" -lt 2 ]; then
  echo "note: k=1 gives no spread — pass OCOREAI_EVAL_REPEATS>=2 to get a noise floor" >&2
fi

# Pre-flight: an ocoreai instance that is already up holds the single-instance lock, and
# every run would then die on the readiness gate. Three times. Say it once, before the
# first boot, with the remedy. Kill by the PID the server names: `pkill -x ocoreai` matches
# this harness's own serve too and takes the scoreboard down mid-run (measured 10-22).
# The gate honours the values the server itself honours: SingleInstanceLock.tryAcquire
# skips enforcement on OCOREAI_ALLOW_MULTI_INSTANCE = 1|true (case-insensitive), so a run
# that set the documented remedy must not be refused BY THE REMEDY'S OWN MESSAGE.
# Measured 12-12: with a GUI instance resident and the env set to 1, this pre-flight
# exited 1 quoting the remedy it refused to honour.
_allow_multi="$(printf '%s' "${OCOREAI_ALLOW_MULTI_INSTANCE:-}" | tr 'A-Z' 'a-z')"
if [ "$_allow_multi" != 1 ] && [ "$_allow_multi" != true ]; then
  if pgrep -x ocoreai >/dev/null 2>&1; then
    echo "❌ an ocoreai instance is already running: $(pgrep -lx ocoreai | tr '\n' ' ')" >&2
    echo "   it holds the single-instance lock, so no run here can load a model." >&2
    echo "   remedy: kill <that pid> (NOT pkill -x ocoreai — it also matches this run's serve)," >&2
    echo "   or set OCOREAI_ALLOW_MULTI_INSTANCE=1 deliberately if you know the GPU can hold both." >&2
    exit 1
  fi
fi

for k in $(seq 1 "$OCOREAI_EVAL_REPEATS"); do
  echo "=== run $k/$OCOREAI_EVAL_REPEATS → $ROOT/run-$k ==="
  OCOREAI_EVAL_OUT="$ROOT/run-$k" bash "$HERE/run.sh" >"$ROOT/run-$k.log" 2>&1
  rc=$?
  if [ "$rc" -gt "$WORST" ]; then WORST=$rc; fi
  tail -2 "$ROOT/run-$k.log" | sed 's/^/    /'
  echo "    run $k exit $rc"
done

python3 "$HERE/_repeat_stats.py" "$ROOT"
STATS_RC=$?
# A wrapper that exits 0 while every leg exited 1 turns a scoreboard into a green light: measured
# on a 21-task set, three runs each reporting task failures exited 1, and this script exited 0
# because the aggregator itself succeeded. The aggregate is a number; the legs hold the verdict.
if [ "$WORST" -ne 0 ]; then
  echo "exit $WORST — at least one run reported failures; the aggregate above is a measurement, not a pass" >&2
  exit "$WORST"
fi
exit "$STATS_RC"
