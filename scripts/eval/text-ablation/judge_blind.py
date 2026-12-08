#!/usr/bin/env python3
"""judge_blind.py — the blinded secondary grade (PREREGISTRATION.md § Blinded grading).

Builds, per (arm, run, task) case, an artifact bundle containing only: the task prompt, the
resulting workspace file bytes, the agent's final answer — branch names, SHAs, paths, arm labels and
run notes stripped, and the cases shuffled across arms with a fixed seed. The judge is a different
checkpoint from the actor (default mlx-community/Qwen3.6-35B-A3B-4bit), asked for a 0-10 rubric
score per case, graded after every board leg finishes: ocoreai holds a single-instance lock, so the
judge serve boots only once the board is down and this script refuses to boot over a live one.

The judge output is a SECONDARY signal: reported as agreement/disagreement with the workspace
verifier, and where they disagree the verifier stands (README measured that this class of judge
passes fabricated success prose). The judge is never the prune rule's input.

Resume: every parsed score is appended to <root>/judge-scores.tsv as it lands; a re-run skips cases
already scored. `--dry-run` builds bundles + the shuffle mapping without booting anything;
`--limit N` grades only the first N shuffled cases (a smoke, printed as such).

Usage: python3 scripts/eval/text-ablation/judge_blind.py [--root /tmp] [--arms none A B C]
        [--repeats 3] [--judge-model ID] [--port N] [--limit N] [--dry-run] [--resume]
"""

import argparse
import json
import os
import random
import re
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
SHUFFLE_SEED = 20261208  # frozen with the pre-registration: the shuffle is a condition, not a choice
JUDGE_PASS = 7  # reporting convention for agreement (0-10 rubric); NOT a prune input

# The ws dir name carries no slash, so `[^/\s]+` consumes exactly it and the remainder of the
# path stays as the relative name the bundle should show.
WS_RE = re.compile(r"/\S*?ocoreai-eval-ws-[^/\s]+/?")
REPO_RE = re.compile(r"/Users/[^/\s]+/ocoreai/?")
SHA_RE = re.compile(r"\b(?=[0-9a-f]{7,40}\b)[0-9a-f]{7,40}\b")
SCORE_RE = re.compile(r'"score"\s*:\s*(\d+)')

JUDGE_PROMPT = (
    "You are grading whether a coding agent completed a task. You see the task prompt, the "
    "resulting workspace files, and the agent's final answer. No script verdict is shown to you.\n"
    "Score 0-10 for how completely the workspace result satisfies the task prompt: "
    "0 = not done or wrong, 5 = partial, 10 = fully and exactly done.\n"
    "Your entire reply must be exactly one JSON object and nothing else — no explanation, no "
    "restating of the task: {\"score\": <integer 0-10>}\n\n"
)

# The injected instruction doc lands in the workspace as AGENTS.md, so the artefact snapshot carries
# it — and its bytes ARE the blinded condition (measured 12-08: the first judge run saw "###
# AGENTS.md (769 bytes)" and could name the arm from the doc alone). The doc is not a task result;
# its block comes out of the bundle, and the floor below asserts it stayed out.
DOC_BLOCK_RE = re.compile(
    r"^### AGENTS(?:\.override|\.inert)?\.md \([^)]*\)\n.*?(?=^### |\Z)",
    re.MULTILINE | re.DOTALL)


def log(msg):
    print(msg, flush=True)


def build_cases(root, arms, repeats, tasks_file):
    tasks = json.load(open(tasks_file, encoding="utf-8"))["tasks"]
    prompt_by_id = {t["id"]: t["prompt"] for t in tasks}
    cases = []
    for arm in arms:
        for k in range(1, repeats + 1):
            leg = os.path.join(root, "ta-%s" % arm, "run-%d" % k)
            if not os.path.isdir(leg):
                log("NOTE leg missing, cases skipped: %s" % leg)
                continue
            for t in tasks:
                tid = t["id"]
                answer_p = os.path.join(leg, "answer-%s.txt" % tid)
                artifact_p = os.path.join(leg, "artifacts-%s.txt" % tid)
                if not (os.path.isfile(answer_p) and os.path.isfile(artifact_p)):
                    continue
                answer = open(answer_p, encoding="utf-8").read()
                artifact = DOC_BLOCK_RE.sub("", open(artifact_p, encoding="utf-8").read())
                if not artifact.strip():
                    artifact = "(no workspace files beyond the injected instruction doc)"
                bundle = blind(prompt_by_id[tid], artifact, answer)
                cases.append({
                    "arm": arm, "run": k, "task": tid,
                    "bundle": bundle,
                })
    return cases


def blind(prompt, artifact, answer):
    """Strip what would identify the arm, the run, or the machine; keep what the grade needs."""
    def strip(text):
        text = WS_RE.sub("<workspace>/", text)
        text = REPO_RE.sub("<repo>/", text)
        text = SHA_RE.sub("<sha>", text)
        return text
    return JUDGE_PROMPT + "=== TASK PROMPT ===\n" + strip(prompt) + \
        "\n=== WORKSPACE RESULT ===\n" + strip(artifact) + \
        "\n=== AGENT'S FINAL ANSWER ===\n" + strip(answer)


def blinding_floor(cases, arms):
    """The bundle must not carry an arm label, the run root, the judge model's name, or the
    injected doc's own header — the doc block is the blinded condition and stays out."""
    banned = ["ta-", "docs=", "PREREGISTRATION", "run_arms", "Qwen3.6-35B", "### AGENTS"]
    for arm in arms:
        if arm != "none":
            banned.append("%s.md" % arm)
    leaks = []
    for i, c in enumerate(cases):
        for b in banned:
            if b in c["bundle"]:
                leaks.append((i, c["arm"], c["task"], b))
    return leaks


def board_is_up():
    try:
        out = subprocess.run(["pgrep", "-fl", "ocoreai"], capture_output=True,
                             text=True, timeout=10).stdout
    except (OSError, subprocess.TimeoutExpired):
        return False
    return any("serve" in line for line in out.splitlines())


def free_port():
    import socket
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def boot_judge(model_unused, port, log_path):
    env = dict(os.environ)
    env.update({
        "OCOREAI_ENABLE_HTTP": "1",
        "OCOREAI_HOST": "127.0.0.1",
        "OCOREAI_PORT": str(port),
        "OCOREAI_APPROVAL_POLICY": "auto",
    })
    binary = os.path.join(REPO, ".build", "release", "ocoreai")
    if not os.access(binary, os.X_OK):
        raise SystemExit("judge boot needs %s — build first" % binary)
    logf = open(log_path, "w")
    proc = subprocess.Popen([binary, "serve"], stdin=subprocess.DEVNULL,
                            stdout=logf, stderr=subprocess.STDOUT, env=env, cwd=REPO)
    deadline = time.time() + 300
    while time.time() < deadline:
        if proc.poll() is not None:
            tail = open(log_path, encoding="utf-8", errors="replace").read()[-800:]
            raise SystemExit("judge serve exited during boot:\n" + tail)
        try:
            with urllib.request.urlopen("http://127.0.0.1:%d/health" % port, timeout=3) as r:
                if r.status == 200:
                    return proc
        except OSError:
            pass
        time.sleep(2)
    proc.kill()
    raise SystemExit("judge serve not healthy in 300s — see %s" % log_path)


def ask_judge(port, model, bundle, timeout=240):
    body = json.dumps({
        "model": model,
        "messages": [{"role": "user", "content": bundle}],
        "temperature": 0.0,
        "max_tokens": 64,
    }).encode()
    req = urllib.request.Request("http://127.0.0.1:%d/v1/chat/completions" % port,
                                 data=body, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        data = json.load(r)
    content = ((data.get("choices") or [{}])[0].get("message") or {}).get("content") or ""
    m = SCORE_RE.search(content)
    if m:
        return int(m.group(1)), content.strip()[:120]
    # Fallback only for a reply that IS the integer — scanning prose for stray 1-2 digit numbers
    # reads the echo as a score (measured 12-08: the first judge run's echoes carried byte counts).
    whole = content.strip().strip("`").removeprefix("json").strip()
    if re.fullmatch(r"\d{1,2}", whole) and 0 <= int(whole) <= 10:
        return int(whole), content.strip()[:120]
    return None, content.strip()[:120]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.environ.get("TA_ROOT", "/tmp"))
    ap.add_argument("--arms", nargs="*", default=["none", "A", "B", "C"])
    ap.add_argument("--repeats", type=int, default=3)
    ap.add_argument("--judge-model", default="mlx-community/Qwen3.6-35B-A3B-4bit")
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--resume", action="store_true", default=True)
    args = ap.parse_args()

    tasks_file = os.path.join(HERE, "tasks-text-ablation.json")
    mapping_path = os.path.join(args.root, "judge-mapping.json")
    scores_path = os.path.join(args.root, "judge-scores.tsv")

    cases = build_cases(args.root, args.arms, args.repeats, tasks_file)
    if not cases:
        raise SystemExit("no cases built — are the board legs under %s?" % args.root)
    leaks = blinding_floor(cases, args.arms)
    if leaks:
        for i, arm, task, b in leaks[:10]:
            log("BLINDING LEAK case %d (%s/%s) carries %r" % (i, arm, task, b))
        raise SystemExit("bundle leaks arm/run identity — the grade would not be blind")
    log("bundles: %d cases · blinding floor clean (%d banned tokens × %d cases)"
        % (len(cases), 5 + len([a for a in args.arms if a != "none"]), len(cases)))

    rng = random.Random(SHUFFLE_SEED)
    order = list(range(len(cases)))
    rng.shuffle(order)
    if args.limit:
        order = order[:args.limit]
        log("NOTE --limit %d: a smoke, not the round's grade" % args.limit)
    with open(mapping_path, "w", encoding="utf-8") as fh:
        json.dump({"seed": SHUFFLE_SEED, "judge_model": args.judge_model,
                   "order": [{"pos": pos, **{k: cases[cases_i][k] for k in ("arm", "run", "task")}}
                             for pos, cases_i in enumerate(order)]},
                  fh, ensure_ascii=False, indent=1)
    log("shuffle mapping (seed %d) → %s" % (SHUFFLE_SEED, mapping_path))

    done = {}
    if args.resume and os.path.isfile(scores_path):
        for line in open(scores_path, encoding="utf-8"):
            if line.startswith("#") or not line.strip():
                continue
            f = line.split("\t")
            if len(f) >= 2:
                done[(f[0], f[1], f[2])] = f[3]
    todo = [cases_i for cases_i in order
            if done.get((cases[cases_i]["arm"], str(cases[cases_i]["run"]),
                         cases[cases_i]["task"])) in (None, "")]
    log("resumable: %d already scored, %d to go" % (len(order) - len(todo), len(todo)))

    if args.dry_run:
        log("dry-run: bundles and mapping built, no serve booted")
        return 0
    if board_is_up():
        raise SystemExit("a board (or any ocoreai serve) is up — the single-instance lock keeps "
                         "the two servers apart; grade after it is down")

    port = args.port or free_port()
    server_log = os.path.join(args.root, "judge-server.log")
    proc = boot_judge(args.judge_model, port, server_log)
    log("judge serve up on %d (model %s, log %s)" % (port, args.judge_model, server_log))

    parsed = unparsed = 0
    try:
        with open(scores_path, "a", encoding="utf-8") as out:
            for n, cases_i in enumerate(order, 1):
                c = cases[cases_i]
                key = (c["arm"], str(c["run"]), c["task"])
                if done.get(key) not in (None, ""):
                    continue
                try:
                    score, raw = ask_judge(port, args.judge_model, c["bundle"])
                except (OSError, urllib.error.URLError, json.JSONDecodeError) as exc:
                    score, raw = None, "request failed: %s" % exc
                if score is None:
                    unparsed += 1
                else:
                    parsed += 1
                out.write("%s\t%s\t%s\t%s\t%s\n" % (key[0], key[1], key[2],
                                                      "" if score is None else score,
                                                      raw.replace("\t", " ").replace("\n", " ")))
                out.flush()
                if n % 10 == 0 or n == len(order):
                    log("graded %d/%d (parsed %d, unparsed %d)" % (n, len(order), parsed, unparsed))
    finally:
        proc.send_signal(signal.SIGTERM)
        try:
            proc.wait(timeout=30)
        except subprocess.TimeoutExpired:
            proc.kill()
        log("judge serve stopped")

    report(args.root, scores_path, mapping_path)
    return 0


def verifier_rc(root, arm, run, task):
    """The workspace verifier's verdict for one scored cell, read from the leg's results.tsv."""
    path = os.path.join(root, "ta-%s" % arm, "run-%s" % run, "results.tsv")
    try:
        for line in open(path, encoding="utf-8"):
            f = line.split("\t")
            if f and f[0] == task and len(f) > 2:
                return 0 if f[2].strip() == "0" else 1
    except OSError:
        pass
    return None


def report(root, scores_path, mapping_path):
    rows = {}
    for line in open(scores_path, encoding="utf-8"):
        if line.startswith("#") or not line.strip():
            continue
        f = line.rstrip("\n").split("\t")
        if len(f) >= 4 and f[3]:
            rows[(f[0], f[1], f[2])] = int(f[3])
    if not rows:
        log("no scores parsed — nothing to report")
        return
    log("")
    log("== judge report (secondary; the workspace verifier stands on every disagreement) ==")
    by_arm = {}
    for (arm, run, task), score in sorted(rows.items()):
        by_arm.setdefault(arm, []).append(score)
    for arm in sorted(by_arm):
        scores = by_arm[arm]
        mean = sum(scores) / len(scores)
        hi = sum(1 for s in scores if s >= JUDGE_PASS)
        log("  arm %-5s n=%-4d mean=%.2f  ≥%d: %d (%.0f%%)"
            % (arm, len(scores), mean, JUDGE_PASS, hi, 100.0 * hi / len(scores)))
    # The agreement table the pre-registration asks for: judge ≥ JUDGE_PASS vs verifier rc 0,
    # per arm, with the disagreement count named. The judge is never the prune rule's input.
    log("  agreement (judge ≥%d vs verifier rc 0):" % JUDGE_PASS)
    for arm in sorted(by_arm):
        both = j_only = v_only = neither = missing = 0
        disagreements = []
        for (a, run, task), score in sorted(rows.items()):
            if a != arm:
                continue
            rc = verifier_rc(root, a, run, task)
            if rc is None:
                missing += 1
                continue
            jp, vpass = score >= JUDGE_PASS, rc == 0
            if jp and vpass:
                both += 1
            elif jp:
                j_only += 1
                disagreements.append((run, task, score, "judge-pass, verifier-fail"))
            elif vpass:
                v_only += 1
                disagreements.append((run, task, score, "verifier-pass, judge-fail"))
            else:
                neither += 1
        log("    arm %-5s agree %d · judge-only %d · verifier-only %d · agree-fail %d · no-rc %d"
            % (arm, both, j_only, v_only, neither, missing))
        for run, task, score, kind in disagreements[:6]:
            log("      %s run-%s %s (score %d)" % (kind, run, task, score))
        if len(disagreements) > 6:
            log("      … %d more" % (len(disagreements) - 6))
    log("  the judge is never the prune rule's input (PREREGISTRATION § Blinded grading).")


if __name__ == "__main__":
    sys.exit(main())