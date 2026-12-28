# GUI feature map — the maintained verification source for the macOS app

The map pairs each user-facing feature with (a) how a real user reaches it,
(b) how `scripts/drive-gui.sh` drives it, and (c) what observable end state
proves it works. A proof that drives one convenient entry point is incomplete
when the map lists others. The instrument is an instrument, not a gate:
the release tier stays `scripts/e2e-gui-app.sh`; new gates are frozen.

Run the instrument (it compiles `scripts/drive-gui.swift` on demand into
`.build/drive-gui-ax`):

```bash
open build/ocoreai.app            # or scripts/e2e-gui-app.sh's launch
scripts/drive-gui.sh doctor       # window shape + health; AX_BLIND is its own answer
scripts/drive-gui.sh nav 聊天
scripts/drive-gui.sh turn "Write 42 into /tmp/x.txt. Then answer DONE." 360
```

Acceptance of the GUI is the owner completing a real task in it (12-18 ruling).
A green `turn` is necessary evidence, never the acceptance itself.

## Instrument facts every drive owes (all measured on this host, records in
## `docs/agent/open-items.md` § "GUI e2e proves the window, not the driving")

- The app must be frontmost before synthetic input does anything.
- Reads go through AXUIElement (`drive-gui.swift`), NOT System Events `name`:
  a SwiftUI button's label lives in AXDescription; `name` (AXTitle) answers
  "missing value" for every app button (12-19).
- Task text rides the clipboard (⌘V): an active CJK input source transliterates
  synthetic keystrokes — pure ASCII came back as 「他和」「啊」 (12-19).
- Send with System Events `keystroke return`; a CGEvent Return does not fire
  the composer's onSubmit (12-15).
- An active input source can own a transient candidate window that takes
  window 1's slot; the driver picks the largest window (12-19).
- `AX_BLIND` (window on screen, absent from the AX tree) is the host session's
  shape, reproduced against a two-file SwiftUI app (12-18): report it, fix the
  host session, do not convict the bundle.

## Evidence

`build/drive-evidence/` (gitignored): tree dumps and screenshots per run.
Evidence survives the run; cleanup never deletes it. Quote the instrument's
own lines when reporting a result.

## Map

- [chat-turn.md](chat-turn.md) — the core loop: composer → approval → tool → answer.
- [session-resume.md](session-resume.md) — reopen a conversation and continue it (boot restore, press-to-switch).
- [first-run.md](first-run.md) — first screen: catalog → download → load → verify.
- [model-picker.md](model-picker.md) — the composer model menu.
