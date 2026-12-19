# First run — the first screen a stranger meets

## Sub-features
- Catalog step with the default model named; download only after confirmation (P12).
- Download progress: bytes, percent, and Stop (pause; bytes resume).
- Load phase: spinner + the model's own id + 跳过,进入应用 (skip parks the flow,
  enters the app; the chat lane's `failureFace` answers a still-loading default
  with the loading face and the Models step).
- Verification turn (the flow's own load earns it): the engine's answer renders
  verbatim; failure carries a cause and retry / choose-another exits.

## How to get to it (user POV)
Double-click ocoreai.app on a machine whose default checkpoint is not resident.
A warm machine resolves to `.done` at boot (ownership ruling: only the flow's
own load earns the acceptance tail) — you land in the normal UI and this map's
states never render. That is the design, not a miss.

## Driving it
The cold leg is `FIRST_RUN_COLD=1 scripts/e2e-gui-app.sh` (store emptied into a
temp dir; the server's own `completed` frame stops the download clock; the
cold premise is asserted, not assumed). Manual shape:
```bash
OCOREAI_MODELS_DIR=$(mktemp -d) open build/ocoreai.app
scripts/drive-gui.sh snapshot    # expect the catalog: 下载并开始 confirm button
```
Observable end state: `First-run phase:` lines in the app's stdout (grep the
launch log where one exists), each phase's word in the tree, and the final
verified screen's Continue entering the normal UI.

## Gotchas
- Skip's live proof rides the first cold run after the change: warm machines
  never render the load phase (see above). The button is the same
  `Button(StringKey…)` construction whose AXDescription press is measured on
  the approval banner.
- Stop during download is a pause (ModelManager keeps the temp bytes); the
  phase returns to the catalog — not a failure.
- The verification word is the engine's own answer; never pin it to a literal
  in a probe.
