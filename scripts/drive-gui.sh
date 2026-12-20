#!/bin/bash
# drive-gui.sh. Drive the running ocoreai GUI the way a user does, and capture
# evidence. This is an instrument for defect enumeration and acceptance, not a
# gate: it exits with what it observed and the reader decides (the release tier
# stays scripts/e2e-gui-app.sh).
#
# Reads go through scripts/drive-gui.swift (AXUIElement, the attributes
# VoiceOver reads); typing goes through System Events keys, because a CGEvent
# Return does not fire the composer's onSubmit while `keystroke return` does
# (measured 12-15). The measured-shape notes live in drive-gui.swift's header
# and docs/agent/open-items.md § "GUI e2e proves the window, not the driving":
# frontmost before anything; the task text rides the clipboard (an active CJK
# input source transliterates synthetic typing — even pure ASCII came back as
# "他和"/"啊", 12-19); the AX_BLIND window shape is the host's, not the app's.
#
# Usage (app must already be running — launch is e2e's or the owner's):
#   scripts/drive-gui.sh doctor
#   scripts/drive-gui.sh snapshot            # tree dump + screenshot -> build/drive-evidence/
#   scripts/drive-gui.sh nav 聊天            # select a sidebar row (AXSelected; rows expose no AXPress)
#   scripts/drive-gui.sh turn "task" [timeout_s] [allow_label]
# Exit codes: 0 ok · 1 defect/absent observed · 2 usage/env · 4 AX_BLIND · 5 NO_PROCESS
set -uo pipefail
cd "$(dirname "$0")/.."

EVIDENCE="${OCOREAI_DRIVE_EVIDENCE:-build/drive-evidence}"
ALLOW_LABEL="${OCOREAI_DRIVE_ALLOW:-允许本次}"
CMD="${1:-doctor}"
ARG2="${2:-}"
ARG3="${3:-300}"
[ "$#" -ge 4 ] && ALLOW_LABEL="$4"

PID="$(pgrep -f 'ocoreai\.app/Contents/MacOS/ocoreai$' | head -1 || true)"
[ -n "$PID" ] || { echo "NO_PROCESS — launch the bundle first (open build/ocoreai.app)"; exit 5; }

BIN=".build/drive-gui-ax"
if [ ! -x "$BIN" ] || [ scripts/drive-gui.swift -nt "$BIN" ]; then
  swiftc -O -o "$BIN" scripts/drive-gui.swift || { echo "swiftc failed for scripts/drive-gui.swift"; exit 2; }
fi

# AXFocused ≠ HID key focus: System Events delivers keystrokes to the
# frontmost process, so every keystroke path re-raises the app by pid first.
front() {
  osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true" >/dev/null
  sleep 0.5
}

case "$CMD" in
  doctor)
    OUT="$("$BIN" doctor "$PID")"
    echo "doctor: $OUT (pid $PID)"
    case "$OUT" in
      OK*)
        curl -s -m 4 "http://127.0.0.1:${PORT:-8080}/health" >/dev/null 2>&1 \
          && echo "health: ok on :${PORT:-8080}" \
          || echo "health: NOT answering on :${PORT:-8080} (the GUI lane is in-process, it may still work)"
        exit 0 ;;
      *) exit 4 ;;
    esac
    ;;
  snapshot|turn|nav) ;;
  *) echo "usage: drive-gui.sh doctor|snapshot|nav|turn [args]"; exit 2 ;;
esac

mkdir -p "$EVIDENCE"
TS="$(date +%H%M%S)"
TREE="$EVIDENCE/tree-$CMD-$TS.txt"

case "$CMD" in
  snapshot)
    "$BIN" dump "$PID" > "$TREE"
    RC=$?
    ;;
  nav)
    [ -n "$ARG2" ] || { echo "nav needs a sidebar label"; exit 2; }
    "$BIN" nav "$PID" "$ARG2" > "$TREE"
    RC=$?
    ;;
  turn)
    [ -n "$ARG2" ] || { echo "turn needs a task text"; exit 2; }
    # The text rides the clipboard, not keystrokes: with an active CJK input
    # source, `keystroke` transliterates even pure ASCII (measured 12-19), so
    # typing cannot deliver a task verbatim. Paste goes around the input
    # source; the AXValue readback still proves what the binding holds.
    printf '%s' "$ARG2" | pbcopy
    front
    "$BIN" focus-field "$PID" > "$TREE"
    RC=$?
    [ "$(head -1 "$TREE")" = "FOCUS_OK" ] || RC=1
    if [ "$RC" = 0 ]; then
      osascript -e 'tell application "System Events"
        keystroke "a" using command down
        key code 51
        keystroke "v" using command down
      end tell' >/dev/null || RC=1
      sleep 0.5
      READBACK="$("$BIN" field-value "$PID")"
      if [ "$READBACK" != "$ARG2" ]; then
        { echo "TYPED_MISMATCH readback=$READBACK"; } >>"$TREE"
        RC=1
      fi
    fi
    if [ "$RC" = 0 ]; then
      osascript -e 'tell application "System Events" to keystroke return' >/dev/null || RC=1
    fi
    if [ "$RC" = 0 ]; then
      # Wait: press the approval banner when it appears; the turn is done when
      # the static texts hold still for 12 s (a streamed answer keeps growing).
      waited=0
      stable=0
      last=""
      pressed=""
      while [ "$waited" -lt "$ARG3" ]; do
        sleep 3
        waited=$((waited + 3))
        if "$BIN" press "$PID" "$ALLOW_LABEL" >/dev/null 2>&1; then
          pressed=" APPROVAL_PRESSED"
        fi
        sig="$("$BIN" texts "$PID" 2>/dev/null | md5)"
        if [ "$sig" = "$last" ]; then
          stable=$((stable + 3))
        else
          stable=0
          last="$sig"
        fi
        [ "$stable" -ge 12 ] && break
      done
      {
        echo "TURN_DONE waited=${waited}${pressed}"
        "$BIN" texts "$PID"
      } >>"$TREE"
      # The tree leads with FOCUS_OK (the focus probe wrote it first), so the verdict
      # reads the whole file; grepping only line 1 made every successful turn exit 1.
      grep -q "^TURN_DONE" "$TREE" || RC=1
    fi
    ;;
esac
screencapture -x "$EVIDENCE/shot-$CMD-$TS.png" 2>/dev/null || echo "note: screenshot skipped (no screen-recording consent — evidence-only, not a defect)"
echo "evidence: $TREE $EVIDENCE/shot-$CMD-$TS.png"
head -1 "$TREE"
exit $RC
