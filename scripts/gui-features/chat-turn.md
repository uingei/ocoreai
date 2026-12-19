# Chat turn — the core loop

## Sub-features
- Free-text task in the composer, sent with Return.
- The destructive-tool approval banner (允许本次 / 本会话内允许 / 拒绝).
- The answer bubble, tool cards, and the empty-turn word (a silent turn says so).
- Queued/steer input beside a running turn (composer's steer control).

## How to get to it (user POV)
Open the app → sidebar row 聊天 → type in the composer at the bottom → Return.
Approval, when a tool wants to act, appears above the composer as a banner
with three acts; the turn waits for one — that wait is the product working,
not hanging.

## Driving it
```bash
scripts/drive-gui.sh doctor                       # healthy window first
scripts/drive-gui.sh nav 聊天
scripts/drive-gui.sh turn "Write 42 into /tmp/x.txt. Then answer DONE." 360
```
Observable end state (all three, every time):
- the artifact exists on disk with the exact requested bytes (`cat`/`xxd`),
- `TURN_DONE … APPROVAL_PRESSED` in the driver line,
- the tree keeps the task text and the tool card (`build/drive-evidence/tree-*.txt`).

The 12-19 measured baseline: `waited=18` on the default gemma arm, artifact
2 bytes exact, no wire needed (the GUI lane is in-process).

## Gotchas
- A pending approval makes the turn honest-idle: the driver presses the allow
  label once per poll; `PRESS_ABSENT` forever means the banner never appeared
  (policy change?) — check `OCOREAI_APPROVAL_POLICY`, do not widen the timeout.
- The answer "DONE" may or may not appear as static text when the transcript
  scrolls; the artifact is the load-bearing proof, the bubble is secondary.
- A finished turn must show exactly one answer bubble with no 「已中断」 — the
  12-18 regression class (`EngineHandleTerminationTests` gates it; the driving
  read is the human-visible half).
- CJK input: never assert from a synthetic CJK `keystroke` (transliterated);
  the clipboard route is the only faithful one.
