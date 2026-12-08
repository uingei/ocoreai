#!/usr/bin/env python3
"""leak_audit.py — which corpus files were actually opened vs sitting in the prompt.

PREREGISTRATION.md § Leak audit: read each leg's server log and traces, list every file path the
agent *touched* via a tool call, then report, per corpus file named or linked anywhere in the
injected doc: opened in ≥1 leg / never opened. A doc that routes the reader to N read-on-demand
files and never has one opened across the legs is reporting text that earns nothing for this lane.

What the traces actually hold (measured on the 12-07 none arm, /tmp/ta-none-b72da43b-ref):
  tier 1 — attempts, measured: server.log's "Tool call failed" warnings carry the full path the
           tool was called with. Successful calls log the tool NAME and timing only (the span's
           attributes are tool/toolset/trace_id/duration — no arguments), so a successful read of
           a corpus file leaves no path record here. Stated, because it caps what "opened" can mean.
  tier 2 — citations, measured text, inferred intent: the final response's reasoning_content and
           the answer file quote the paths the agent worked with ("We should use read_file with
           path ..."). A corpus file cited here while its tool family was called is the strongest
           "opened" reading this lane's traces support.
  tier 3 — workspace diff, measured: artifacts-<task>.txt names the files that exist after the
           task. Corpus files live outside the eval workspace, so this tier confirms task files,
           not corpus reads; it is reported for completeness.

The audit floors its own premises: a doc arm with zero extracted corpus refs, a leg whose conditions
doc digest does not match its arm file, or a missing server.log are loud exclusions, never a silent
"never opened" (that would be the vacuous-pass class invariant 1 names).

Usage: python3 scripts/eval/text-ablation/leak_audit.py [--root /tmp] [--arms none A B C]
                                                        [--repeats 3] [--out PATH]
"""

import argparse
import hashlib
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

# A path-like token: optional directory prefix, a name, a known extension. Bare extensions of repo
# artefacts count; identifiers without extensions (MetalShaderLibrary) are not files and stay out.
PATH_RE = re.compile(
    r"(?P<path>(?:[\w.@+-]+/)*[\w.@+-]+\.(?:md|sh|py|swift|tsv|json|ya?ml|txt|xcprivacy|profraw))"
)
# The eval workspace's temp dir and this repo's root, normalized so a cited absolute path and the
# corpus's repo-relative name meet each other.
WS_RE = re.compile(r"/\S*?ocoreai-eval-ws-[^/\s]+/")
REPO_RE = re.compile(r"/Users/[^/\s]+/ocoreai/")
FAILED_CALL_RE = re.compile(r"Tool call failed.*?\(([^)]*)\)")
TOOL_SPAN_RE = re.compile(r'"body":"Tool call: ([\w-]+) —')
DOC_TOKEN_RE = re.compile(r"^docs=(\S+)$")


def sha256_12(path):
    with open(path, "rb") as fh:
        return hashlib.sha256(fh.read()).hexdigest()[:12]


def corpus_refs(doc_path):
    """Every file the doc names or links, repo-relative, deduped, order-stable.

    Backticked paths, markdown link targets, and bare known-extension filenames all count — the
    pre-registration's "named or linked anywhere in the injected doc". Placeholders (<...>), globs
    (* ?), URLs and anchors are not files a reader can open and stay out.
    """
    if not doc_path:
        return []
    text = open(doc_path, encoding="utf-8").read()
    refs = set()
    for m in PATH_RE.finditer(text):
        p = m.group("path")
        if any(c in p for c in "*?<>") or p.startswith("http"):
            continue
        refs.add(p)
    for m in re.finditer(r"\]\(([^)#\s]+)\)", text):
        p = m.group(1)
        if not p.startswith("http") and not any(c in p for c in "*?<>"):
            refs.add(p)
    # A bare `notes.md`-style backtick with no slash is still a named file.
    for m in re.finditer(r"`([\w.@-]+\.(?:md|sh|py|swift|tsv|json|ya?ml|txt))`", text):
        refs.add(m.group(1))
    return sorted(refs)


def normalize(signal):
    """One cited path → the forms a corpus ref can be compared against."""
    s = signal.strip().strip("`'\"(),;")
    s = WS_RE.sub("<ws>/", s)
    s = REPO_RE.sub("", s)
    return s


def leg_signals(leg_dir):
    """(attempts, citations, tool_counts) for one leg, or None when its server.log is missing."""
    server_log = os.path.join(leg_dir, "server.log")
    if not os.path.isfile(server_log):
        return None
    text = open(server_log, encoding="utf-8", errors="replace").read()
    attempts = set()
    for m in FAILED_CALL_RE.finditer(text):
        for pm in PATH_RE.finditer(m.group(1)):
            attempts.add(normalize(pm.group("path")))
    tools = {}
    for m in TOOL_SPAN_RE.finditer(text):
        tools[m.group(1)] = tools.get(m.group(1), 0) + 1
    citations = set()
    for name in sorted(os.listdir(leg_dir)):
        if name.startswith("response-") and name.endswith(".json"):
            try:
                data = json.load(open(os.path.join(leg_dir, name), encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                continue
            for choice in data.get("choices") or []:
                msg = choice.get("message") or {}
                for field in ("reasoning_content", "content"):
                    val = msg.get(field)
                    if isinstance(val, str):
                        for pm in PATH_RE.finditer(val):
                            citations.add(normalize(pm.group("path")))
        elif name.startswith("answer-") and name.endswith(".txt"):
            try:
                val = open(os.path.join(leg_dir, name), encoding="utf-8").read()
            except OSError:
                continue
            for pm in PATH_RE.finditer(val):
                citations.add(normalize(pm.group("path")))
    return attempts, citations, tools


def doc_token_of(results_tsv):
    for line in open(results_tsv, encoding="utf-8"):
        if line.startswith("# conditions"):
            for field in line.split():
                m = DOC_TOKEN_RE.match(field)
                if m:
                    return m.group(1)
    return None


def matches(ref, signal):
    """Exact, or the signal ends with the ref's path — a cited deep path still names the ref."""
    if signal == ref:
        return "exact"
    if signal.endswith("/" + ref):
        return "suffix"
    bare_ref = ref.rsplit("/", 1)[-1]
    if signal.rsplit("/", 1)[-1] == bare_ref and "/" not in ref:
        return "basename"
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.environ.get("TA_ROOT", "/tmp"))
    ap.add_argument("--arms", nargs="*", default=["none", "A", "B", "C"])
    ap.add_argument("--repeats", type=int, default=3)
    ap.add_argument("--out", default=None)
    args = ap.parse_args()

    lines = []
    say = lines.append
    exclusions = []
    grand = {}  # arm -> {ref -> (tier, legs)}

    for arm in args.arms:
        doc = None if arm == "none" else os.path.join(HERE, "arms", "%s.md" % arm)
        refs = corpus_refs(doc)
        say("== arm %s · doc=%s · %d corpus ref(s) ==" % (arm, doc or "none", len(refs)))
        if arm != "none" and not refs:
            exclusions.append("arm %s: zero corpus refs extracted — the scan would pass vacuously"
                              % arm)
            continue
        found = {r: [] for r in refs}
        tool_total = {}
        legs_read = 0
        for k in range(1, args.repeats + 1):
            leg = os.path.join(args.root, "ta-%s" % arm, "run-%d" % k)
            tsv = os.path.join(leg, "results.tsv")
            if not os.path.isdir(leg):
                exclusions.append("arm %s run %d: no leg dir (%s)" % (arm, k, leg))
                continue
            token = doc_token_of(tsv) if os.path.isfile(tsv) else None
            if arm == "none":
                if token != "none":
                    exclusions.append("arm none run %d: conditions say docs=%s, not none"
                                      % (k, token))
                    continue
            else:
                # The doc travels into the workspace as AGENTS.md (the injection file), so the
                # token's basename is that name for every doc arm; the 12-hex sha256 is the
                # identity (`_conditions.py::_digest` is bare hex, no prefix).
                want_sha = sha256_12(doc)
                base, _, sha = (token or "").partition("+")
                if base != "AGENTS.md" or sha != want_sha:
                    exclusions.append("arm %s run %d: conditions docs=%s, arm file sha256[:12]=%s "
                                      "injected as AGENTS.md — this leg did not see this doc"
                                      % (arm, k, token, want_sha))
                    continue
            signals = leg_signals(leg)
            if signals is None:
                exclusions.append("arm %s run %d: no server.log — leg excluded, not scored "
                                  "never-opened" % (arm, k))
                continue
            attempts, citations, tools = signals
            legs_read += 1
            for name, count in tools.items():
                tool_total[name] = tool_total.get(name, 0) + count
            for ref in refs:
                for sig in sorted(attempts):
                    how = matches(ref, sig)
                    if how:
                        found[ref].append(("attempt", k, how, sig))
                if not any(t == "attempt" for t, *_ in found[ref]):
                    for sig in sorted(citations):
                        how = matches(ref, sig)
                        if how:
                            found[ref].append(("citation", k, how, sig))
        if legs_read == 0:
            exclusions.append("arm %s: every leg excluded — nothing measured" % arm)
            continue
        opened = never = 0
        for ref in refs:
            hits = found[ref]
            if hits:
                opened += 1
                tiers = sorted({h[0] for h in hits})
                legs = sorted({h[1] for h in hits})
                say("  opened      %-58s %s (legs %s)" % (ref, "+".join(tiers), legs))
            else:
                never += 1
                say("  never-open  %-58s (0 signals in %d legs)" % (ref, legs_read))
        grand[arm] = {"refs": len(refs), "opened": opened, "never": never,
                      "legs": legs_read, "tools": tool_total}
        say("  tools called across legs: %s" % (tool_total or "none recorded"))
        say("")

    say("== summary ==")
    for arm, g in grand.items():
        say("  arm %-5s %d/%d corpus ref(s) opened in ≥1 of %d legs" %
            (arm, g["opened"], g["refs"], g["legs"]))
    if exclusions:
        say("  exclusions (loud, never a silent never-opened):")
        for e in exclusions:
            say("    - %s" % e)
    say("  tier caveat: successful tool calls log names, not arguments (measured 12-07), so "
        "'opened' rests on measured failed-attempt paths plus the agent's own cited paths; a "
        "never-open verdict means zero signals of either kind.")

    out = "\n".join(lines)
    print(out)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as fh:
            fh.write(out + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())