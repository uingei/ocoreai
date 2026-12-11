#!/usr/bin/env bash
# cite-hygiene.sh — how much bare line-number cite lives in the living prose.
#
# ### Why this exists (and why it is a report, not a gate)
#
# The house rule (root § How we work; memory "living prose cites symbols, not
# lines"): living prose cites symbols, because a line number survives only as a
# frozen finding or under a pin/marker. A bare `File.swift:1234` in the living
# ledger rots the day the file moves, and every later round that trusts it re-reads
# the object to find out — the re-derivation burden the 12-11 audit counted
# (`stale` ×130 across the docs).
#
# This script makes that rot VISIBLE. It is deliberately NOT a blocking gate:
#   - new gates are frozen until the `ours-adoption` line moves (§ Adoption);
#   - the repo deletes checks that only detect prose shape (root § Build/Test);
#   - the line-cite-anchor gate that did exactly this was retired 11-16.
# So it reports and exits 0, the way `audit-facts.sh` reports the adoption line.
# Conversion is opportunistic, per the 12-03 repair-queue ruling: prose is repaired
# when a wedge round touches it, not on its own account.
#
# ### What it counts, and what it exempts
#
# A line cite is `<file>.<ext>:<line>` (a range counts once). It is EXEMPT when a
# pin/marker follows within 45 chars — `at pin <sha>`, `at HEAD`, a 7+ hex sha,
# `marker`, `at reference`, `at its tree` — because those are frozen findings the
# rule allows. Frozen-history files are skipped whole: `CHANGELOG.md` (a dated
# diary) and `docs/agent/closed-items-log.md` (closed verdicts). Comparator cites
# (pointing at `~/references`, hand-read and content-unverified) are counted but
# reported per file, so their rot is visible without being conflated with own-code.
#
# Usage: bash scripts/cite-hygiene.sh          # report, exit 0
set -uo pipefail

python3 -I - <<'PY'
import re, sys, pathlib

ROOT = pathlib.Path(".")
LIVING = [ROOT/"AGENTS.md"] + sorted(p for p in (ROOT/"docs"/"agent").glob("*.md")
                                     if p.name not in ("closed-items-log.md",))
CITE = re.compile(r'\b([A-Za-z_][A-Za-z0-9_]*\.(?:swift|py|ts|rs|go|yaml|json|sh|md|m|mm|h|c|cpp)):(\d+)(?:-(\d+))?')
PIN  = re.compile(r'pin|HEAD|marker|[0-9a-f]{7,40}|at reference|at its tree|at its HEAD|pinned', re.I)

grand_all = grand_bare = 0
rows = []
for f in LIVING:
    if not f.exists():
        continue
    text = f.read_text(encoding="utf-8", errors="replace")
    all_n = bare = 0
    for m in CITE.finditer(text):
        all_n += 1
        if not PIN.search(text[m.end():m.end()+45]):
            bare += 1
    if all_n:
        rows.append((str(f), all_n, bare))
        grand_all += all_n
        grand_bare += bare

w = max((len(r[0]) for r in rows), default=20)
for name, all_n, bare in sorted(rows, key=lambda r: -r[2]):
    tag = "  (frozen-history shape)" if bare == 0 else ""
    print(f"  {name:<{w}}  cites={all_n:>3}  bare={bare:>3}{tag}")
print(f"  {'TOTAL':<{w}}  cites={grand_all:>3}  bare={grand_bare:>3}")
print()
if grand_bare:
    print(f"  {grand_bare} bare line cite(s) in living prose — rot-prone per the symbol-cite rule.")
    print("  Convert opportunistically (repair-queue ruling); this report is not a gate.")
else:
    print("  No bare line cites in living prose — the symbol-cite rule holds.")
sys.exit(0)
PY