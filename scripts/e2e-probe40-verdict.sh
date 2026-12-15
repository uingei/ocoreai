#!/bin/bash
# e2e-probe40-verdict.sh. The shipping gate's decision on probe 40's verdict, in one home.
#
# Sourced by scripts/e2e-gui-app.sh, which owns the presentation and the exit. Run directly with
# --selftest to red-sample the decision against fixture logs — the same pattern the eval instruments
# use (_verifier_selftest.py, _autoab_selftest.py): the gate tests its own verdict logic, so a change
# to the fatality line reddens here before it rides a release.
#
# probe40_verdict_tier LOG_PATH RC — prints exactly one tier word:
#
#   measured            probe 40's own PASS line: a stranger's agent finished the real job.
#   model-not-converged the deliverable verify FAILED, but the agent turn returned a well-formed
#                       completion (HTTP 200 and a real finish reason, stop|length). That means the
#                       premise held (note stored + retrievable), the request assembled from the
#                       server's own tool declarations, and wire + tools + loop all served the model
#                       — the artefact carried a working agent and the checkpoint did not converge.
#                       This is the registered wedge-row fact (open-items.md, probe 40 row): report
#                       it, do NOT block shipping. The literal "zero tool turns" trip the row
#                       proposed is not readable from the wire — tool_calls_echoed is 0 on a finished
#                       native-loop turn AND on a model that never acted — so the well-formed
#                       completion is the implementable form of the same intent.
#   regression          the probe failed and the artefact did NOT serve a well-formed turn: assembly
#                       failed, the turn was non-200 / unparseable / an error envelope (no choices →
#                       finish=None), or the subject was absent. A true artefact defect. Block.
#   known-open          the probe exited 0 without its verdict line: a premise it could not establish
#                       (no engine, no resident checkpoint, note not retrievable). Not a measurement.
#                       Block — a shipping run that measured nothing deserves a look, and a storage
#                       regression hides in the seed/search premise failure that lands here.
#
# The greps read the probe's own printed lines (scripts/probes/40-stranger-agent-skill-task.sh):
# the PASS verdict, the "§2 agent turn: HTTP <code> <diag>" note, and the verify-fail suffix. Those
# strings are the instrument's output contract; if the probe's wording changes, this helper and the
# probe change together (the selftest fixtures below are the shape reference).
probe40_verdict_tier() {
  local log="$1" rc="$2"
  local job_pass turn_line verify_fail well_formed=0

  job_pass="$(grep -m1 'retrieved the secret token on' "$log" 2>/dev/null | grep -m1 'PASS' || true)"
  if [ -n "$job_pass" ]; then
    printf 'measured\n'
    return 0
  fi

  turn_line="$(grep -m1 'agent turn: HTTP' "$log" 2>/dev/null || true)"
  case "$turn_line" in
    *"HTTP 200"*finish=stop* | *"HTTP 200"*finish=length*) well_formed=1 ;;
  esac

  verify_fail="$(grep -m1 'did not carry a real agent to the answer' "$log" 2>/dev/null || true)"
  if [ -n "$verify_fail" ] && [ "$well_formed" = 1 ]; then
    printf 'model-not-converged\n'
    return 0
  fi

  if [ "$rc" -ne 0 ]; then
    printf 'regression\n'
    return 0
  fi

  printf 'known-open\n'
}

# ── selftest: the decision against fixture logs, in the probe's real printed shape ──────────────
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  case "${1:-}" in
    --selftest) ;;
    *) echo "usage: $0 --selftest" >&2; exit 2 ;;
  esac
  TMP="$(mktemp -d -t e2e-verdict-selftest-XXXXXX)"
  trap 'rm -rf "$TMP"' EXIT

  # Each fixture is a probe-40 log body (the lines the helper greps), in the instrument's own format.
  mklog() { printf '%s\n' "$@" > "$TMP/$1.log"; }

  # 1. measured — the PASS verdict line is present.
  cat > "$TMP/measured.log" <<'EOF'
  PASS  artefact whole, task names no route and no answer
  PASS  verifier rejects a wrong token (negative control bites)
  PASS  verifier accepts a deliverable that carries the token (no false red)
  PASS  premise: the note is stored and the server's own search returns the secret token
  NOTE  §2 backend=metal model=LiquidAI/LFM3-1.7B-MLX-4bit
  NOTE  §2 agent turn: HTTP 200 finish=stop tool_calls_echoed=2 answer='The secret token is sksecret…'
  PASS  a fresh agent holding only skills/ocoreai/ retrieved the secret token on LiquidAI/LFM3-1.7B-MLX-4bit
EOF

  # 2. model-not-converged — clean turn (HTTP 200 + finish=length), verify failed. The 12-05 shape.
  cat > "$TMP/nonconverged.log" <<'EOF'
  PASS  premise: the note is stored and the server's own search returns the secret token
  NOTE  §2 injection: 32097 bytes, 1 tool
  NOTE  §2 agent turn: HTTP 200 finish=length tool_calls_echoed=0 answer='We need to find a note that begins with the token …'
  FAIL  the deliverable does not carry the expected token — the artefact did not carry a real agent to the answer on LiquidAI/LFM3-1.7B-MLX-4bit (finish=length tool_calls_echoed=0 answer='We need to find…'): either the skill does not make the search surface findable, or the loop does not act on it
EOF

  # 3. regression — the turn served an error envelope, not a completion (HTTP 500, no choices).
  cat > "$TMP/regression-500.log" <<'EOF'
  PASS  premise: the note is stored and the server's own search returns the secret token
  NOTE  §2 agent turn: HTTP 500 finish=None tool_calls_echoed=0 answer=''
  FAIL  the deliverable does not carry the expected token — the artefact did not carry a real agent to the answer on LiquidAI/LFM3-1.7B-MLX-4bit (finish=None tool_calls_echoed=0 answer=''): either the skill does not make the search surface findable, or the loop does not act on it
EOF

  # 4. regression — the turn body was unparseable (the server did not answer with JSON at all).
  cat > "$TMP/regression-unparseable.log" <<'EOF'
  PASS  premise: the note is stored and the server's own search returns the secret token
  NOTE  §2 agent turn: HTTP 200 answer=unparseable
  FAIL  the deliverable does not carry the expected token — the artefact did not carry a real agent to the answer on LiquidAI/LFM3-1.7B-MLX-4bit (answer=unparseable): either the skill does not make the search surface findable, or the loop does not act on it
EOF

  # 5. regression — the subject was absent: the pinned checkpoint is not ready, no turn ran at all.
  cat > "$TMP/regression-pin.log" <<'EOF'
  FAIL  OCOREAI_PROBE_MODEL=nonexistent/model is not a ready checkpoint this server answers — the subject of the run was named and is absent, so nothing was measured
  NOTE  §2 skipped — /v1/models reports no ready checkpoint; task success is a claim about a model, and with none resident there is nothing to judge
  XFAIL open §2 unmeasured: no resident checkpoint
EOF

  # 6. known-open — the probe exited 0 having established no premise; no verdict line.
  cat > "$TMP/known-open.log" <<'EOF'
  NOTE  §2 skipped — the real engine never became ready within 240s:
  XFAIL open §2 unmeasured on this host: no live engine, so the artefact was never read by a model (run outside the agent sandbox to judge it)
EOF

  # 7. regression — the probe's own pre-turn leakscan (added 12-09 after the fixture-PASS
  # conviction) found VALUE in the agent-visible scratch: no turn ran, so no verdict is trustworthy.
  cat > "$TMP/regression-leak.log" <<'EOF'
  PASS  leakscan catches a planted VALUE-bearing fixture in the scratch (the 12-09 shape)
  PASS  leakscan passes the scratch with the plant removed (no false red)
  PASS  premise: the note is stored and the server's own search returns the secret token
  FAIL  instrument leak: LEAKSCAN FAIL 1 file(s) under /tmp/ocoreai-skilltask-ABC123 carry the nonce: /tmp/ocoreai-skilltask-ABC123/right.txt — the answer was reachable on disk while the agent turn would run
EOF

  # name|rc|expected tier
  cases=(
    "measured|0|measured"
    "nonconverged|1|model-not-converged"
    "regression-500|1|regression"
    "regression-unparseable|1|regression"
    "regression-pin|1|regression"
    "known-open|0|known-open"
    "regression-leak|1|regression"
  )
  fails=0
  for c in "${cases[@]}"; do
    name="${c%%|*}"; rest="${c#*|}"; rc="${rest%%|*}"; want="${rest##*|}"
    got="$(probe40_verdict_tier "$TMP/$name.log" "$rc")"
    if [ "$got" = "$want" ]; then
      printf '  ok    %-24s rc=%s → %s\n' "$name" "$rc" "$got"
    else
      printf '  FAIL  %-24s rc=%s → got %s, want %s\n' "$name" "$rc" "$got" "$want"
      fails=$((fails + 1))
    fi
  done

  # The floor: every fixture must have been classified. A silent empty tier is the vacuous-pass family.
  if [ "$fails" -gt 0 ]; then
    printf 'e2e-probe40-verdict selftest: %d of %d fixtures misclassified\n' "$fails" "${#cases[@]}"
    exit 1
  fi
  printf 'e2e-probe40-verdict selftest: %d/%d fixtures classified as expected\n' "${#cases[@]}" "${#cases[@]}"
fi