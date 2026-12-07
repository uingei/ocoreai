#!/usr/bin/env bash
# run_arms.sh. The text-ablation driver: one arm at a time, k replicates each, one condition field moved.
#
# Serial on purpose: every leg boots its own serve and ocoreai holds a single-instance lock, so two
# concurrent arms would reap each other's servers (measured 12-02, probe batteries) and each leg would
# report the other's failure. Read PREREGISTRATION.md first — the thresholds are frozen there, and this
# file exists to run them, not to choose them.
#
#   bash scripts/eval/text-ablation/run_arms.sh none A B C
#   REPEATS=1 bash scripts/eval/text-ablation/run_arms.sh none      # a timing probe
#
# Each arm lands in $ROOT/ta-<arm>/run-<k>/results.tsv with its own `# conditions` line, so
# `_repeat_stats.py` can pair them and refuses anything that moved a field other than `docs`.

set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
cd "$REPO" || exit 2

: "${REPEATS:=3}"
ROOT="${TA_ROOT:-/tmp}"
export OCOREAI_BIN="${OCOREAI_BIN:-$REPO/.build/release/ocoreai}"
export OCOREAI_PROBE_MODEL="${OCOREAI_PROBE_MODEL:-LiquidAI/LFM3-1.7B-MLX-4bit}"
export OCOREAI_EVAL_TASKS="$HERE/tasks-text-ablation.json"
# The set is 20 because `_verifier_selftest.py` refuses a scored set under 20 (PREREGISTRATION §
# Amendment 12-07); the family floor drops to 1 because the round-robin selection is 1-3 per family.
export OCOREAI_EVAL_FLOOR_TASKS=20
export OCOREAI_EVAL_FLOOR_FAMILY=1
export OCOREAI_APPROVAL_POLICY=auto

if [ "$#" -eq 0 ]; then
  echo "usage: run_arms.sh <arm>...   arms: none | A | B | C" >&2
  exit 2
fi
if [ ! -x "$OCOREAI_BIN" ]; then
  echo "❌ OCOREAI_BIN=$OCOREAI_BIN is not executable — build first (swift build -c release)" >&2
  exit 2
fi

for arm in "$@"; do
  case "$arm" in
    none) docs=none ;;
    A | B | C)
      docs="$HERE/arms/$arm.md"
      if [ ! -s "$docs" ]; then
        echo "❌ arm $arm names $docs, which is missing or empty — that arm would measure nothing" \
          "while reporting a doc, so this arm is skipped rather than run." >&2
        continue
      fi
      ;;
    *) echo "unknown arm '$arm' (none|A|B|C)" >&2; exit 2 ;;
  esac

  out="$ROOT/ta-$arm"
  echo "=== arm $arm · docs=$docs · k=$REPEATS · model=$OCOREAI_PROBE_MODEL → $out ==="
  rm -rf "$out"
  OCOREAI_EVAL_DOCS="$docs" \
  OCOREAI_EVAL_REPEAT_ROOT="$out" \
  OCOREAI_EVAL_REPEATS="$REPEATS" \
    bash scripts/eval/repeat.sh
  rc=$?
  echo "--- arm $arm exit $rc"
  grep -h '^# score\|^# conditions' "$out"/run-*/results.tsv 2>/dev/null | sed 's/^/    /'
done

echo
echo "Pair with: python3 scripts/eval/_repeat_stats.py --a <rootA> --b <rootB>"
