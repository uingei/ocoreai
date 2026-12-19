#!/usr/bin/env bash
# _lib.sh. Shared harness for the live HTTP probes in scripts/probes/.
#
# Why this directory exists (AGENTS.md § Open, 10-14): the live conclusions this
# repo publishes were produced by ad-hoc scripts that lived in a temp dir
# (`live24.py` on port 8124, the count-tokens triple on port 8157). Neither is in
# git, so no measurement in CHANGELOG/AGENTS.md could be re-run by anyone else, and
# the evidence left with the temp dir. mlx-swift-lm pins its probes as
# `tests/test_*.sh`; this directory does the same for ocoreai's HTTP surface, so a
# conclusion points at a script name instead of at a story.
#
# Contract every probe here keeps:
#   • It boots its OWN server on a free port, so runs are repeatable and never ride
#     on a GUI instance someone else left open.
#   • The one exception is named, never inherited: a probe may judge a caller-supplied subject when
#     the question is about an ARTEFACT rather than a binary it could start (`OCOREAI_PROBE_BASE_URL`,
#     honoured by probe 40 alone). Such a run prints the subject on every verdict line.
#   • A server that never became ready is a FAILURE with the remedy, never a silent
#     skip. A check that passes vacuously is worse than no check (invariant 1).
#   • It floors its own premises: an assertion block that produced no verdict fails.
#   • It prints the raw measured numbers, not only a verdict, so a doc claim can be
#     re-checked against a run instead of re-argued.
#   • No model id is hardcoded: it reads GET /v1/models and uses a ready model.
#
# Environment knobs:
#   OCOREAI_BIN            binary to probe (default: newest of .build-clt/debug and
#                          .build/debug; a release binary works too)
#   OCOREAI_PROBE_PORT     port to bind (default: OS-assigned free port)
#   OCOREAI_READY_TIMEOUT  seconds to wait for /health (default 240: a cold model
#                          load here is ~8-15 s, a first Metal shader compile is more)
#   OCOREAI_API_KEYS       passed through to the server; when set, probes send
#                          `Authorization: Bearer <first key>` like a real client
#   OCOREAI_PROBE_KEEP_LOGS=1  keep the server log and print its path
#   PROBE_TOOLS_JSON       JSON `tools[]` for every `probe_chat_body` turn: a probe's choice
#                          of generation lane (a declared tool generates through the pooled
#                          `ChatSession`, which is the route that continues a resident KV).

# Deliberately NOT `-e`: probes count failures and report them all in one run.
set -uo pipefail

PROBE_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROBE_REPO_ROOT="$(cd "$PROBE_LIB_DIR/../.." && pwd)"

PROBE_PASS=0
PROBE_FAIL=0
PROBE_INFO=0

PROBE_OS="$(uname -s)-$(uname -r) $(uname -m)"

probe_section() {
  printf '\n── %s\n' "$*"
}

probe_ok() {
  PROBE_PASS=$(( PROBE_PASS + 1 ))
  printf '  PASS  %s\n' "$*"
}

# lower STRING. Bash 3.2 (the macOS default, and what `env bash` resolves to here) has no
# `${VAR,,}`, and a probe that quietly produced an empty string on a lowercase expansion
# would turn every colour-word verdict into a false FAIL.
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

probe_fail() {
  PROBE_FAIL=$(( PROBE_FAIL + 1 ))
  printf '  FAIL  %s\n' "$*"
}

# A floor compared against an empty string is not a floor: `[ "" -lt 18 ]` is a bash *error*
# (rc 2), so the `if` body is skipped and the premise passes in silence. Measured on a task set
# the loader could not parse, the scoreboard printed "2 passed, 0 failed" and exited 0. Every
# count read back from a subprocess is therefore proven to be an integer before it is floored.
probe_require_int() {
  local label="$1" value="$2" cause="${3:-}"
  case "$value" in
    '' | *[!0-9]*)
      probe_fail "$label returned '$value', not an integer — the producer failed, which is a" \
        "harness fault and never a zero${cause:+; stderr: $cause}"
      probe_summary "${PROBE_NAME:-premise}"
      ;;
  esac
}

# A measured fact that is not itself a pass/fail. Printed so the number outlives
# the session, which is the whole point of keeping probes in git.
probe_note() {
  PROBE_INFO=$(( PROBE_INFO + 1 ))
  printf '  NOTE  %s\n' "$*"
}

# probe_xfail VERDICT MESSAGE. A defect that is open, reproduced here, and already
# recorded in AGENTS.md §Open.
#
# VERDICT is `open` (the defect still reproduces: the line prints XFAIL, exits 0, and the
# numbers stay in the log so the open item keeps its evidence) or `fixed` (it no longer
# reproduces: the line prints XPASS and is counted as a FAILURE, because a probe that
# carries an obsolete xfail is a probe that quietly stopped checking. Delete the xfail and
# close the §Open item when that line goes red.)
#
# This exists so a real, unresolved P0 can hold its evidence in the suite without either
# silencing it or turning every run red.
PROBE_XFAIL=0
probe_xfail() {
  local verdict="$1"
  shift
  case "$verdict" in
    open)
      PROBE_XFAIL=$(( PROBE_XFAIL + 1 ))
      printf '  XFAIL %s\n' "$*"
      ;;
    fixed)
      PROBE_FAIL=$(( PROBE_FAIL + 1 ))
      printf '  XPASS %s\n' "$*"
      ;;
    *)
      PROBE_FAIL=$(( PROBE_FAIL + 1 ))
      printf '  FAIL  probe_xfail: verdict must be "open" or "fixed", got "%s"\n' "$verdict"
      ;;
  esac
}

# Verdict. Fails when nothing was asserted: a probe whose checks never ran must not
# report success (the vacuous-pass family).
probe_summary() {
  local name="$1"
  printf '\n%s: %d passed, %d failed, %d measured, %d known-open\n' \
    "$name" "$PROBE_PASS" "$PROBE_FAIL" "$PROBE_INFO" "$PROBE_XFAIL"
  if [ "$PROBE_FAIL" -gt 0 ]; then
    exit 1
  fi
  if [ "$PROBE_PASS" -eq 0 ]; then
    echo "FAIL  no assertion executed — this run proves nothing"
    exit 1
  fi
  exit 0
}

# ── cleanup ────────────────────────────────────────────────────────────────────
PROBE_PID=""
PROBE_LOG=""
PROBE_EXIT_HOOKS=""

# Register a cleanup action *without* replacing the trap.
#
# Bash keeps one handler per signal, so a probe that writes its own `trap '…' EXIT`
# silently replaces probes_cleanup. That is exactly how 10-17 lost three probes:
# 05-hearing.sh installed `trap 'rm -f "$AIFF"' EXIT INT TERM`, its server never got
# TERM'd, the flock in Core/SingleInstanceLock.swift stayed held, and 06/07/08 each
# burned the full 240 s ready-timeout on "Another ocoreai instance is already running",
# a leak reported three times as "Metal unavailable or model load stuck", which is the
# wrong diagnosis, at 12 minutes a run.
probe_atexit() {
  if [ -n "$PROBE_EXIT_HOOKS" ]; then
    PROBE_EXIT_HOOKS="$PROBE_EXIT_HOOKS
$1"
  else
    PROBE_EXIT_HOOKS="$1"
  fi
}

probes_cleanup() {
  local hooks="$PROBE_EXIT_HOOKS"
  PROBE_EXIT_HOOKS=""
  if [ -n "$hooks" ]; then
    eval "$hooks" || true
  fi
  [ -n "$PROBE_PID" ] || return 0
  kill -TERM "$PROBE_PID" 2>/dev/null || true
  for _ in $(seq 1 80); do
    kill -0 "$PROBE_PID" 2>/dev/null || break
    sleep 0.5
  done
  kill -KILL "$PROBE_PID" 2>/dev/null || true
  PROBE_PID=""
  if [ -n "$PROBE_LOG" ] && [ "${OCOREAI_PROBE_KEEP_LOGS:-}" != "1" ]; then
    rm -f "$PROBE_LOG"
  fi
}
trap probes_cleanup EXIT INT TERM

# Reap a stale engine before booting ours.
#
# Scope is deliberately narrow: only an `ocoreai` whose executable lives under this repo's
# build dirs can be ours to clean up. Anything else (the GUI app, a server started by hand)
# is reported with its pid and the remedy, never killed.

# The executable path of a pid, resolved against the repo root when it was launched with a
# relative path. `ps -o comm=` reports what was exec'd, so `./.build-clt/…/ocoreai` starts
# with `.` and matched neither build-dir pattern: measured 10-19, a hand-started server
# (`./.build-clt/out/Products/Debug/ocoreai`) was reported as foreign, never reaped, and
# the probe burned its full 240 s ready-timeout on "Another ocoreai instance is already
# running". The same misdiagnosis the trap-chain fix of 10-17 was about.
probe_exe_of() {
  local pid exe
  exe="$(ps -p "$1" -o comm= 2>/dev/null | sed 's/[[:space:]]*$//')"
  case "$exe" in
    /*) ;;
    *) [ -x "$PROBE_REPO_ROOT/$exe" ] && exe="$PROBE_REPO_ROOT/$exe" ;;
  esac
  printf '%s' "$exe"
}

# Is this pid an ocoreai built by this repo?
probe_exe_is_ours() {
  case "$1" in
    "$PROBE_REPO_ROOT/.build-clt/"* | "$PROBE_REPO_ROOT/.build/"*) return 0 ;;
    *) return 1 ;;
  esac
}

probe_reap_stale_instances() {
  local pid exe foreign
  foreign=""
  for pid in $(pgrep -x ocoreai 2>/dev/null || true); do
    [ "$pid" = "$PROBE_PID" ] && continue
    exe="$(probe_exe_of "$pid")"
    if probe_exe_is_ours "$exe"; then
        probe_note "reaping stale probe-built ocoreai pid $pid — it holds the single-instance lock and would kill this server at boot"
        kill -TERM "$pid" 2>/dev/null || true
    else
        foreign="$foreign $pid($exe)"
    fi
  done
  for _ in $(seq 1 40); do
    pgrep -x ocoreai >/dev/null 2>&1 || break
    sleep 0.5
  done
  for pid in $(pgrep -x ocoreai 2>/dev/null || true); do
    [ "$pid" = "$PROBE_PID" ] && continue
    if probe_exe_is_ours "$(probe_exe_of "$pid")"; then
        kill -KILL "$pid" 2>/dev/null || true
    fi
  done
  if [ -n "$foreign" ]; then
    probe_note "instance(s) outside this repo hold the single-instance lock:$foreign — not touched; kill them or set OCOREAI_ALLOW_MULTI_INSTANCE=1"
  fi
}

# ── helpers ────────────────────────────────────────────────────────────────────
probe_free_port() {
  python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
}

# Which binary to probe: the one built from the pinned, clean dependency tree; the newest
# when nothing distinguishes them.
#
# What this replaces promised "newest" in a comment and delivered "first existing".
# SwiftPM 6.4 emits products at <scratch>/out/Products/<config>/ocoreai, so
# `.build-clt/debug/ocoreai` has not existed on this host since the toolchain moved, and
# the loop fell through to `.build/debug/ocoreai`. Measured 10-17: five days stale and
# built from mlx-swift-lm 7eb77efa while the pin says 6e338e5df. Every number such a run
# reports describes code this repo does not ship. The pin guard further down does catch
# it, but only because it derives the scratch path *from the chosen binary*; resolution
# itself was the defect, and it picked wrong by default.
#
# Score, highest wins: 2 = built from a dependency checkout that is clean and at the pin,
# 1 = not verifiable (no checkout / no .git), 0 = dirty or off-pin. Ties break on
# mtime, so a verifiable tree beats an unverifiable one, and among verifiable trees the
# freshest build wins.
probe_scratch_for_binary() {
  # Walk up from the binary until the scratch dir itself, because the product depth is a
  # toolchain property: SwiftPM 6.1 put it at <scratch>/<config>/ocoreai, 6.4 at
  # <scratch>/out/Products/<config>/ocoreai. Deriving it by a fixed number of hops (the old
  # `dirname/../`) silently pointed at `.build-clt/out/Products`, so the pin and cleanliness
  # premise of every measurement printed "not verifiable" instead of holding.
  #
  # `SourcePackages` is Xcode's `.build`. It is what a runner's smoke binary sits under
  # (DerivedData/<proj>/SourcePackages/checkouts), so naming it lets the xcodebuild route
  # CHECK its pin instead of excusing it.
  #
  # The walk has to terminate at the root: `${p%/*}` turns "/Users" into "", so a loop whose
  # only exit test is `[ "$p" != "/" ]` spins forever once no component matched. Measured
  # 10-29: that spin is what killed `Wire probe 37` on the runner (180 s step bound, no harness
  # note ever printed) while the same call resolved in microseconds locally. A local binary
  # always lives under `.build`, so the miss only happens where the product came from Xcode.
  local p child
  p="$(cd "$(dirname "$1")" && pwd)" || return 1
  while [ -n "$p" ] && [ "$p" != "/" ]; do
    child="${p##*/}"
    case "$child" in
      .build|.build-*|SourcePackages) printf '%s\n' "$p"; return 0 ;;
    esac
    p="${p%/*}"
  done
  printf '\n'
}
probe_dependency_score() {
  local bin="$1" scratch c pin head dirty
  scratch="$(probe_scratch_for_binary "$bin")"
  if [ -z "$scratch" ]; then
    printf '1\n'
    return 0
  fi
  c="$scratch/checkouts/mlx-swift-lm"
  if [ ! -d "$c/.git" ]; then
    printf '1\n'
    return 0
  fi
  dirty="$(git -C "$c" status --porcelain 2>/dev/null | grep -c . || true)"
  if [ "${dirty:-0}" -gt 0 ]; then
    printf '0\n'
    return 0
  fi
  pin="$(sed -nE 's/.*mlx-swift-lm\.git", *revision: "([0-9a-f]+)".*/\1/p' \
    "$PROBE_REPO_ROOT/Package.swift" | head -1)"
  head="$(git -C "$c" rev-parse HEAD 2>/dev/null || echo unknown)"
  if [ -n "$pin" ] && [ "${head#"$pin"}" = "$head" ]; then
    printf '0\n'
    return 0
  fi
  printf '2\n'
}

probe_resolve_binary() {
  if [ -n "${OCOREAI_BIN:-}" ]; then
    if [ ! -x "${OCOREAI_BIN}" ]; then
      printf 'OCOREAI_BIN=%s is not an executable file\n' "$OCOREAI_BIN" >&2
      return 1
    fi
    printf '%s\n' "$OCOREAI_BIN"
    return 0
  fi
  local candidate mtime score
  local best="" best_score=-1 best_mtime=-1
  for candidate in \
    "$PROBE_REPO_ROOT/.build-clt/out/Products/Debug/ocoreai" \
    "$PROBE_REPO_ROOT/.build-clt/out/Products/Release/ocoreai" \
    "$PROBE_REPO_ROOT/.build-clt/debug/ocoreai" \
    "$PROBE_REPO_ROOT/.build-clt/release/ocoreai" \
    "$PROBE_REPO_ROOT/.build/out/Products/Debug/ocoreai" \
    "$PROBE_REPO_ROOT/.build/out/Products/Release/ocoreai" \
    "$PROBE_REPO_ROOT/.build/debug/ocoreai" \
    "$PROBE_REPO_ROOT/.build/release/ocoreai"
  do
    [ -x "$candidate" ] || continue
    mtime="$(stat -f %m "$candidate" 2>/dev/null || echo 0)"
    score="$(probe_dependency_score "$candidate")"
    if [ "$score" -gt "$best_score" ] \
      || { [ "$score" -eq "$best_score" ] && [ "$mtime" -gt "$best_mtime" ]; }; then
      best="$candidate"
      best_score="$score"
      best_mtime="$mtime"
    fi
  done
  [ -n "$best" ] || return 1
  # stderr, because the path is the function's stdout contract and a caller captures it.
  printf 'resolved %s (dependency score %s)\n' "$best" "$best_score" >&2
  # Staleness note: a probe scores the binary, not the source. Measured 11-11, a red-sample
  # restore re-ran probe 07 against the pre-restore binary and its FAILs read as an unflipped
  # fix. Warn, never fail: pinning an older binary on purpose is legitimate via OCOREAI_BIN,
  # which returns above and is provenance-owned by the caller.
  if [ -n "$(find "$PROBE_REPO_ROOT/Sources" -name '*.swift' -newer "$best" -print -quit 2>/dev/null)" ]; then
    printf 'STALE-BINARY WARNING: sources are newer than %s — rebuild before trusting a red or a green\n' "$best" >&2
  fi
  printf '%s\n' "$best"
  return 0
}

# Extract one value from a JSON document by dotted path (list indices as digits).
# Prints empty string and returns 0 when the path is absent, so callers can test for
# a missing field without juggling python tracebacks.
probe_json() {
  PROBE_JSON_INPUT="$1" PROBE_JSON_PATH="$2" python3 - <<'PY'
import json, os, sys
node = None
try:
    node = json.loads(os.environ["PROBE_JSON_INPUT"])
except Exception:
    print("")
    sys.exit(0)
for part in os.environ["PROBE_JSON_PATH"].split("."):
    if isinstance(node, list):
        try:
            node = node[int(part)]
        except Exception:
            print("")
            sys.exit(0)
    elif isinstance(node, dict):
        if part not in node:
            print("")
            sys.exit(0)
        node = node[part]
    else:
        print("")
        sys.exit(0)
if node is None:
    print("")
elif isinstance(node, bool):
    print("true" if node else "false")
elif isinstance(node, (list, dict)):
    print(json.dumps(node, separators=(",", ":")))
else:
    print(node)
PY
}

# ── media fixtures ─────────────────────────────────────────────────────────────

# probe_render_clip PATH COLOUR. A solid-colour MP4 (2 s at 15 fps) written by
# scripts/make-test-video.swift through AVFoundation/VideoToolbox. Every probe that has to
# *see* something needs one, and a clip that silently failed to render turns every later
# "the model did not see it" verdict into a lie about the harness, so the emptiness check
# lives here, once, instead of in each caller.
#
# The byte count lands in `PROBE_CLIP_BYTES` rather than on stdout: a helper called inside
# `$(…)` runs in a subshell, where a `probe_fail` it records would vanish with the shell and
# the run would report green on a broken fixture.
#
# A failure sets PROBE_FAIL and returns non-zero. The caller bails with probe_summary.
probe_render_clip() {
  local path="$1" colour="$2" report
  PROBE_CLIP_BYTES=0
  if ! command -v swift >/dev/null 2>&1; then
    probe_fail "no swift toolchain to render the $colour clip — set DEVELOPER_DIR"
    return 1
  fi
  report="$(swift "$PROBE_REPO_ROOT/scripts/make-test-video.swift" "$path" "$colour" 2 15 2>&1 \
    | grep -E "^wrote |make-test-video: " | tail -1)"
  printf '        %s\n' "${report:-make-test-video.swift printed no report}"
  if [ ! -s "$path" ]; then
    probe_fail "clip missing or empty: $path — VideoToolbox is unavailable inside the agent sandbox; run this probe unsandboxed (make probes)"
    return 1
  fi
  PROBE_CLIP_BYTES="$(wc -c < "$path" | tr -d ' ')"
}

# ── server lifecycle ───────────────────────────────────────────────────────────
PROBE_BASE=""

## Premise: the dependency tree we just probed is the tree that ships.
#
# A local patch left in a SwiftPM checkout is invisible to `git status` in this repo,
# invisible to CI (which resolves the pin from GitHub), and silently changes what every
# measurement here describes. Found the hard way on 10-14: 21 uncommitted debug lines sat
# in `.build-clt/checkouts/mlx-swift-lm/Libraries/MLXLMCommon/ChatSession.swift`. The
# exact file the open prefix-cache conclusions are about. While AGENTS.md asserted the
# clone, the pin and the checkout were byte-identical. All three were different.
probe_require_clean_dependency_checkout() {
  local scratch="$1" pin c other head dirty
  pin="$(sed -nE 's/.*mlx-swift-lm\.git", *revision: "([0-9a-f]+)".*/\1/p' \
    "$PROBE_REPO_ROOT/Package.swift" | head -1)"

  # The scratch path that produced the binary under test. This is the tree the
  # measurement describes, so dirt or a pin mismatch here invalidates the run.
  c="$scratch/checkouts/mlx-swift-lm"
  if [ -z "$scratch" ]; then
    # Reached from a binary that lives outside every scratch dir. A .dmg volume, an installed
    # .app. The sentence has to say that instead of printing an empty path: probe 41 judges
    # exactly such a binary, so this is the normal route for an artefact verdict.
    probe_note "the binary under test sits outside every scratch dir — its pin is judged by the" \
      "lane that built it (probe 41 §0 names the builder's tree by hand)"
  elif [ ! -d "$c" ]; then
    probe_note "no mlx-swift-lm checkout under $scratch — pin not verifiable for this binary"
  elif [ ! -d "$c/.git" ]; then
    probe_note "$c has no .git — pin not verifiable for this binary"
  else
    dirty="$(git -C "$c" status --porcelain 2>/dev/null | grep -c . || true)"
    head="$(git -C "$c" rev-parse HEAD 2>/dev/null || echo unknown)"
    if [ "${dirty:-0}" -gt 0 ]; then
      probe_fail "the checkout this binary was built from is DIRTY ($dirty file(s)) — it contains code CI will never compile:"
      git -C "$c" status --porcelain | sed 's/^/        /'
    elif [ -n "$pin" ] && [ "${head#"$pin"}" = "$head" ]; then
      probe_fail "$c is at ${head:0:9} but Package.swift pins $pin — the binary under test is not the pinned upstream"
    else
      probe_ok "built-from checkout clean at the pin (${head:0:9})"
    fi
  fi

  # Other scratch dirs on this host: not this measurement's premise, but a stale one is
  # a live trap for the next plain `swift build` (no --scratch-path) or an Xcode build.
  for other in "$PROBE_REPO_ROOT/.build" "$PROBE_REPO_ROOT/.build-clt"; do
    [ "$other" = "$scratch" ] && continue
    [ -d "$other/checkouts/mlx-swift-lm/.git" ] || continue
    head="$(git -C "$other/checkouts/mlx-swift-lm" rev-parse HEAD 2>/dev/null || echo unknown)"
    if [ -n "$pin" ] && [ "${head#"$pin"}" = "$head" ]; then
      probe_note "STALE scratch $other holds mlx-swift-lm ${head:0:9}, not the pinned $pin — a build that resolves from there gets different code (self-heals on the next swift build against it)"
    fi
  done
}

# Boot `ocoreai serve` and block until /health answers. Fails the run. Loudly,
# with the remedy, when the engine cannot come up.
probe_boot() {
  local bin
  probe_note "boot: resolving the binary under test"
  if ! bin="$(probe_resolve_binary)"; then
    probe_fail "no ocoreai binary found — build first (swift build, or the CLT route in Makefile)"
    probe_summary "${PROBE_NAME:-probe}"
  fi
  # Phase notes, because on 10-28 a probe stalled for minutes inside these three calls and the
  # probe log's last line was still the one before boot. The stall had no name. A note per call
  # costs two lines per boot and turns "the step timed out" into "it was inside X".
  local boot_scratch
  boot_scratch="$(probe_scratch_for_binary "$bin")"
  probe_require_clean_dependency_checkout "$boot_scratch"
  probe_note "boot premise checked (scratch=${boot_scratch:-none}) — reaping stale instances"
  probe_reap_stale_instances
  probe_note "binary $bin"

  # A free port that stops being free is a different failure than a stuck model load, and
  # it used to be reported as one. Measured 10-18: probe 04 got 50255 from the OS, lost
  # the bind race, logged "Port 50255 already in use. Bridge Path (HTTP) skipped", and
  # then burned the full 240 s readiness timeout before reporting "Metal unavailable or
  # model load stuck". The wrong remedy, at four minutes. Detect the collision, say so,
  # and retry on a fresh port.
  local attempt port_requested="${OCOREAI_PROBE_PORT:-}" port_collision
  for attempt in 1 2 3; do
    port_collision=0
    PROBE_PORT="$port_requested"
    [ -n "$PROBE_PORT" ] || PROBE_PORT="$(probe_free_port)"
    PROBE_BASE="http://127.0.0.1:${PROBE_PORT}"
    PROBE_LOG="$(mktemp -t ocoreai-probe-XXXXXX).log"
    probe_note "bridge $PROBE_BASE · log ${PROBE_LOG} (boot attempt $attempt)"

    # Approval policy is pinned, not inherited: an unpinned serve adopts whatever this
    # host's GUI recorded (yaml first, then the GUI domain), so a probe asserting a
    # write-side delivery would pass or fail on the operator's settings, not the code.
    # stdin must be /dev/null: HeadlessServer installs a stdin-EOF shutdown watcher for
    # pipes and TTYs (agent-harness semantics). A background probe launched from a
    # script would otherwise be killed by its own closed pipe at t=0.
    OCOREAI_ENABLE_HTTP=1 \
    OCOREAI_HOST=127.0.0.1 \
    OCOREAI_PORT="$PROBE_PORT" \
    OCOREAI_APPROVAL_POLICY="${OCOREAI_APPROVAL_POLICY:-auto}" \
      "$bin" serve < /dev/null > "$PROBE_LOG" 2>&1 &
    PROBE_PID=$!

    # The budget is wall-clock seconds, not loop iterations. One iteration costs the poll's
    # own curl deadline plus the sleep, so counting iterations advertised the budget and spent
    # about 4x it: measured 10-28 against a server that accepts and never answers, a 10 s
    # budget took 38 s, and three probes at the CI window then overran the step bound that
    # exists precisely to name such a probe.
    local timeout="${OCOREAI_READY_TIMEOUT:-240}" waited=0 ready_started
    ready_started="$(date +%s)"
    while :; do
      waited=$(( $(date +%s) - ready_started ))
      [ "$waited" -lt "$timeout" ] || break
      if ! kill -0 "$PROBE_PID" 2>/dev/null; then
        probe_fail "server exited during boot (waited ${waited}s) — last lines:"
        tail -20 "$PROBE_LOG" | sed 's/^/        /'
        probe_summary "${PROBE_NAME:-probe}"
      fi
      if grep -q "already in use" "$PROBE_LOG" 2>/dev/null; then
        port_collision=1
        break
      fi
      # A server that has already announced it will never serve must not cost the readiness
      # timeout. Measured 10-22: with the single-instance lock held, `serve` printed its
      # refusal at t=0 and stayed alive in `lifecycle: error` (fixed in HeadlessServer), so
      # the loop's only early exits. Process death and port race. Never fired and the
      # remedy arrived 237 s late. Detect the terminal sentence and say it now.
      if grep -qE "refusing to start a second engine|lifecycle: error|Circuit breaker open" \
        "$PROBE_LOG" 2>/dev/null; then
        probe_fail "server announced a terminal startup state after ${waited}s — last lines:"
        tail -20 "$PROBE_LOG" | sed 's/^/        /'
        probe_summary "${PROBE_NAME:-probe}"
      fi
      local code
      code="$(curl -sS -m 3 -o /dev/null -w '%{http_code}' "$PROBE_BASE/health" 2>/dev/null || echo 000)"
      # Once at the 20 s mark, print what the server said instead of silence: on 10-29 a CI boot
      # waited out its whole budget with nothing in either log, so the waiter and the served both
      # stayed mute and the step's timeout was the only sentence anyone got.
      if [ "$waited" -ge 20 ] && [ -z "${ready_shown:-}" ]; then
        ready_shown=1
        probe_note "still waiting at ${waited}s (last code $code) — server log so far:"
        tail -5 "$PROBE_LOG" 2>/dev/null | sed 's/^/        /'
      fi
      if [ "$code" = "200" ]; then
        probe_ok "/health 200 after ${waited}s"
        return 0
      fi
      sleep 1
    done

    if [ "$port_collision" = "1" ]; then
      probe_note "port $PROBE_PORT was taken before the bind (attempt $attempt of 3) — retrying on a fresh port"
      kill -TERM "$PROBE_PID" 2>/dev/null || true
      for _ in $(seq 1 40); do
        kill -0 "$PROBE_PID" 2>/dev/null || break
        sleep 0.25
      done
      PROBE_PID=""
      continue
    fi
    # Out of the attempt loop without a ready server and without a port race: the model
    # load is what failed, and the remedy below is the right one to print.
    break
  done

probe_fail "/health never answered 200 in ${waited}s wall (budget ${timeout}s) — Metal unavailable or model load stuck. Last lines:"
  tail -20 "$PROBE_LOG" | sed 's/^/        /'
  echo "        If this host reports \"No Metal device available\", run this probe outside the agent sandbox"
  echo "        (make test-clt is the same route) — inside it MLX cannot load a device."
  probe_summary "${PROBE_NAME:-probe}"
}

# First model GET /v1/models reports as ready. Sets PROBE_MODEL.
PROBE_MODEL=""
probe_require_ready_model() {
  probe_api GET /v1/models || true
  if [ "${PROBE_STATUS:-}" != "200" ]; then
    probe_fail "GET /v1/models -> ${PROBE_STATUS:-no response}"
    probe_summary "${PROBE_NAME:-probe}"
  fi
  if [ -n "${OCOREAI_PROBE_MODEL:-}" ]; then
    # An arm of a measurement names its own checkpoint. A score is a claim about a model, so the
    # harness has to be able to say WHICH one rather than inherit whatever /v1/models lists first,
    # that ordering is what made every published board figure a claim about "the ready model".
    # Exact id or the bare name after the org prefix; absent is a loud red, never a quiet fallback
    # to another checkpoint, because an arm that silently ran elsewhere is a wrong number.
    PROBE_MODEL="$(python3 - "$PROBE_BODY" "$OCOREAI_PROBE_MODEL" <<'PY'
import json, sys
want = sys.argv[2]
try:
    data = json.loads(sys.argv[1]).get("data", [])
except Exception:
    sys.exit(0)
for m in data:
    mid = str(m.get("id", ""))
    if mid == want or mid.split("/")[-1] == want:
        print(mid)
        break
PY
)"
    if [ -z "$PROBE_MODEL" ]; then
      ids="$(printf '%s' "$PROBE_BODY" | python3 -c \
        'import json,sys; print(", ".join(str(m.get("id","?")) for m in json.load(sys.stdin).get("data",[])))' \
        2>/dev/null || true)"
      probe_fail "OCOREAI_PROBE_MODEL=$OCOREAI_PROBE_MODEL is not a model this server reports — the arm" \
        "would not run on the checkpoint it names. Reported: ${ids:-<none parsed>}"
      probe_summary "${PROBE_NAME:-probe}"
    fi
    probe_note "model $PROBE_MODEL — named by OCOREAI_PROBE_MODEL, not by listing order"
    return 0
  fi
  # A candidate is trusted only once probed (one resolver, one ladder; the probe-53
  # 12-12 lesson, applied to the default arm after 12-19/20: the MTP drafter
  # checkpoint sorts first in /v1/models and passes listing `ready` — disk truth —
  # then answers 400 as a chat target, and a battery run that inherited `data.0.id`
  # turned 6 probes red on an innocent build). The arm is the first ready entry that
  # ANSWERS a 1-token turn.
  local arm ping
  local -a ping_hdrs=(-H 'Content-Type: application/json')
  if [ -n "${OCOREAI_API_KEYS:-}" ]; then
    ping_hdrs+=(-H "Authorization: Bearer ${OCOREAI_API_KEYS%%,*}")
  fi
  while IFS= read -r arm; do
    [ -n "$arm" ] || continue
    ping="$(curl -sS -m "${OCOREAI_PROBE_CURL_TIMEOUT:-180}" -o /dev/null -w '%{http_code}' \
      -X POST "$PROBE_BASE/v1/chat/completions" \
      "${ping_hdrs[@]}" \
      -d "{\"model\":\"$arm\",\"max_tokens\":1,\"messages\":[{\"role\":\"user\",\"content\":\"ping\"}]}" \
      2>/dev/null || echo 000)"
    if [ "$ping" = "200" ]; then PROBE_MODEL="$arm"; break; fi
  done < <(python3 - "$PROBE_BODY" <<'PY'
import json, sys
try:
    data = json.loads(sys.argv[1]).get("data", [])
except Exception:
    sys.exit(0)
for m in data:
    mid = str(m.get("id", ""))
    if str(m.get("state", "ready")) == "ready" and "embedding" not in mid.lower():
        print(mid)
PY
)
  if [ -z "$PROBE_MODEL" ]; then
    probe_fail "no ready model answered a 1-token turn — nothing to run against. Put a chat model in ~/.ocoreai/models or POST /v1/models/download first."
    probe_summary "${PROBE_NAME:-probe}"
  fi
  probe_note "model $PROBE_MODEL — first ready entry that answered a 1-token turn"
}

PROBE_STATUS=""
PROBE_BODY=""

# probe_api METHOD PATH [JSON_BODY]  → PROBE_STATUS / PROBE_BODY
probe_api() {
  local method="$1" path="$2" body="${3:-}"
  local -a args=(-sS -m "${OCOREAI_PROBE_CURL_TIMEOUT:-180}" -X "$method" -w $'\n%{http_code}')
  if [ -n "${OCOREAI_API_KEYS:-}" ]; then
    args+=(-H "Authorization: Bearer ${OCOREAI_API_KEYS%%,*}")
  fi
  if [ -n "$body" ]; then
    args+=(-H 'Content-Type: application/json' --data "$body")
  fi
  # Header assertions must read the refused response's OWN headers: a probe that
  # greps whatever file a concurrent stream writes into certifies the wrong response.
  if [ -n "${PROBE_HDR_FILE:-}" ]; then
    args+=(-D "$PROBE_HDR_FILE")
  fi
  local raw
  if ! raw="$(curl "${args[@]}" "$PROBE_BASE${path}" 2>&1)"; then
    PROBE_STATUS="000"
    PROBE_BODY="$raw"
    return 1
  fi
  PROBE_STATUS="${raw##*$'\n'}"
  PROBE_BODY="${raw%$'\n'*}"
  return 0
}

# POST a non-streaming chat turn; echoes client-side elapsed ms in PROBE_ELAPSED_MS.
PROBE_ELAPSED_MS=0
probe_chat() {
  local session_id="$1" body="$2"
  local start end
  start="$(python3 -c 'import time;print(int(time.time()*1000))')"
  probe_api POST /v1/chat/completions "$body"
  local rc=$?
  end="$(python3 -c 'import time;print(int(time.time()*1000))')"
  PROBE_ELAPSED_MS=$(( end - start ))
  return $rc
}

# Build one chat turn body with a deliberately long system prompt, so prefill is
# large enough for prompt-time differences to be measurable rather than noise.
probe_chat_body() {
  local session_id="$1" messages_json="$2" max_tokens="${3:-8}"
  python3 - "$PROBE_MODEL" "$session_id" "$messages_json" "$max_tokens" "${PROBE_SYS_PAD:-}" "${PROBE_TOOLS_JSON:-}" "${PROBE_REASONING:-}" <<'PY'
import json, sys
model, session_id, messages, max_tokens, pad, tools, reasoning = sys.argv[1:8]
body = {
    "model": model,
    "session_id": session_id,
    "max_tokens": int(max_tokens),
    "temperature": 0.0,
    "messages": json.loads(messages),
}
if reasoning == "off":
    body["reasoning"] = False
if pad:
    body["messages"] = [{"role": "system", "content": pad}] + body["messages"]
# Declaring a tool is how a probe chooses its lane: with tools registered the turn generates
# through the pooled ChatSession, the only route that continues a resident KV cache; without
# them a thinking checkpoint answers on a lane that prefills its own cache. `PROBE_REASONING=off`
# is the second lane lever (12-07): explicit thinking-off rides the pooled route on reasoning
# checkpoints too. Opt-in, so every probe keeps the route it has always exercised unless it says otherwise.
if tools:
    body["tools"] = json.loads(tools)
    body["tool_choice"] = "auto"
print(json.dumps(body))
PY
}

# Long, deterministic filler text (no randomness. Runs must be comparable).
probe_pad_text() {
  python3 - "${1:-40}" <<'PY'
import sys
units = int(sys.argv[1])
sentence = ("The engineering rule for this system is that a promise on the wire must be "
            "backed by something the engine can actually deliver, and every claim needs a "
            "check that goes red when the claim stops being true. ")
print(" ".join([sentence] * units))
PY
}
