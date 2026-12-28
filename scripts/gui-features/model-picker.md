# Model picker — choosing which engine answers

## Sub-features
- The composer model menu (the `brain` menu button beside the reasoning-effort picker).
- Row list with load state per checkpoint; picking an arm.
- The Models page's own download/load affordances (one truth with the first-run flow).

## How to get to it (user POV)
Composer bottom controls → the brain/model menu → read the rows →
click the checkpoint. State is a fact (load state), not a promise of servability.

## Driving it
Measured 12-15 route (the menu items expose `AXPick`; a `List` row exposes no
`AXPress`): `.build/drive-gui-ax pick <pid> 模型选择器 "<model id>"` opens the
menu button and AXPicks the item by title (prints `PICK_OK` / the seen rows).
`scripts/drive-gui.sh snapshot` before/after; the selected arm must appear in
the menu button's own area of the tree. Raise the app frontmost by pid first —
the menu opens under HID focus, same rule as the composer.

Observable end state: the chat lane answers on the chosen checkpoint (drive a
`turn` and check the artifact), or refuses honestly with a named reason.

## Gotchas
- `GET /v1/models` `data[0]` is a known trap: the drafter
  (`Qwen3.6-35B-A3B-MTP-4bit`) sits there advertised `ready` and the engine
  refuses it with 400 `model_unsupported` (registered, open-items D2 row).
  Never source a model pick from `data[0]`; the GUI picker reads its own rows.
- `state:"ready"` means loadable, not resident — the first turn may answer the
  documented 503 "still loading"; retrying inside a bounded budget is the
  caller's contract (same shape as `e2e-gui-app.sh`'s wait loop).
