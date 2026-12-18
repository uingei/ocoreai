#!/usr/bin/env bash
# audit-gate-citations.sh. A gate a doc tells you to run must actually run.
#
# Why. The injected instruction files tie nearly every rule to a gate ("Gate: `XxxTests`",
# "make test FILTER='XxxTests'"). Two of those handles had drifted: the *name* cited was a test
# FILE's basename, while swift-testing matches `--filter` against test IDs, whose reliable handle is
# the suite TYPE name (Makefile: `FILTER=<Regex> ... a suite type name is the reliable handle`).
# A multi-suite file declares e.g. `ToolCallWireRulesTests`, never `ToolCallWireContractTests`, so
# `make test FILTER='ToolCallWireContractTests'` matched zero suites — the documented verification
# command verified nothing, and exited as if it had. That is invariant 1's vacuous pass, in a doc.
#
# Rule, two strictnesses because the two forms do different work:
#   - `FILTER='X'` is EXECUTED, so X must be a filterable handle: a substring of some declared test
#     type under Tests/ (that is what `swift test --filter X` matches against a test ID).
#   - `Gate: \`X\`` is a PROSE pointer, so X may be a suite type OR a Tests source file that hosts
#     the suites — a multi-suite rule is correctly cited at file granularity, and the full suite
#     still runs those tests.
# Floors its own scan on both patterns so a rotted regex fails instead of passing vacuously.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$here" || exit 2
exec "${PYTHON:-python3}" - "$here" <<'PY_EOF'
import os, re, sys
root = sys.argv[1]
filter_floor = int(os.environ.get("OCOREAI_GATE_FILTER_FLOOR", "3"))
cite_floor = int(os.environ.get("OCOREAI_GATE_CITE_FLOOR", "15"))

# The files a reader of this repo's rules acts on: the ones injected every session (root +
# per-subtree AGENTS.md + the published skill), plus CONTRIBUTING.md — the first document a new
# contributor runs commands out of, so a dead handle there misleads the same way (sampled red
# 12-19: its --filter example table cited five names that matched zero suites).
injected = ["AGENTS.md",
            "Sources/ocoreai/Engine/AGENTS.md",
            "Sources/ocoreai/Handlers/AGENTS.md",
            "Sources/ocoreai/UI/AGENTS.md",
            "skills/ocoreai/SKILL.md",
            "CONTRIBUTING.md"]

TYPE = re.compile(r"\b(?:class|struct|actor|enum)\s+([A-Z][A-Za-z0-9_]*)")
FILTER = re.compile(r"FILTER='([A-Za-z0-9_]+)'")
GATE = re.compile(r"`([A-Z][A-Za-z0-9_]*Tests)`")

suite_names, test_files = set(), set()
troot = os.path.join(root, "Tests")
for dirpath, _, files in os.walk(troot):
    for fn in files:
        if not fn.endswith(".swift"):
            continue
        test_files.add(fn[:-len(".swift")])
        with open(os.path.join(dirpath, fn), encoding="utf-8", errors="replace") as fh:
            suite_names.update(TYPE.findall(fh.read()))

bad, seen = [], set()
filter_n = gate_n = 0
for f in injected:
    p = os.path.join(root, f)
    if not os.path.exists(p):
        continue
    with open(p, encoding="utf-8", errors="replace") as fh:
        for no, raw in enumerate(fh.read().splitlines(), 1):
            for x in FILTER.findall(raw):
                filter_n += 1
                if ("F", x) in seen:
                    continue
                seen.add(("F", x))
                if not any(x in s for s in suite_names):
                    bad.append("FILTER='%s' (%s:%d) matches no test type under Tests/" % (x, f, no))
            for x in GATE.findall(raw):
                gate_n += 1
                if ("G", x) in seen:
                    continue
                seen.add(("G", x))
                if x not in suite_names and x not in test_files:
                    bad.append("Gate `%s` (%s:%d) is neither a test type nor a Tests source file" % (x, f, no))

print("  gate citations: filter=%d gate=%d distinct=%d test_types=%d test_files=%d (floors filter>=%d gate>=%d)"
      % (filter_n, gate_n, len(seen), len(suite_names), len(test_files), filter_floor, cite_floor))
if filter_n < filter_floor:
    print("  ❌ only %d FILTER citation(s) scanned (< floor %d) — the FILTER pattern rotted, so the executable check is vacuous" % (filter_n, filter_floor))
    sys.exit(1)
if gate_n < cite_floor:
    print("  ❌ only %d Gate citation(s) scanned (< floor %d) — the Gate pattern rotted, so the pointer check is vacuous" % (gate_n, cite_floor))
    sys.exit(1)
if bad:
    print("  ❌ %d gate citation(s) in the injected docs do not resolve to anything that runs:" % len(bad))
    for x in bad[:12]:
        print("     ", x)
    sys.exit(1)
print("  ✅ every FILTER resolves to a test type; every Gate pointer resolves to a test type or source file")
PY_EOF