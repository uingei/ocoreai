# Session resume — reopen a conversation and continue it

## Sub-features
- Boot restore: the app opens where the user left off (dashboard → 聊天, no 会话 visit).
- Press-to-switch: 会话 page → session button → 聊天 shows that transcript.
- The model picker shows the model the reopened transcript was written with.
- A resumed chat continues in its own session (new rows, no fork to a fresh session).

## How to get to it (user POV)
Launch → sidebar 聊天 (last conversation is already there), or 会话 → press a
session row → 聊天. Continuing = typing in the composer and sending.

## Driving it
```bash
scripts/drive-gui.sh doctor
scripts/drive-gui.sh nav 聊天          # boot route: transcript of the ledger session
# press-to-switch (session button label is `{model}, {date}, {msgCount}`):
.build/drive-gui-ax press <pid> "mlx-community/gemma-4-e2b-it-4bit, 19 December 2026, 2"
scripts/drive-gui.sh nav 聊天
scripts/drive-gui.sh turn "Reply with exactly: RESUME-2" 240
```
Observable end state (all measured 12-19 on the installed copy):
- 聊天 shows the reopened session's bubbles (`AXGroup |你 — …|` / `|ocoreai — …|`),
  not the welcome state and not the previous session's transcript;
- the tree's model menu (`AXMenuButton |模型选择器|`) names the session's model;
- after a turn, `messages` rows land in that session's `session_id`
  (`SELECT ... WHERE session_id=…`) and `SELECT COUNT(*) FROM sessions WHERE id > <max>` = 0.

## Gotchas
- The AX driver must activate the app before synthetic typing
  (`System Events … set frontmost`), else the paste lands nowhere and the tree
  shows `TYPED_MISMATCH readback=` (measured 12-19).
- Session buttons expose no stable id; the label is model+date+message count.
  Disambiguate with `SELECT id, model, updated_at, (SELECT COUNT(*) …) FROM
  sessions ORDER BY updated_at DESC` — the message count is part of the label.
- The ledger (`SettingsStore.lastSessionId`) is written by every route that
  changes the active chat (select, first message, model switch, worktree
  create). A new creation route that skips the adoption desyncs boot resume —
  `SessionResumeLedgerTests` pins the write; the routes above are the live face.
