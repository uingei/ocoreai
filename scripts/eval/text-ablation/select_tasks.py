#!/usr/bin/env python3
"""Build the ablation task set mechanically, so the selection is auditable instead of chosen.

Why a script and not a hand-picked list: an arm comparison is only as honest as the set, and a set
picked after seeing which tasks a doc hurts is the goal-post move `autoloop-protected.txt` exists to
refuse. The rule is fixed before any arm ran (PREREGISTRATION.md § Amendment 12-07):

  1. the two headline tasks are forced in (the ones the prior doc-injection round convicted);
  2. the rest arrive by round-robin over every `kind` family in `tasks.json` file order, one per
     family per pass, until the set reaches the floor `_verifier_selftest.py` demands (20) —
     `_verifier_selftest.py` refuses a scored set under that floor, and it is right: a verifier
     audit over a near-empty set proves nothing;
  3. nothing is invented: every row is the protected `tasks.json` object verbatim, so its verifier
     and its reference solution are the ones the self-test already audits.
"""

import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
SOURCE = os.path.join(REPO, "scripts", "eval", "tasks.json")
HEADLINE = ("make-failing-test-pass", "edit-replace-all")
TARGET = 20


def main():
    with open(SOURCE, encoding="utf-8") as fh:
        src = json.load(fh)
    tasks = src["tasks"] if isinstance(src, dict) else src
    by_id = {t["id"]: t for t in tasks}
    missing = [i for i in HEADLINE if i not in by_id]
    if missing:
        print("FAIL headline task(s) absent from tasks.json: %s" % ", ".join(missing), file=sys.stderr)
        return 1

    families = []
    for t in tasks:
        if t["kind"] not in families:
            families.append(t["kind"])
    queues = {k: [t for t in tasks if t["kind"] == k] for k in families}

    chosen = [by_id[i] for i in HEADLINE]
    for q in queues.values():
        q[:] = [t for t in q if t["id"] not in HEADLINE]

    # Round-robin: one task per family per pass, family order = first appearance in tasks.json.
    while len(chosen) < TARGET and any(queues.values()):
        for k in families:
            if len(chosen) >= TARGET:
                break
            if queues[k]:
                chosen.append(queues[k].pop(0))

    if len(chosen) < TARGET:
        print("FAIL only %d task(s) available across %d families" % (len(chosen), len(families)),
              file=sys.stderr)
        return 1

    out = dict(src) if isinstance(src, dict) else {}
    out["tasks"] = chosen
    dest = os.path.join(HERE, "tasks-text-ablation.json")
    with open(dest, "w", encoding="utf-8") as fh:
        if isinstance(src, dict):
            json.dump(out, fh, ensure_ascii=False, indent=1)
        else:
            json.dump(chosen, fh, ensure_ascii=False, indent=1)
        fh.write("\n")
    per = {}
    for t in chosen:
        per[t["kind"]] = per.get(t["kind"], 0) + 1
    print("wrote %s: %d task(s) · %d kind(s): %s"
          % (os.path.relpath(dest, REPO), len(chosen), len(per),
             ", ".join("%s=%d" % (k, v) for k, v in sorted(per.items()))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
