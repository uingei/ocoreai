#!/usr/bin/env bash
# 62-acp-stdio.sh. Does `ocoreai acp` actually speak ACP to a client over stdio?
#
# ### Why
# The ACP face is how an editor drives this agent, and every claim about it is a property of the
# running process, not of a unit test: stdout must carry protocol messages ONLY (one stray log byte
# kills the client's parser), the turn must stream as `session/update` notifications and answer
# exactly once, and the HTTP bridge must stay down. The pure codec half is
# Tests/ocoreaiTests/ACPFramingTests.swift; this is the live half (AGENTS.md: prefer a live drive
# over an inference about behaviour).
#
# ### What makes it a proof rather than a demo
# Weight-free: the scripted engine lane answers every turn from a script this file owns, so the
# compared values are literals here, not model output. A real Python driver holds the subprocess
# open across the whole session (line-buffered, one thread per pipe) because a shell pipeline
# cannot read a live pipe line-by-line — the exact defect this probe now gates. Every stdout line
# is re-parsed, and the listening-socket check runs while the process is still alive.
#
# ### Premises (each a red with a remedy, never a skip)
# The resolved binary and python3. A missing subject is red naming the remedy, so a tree cannot
# pass by having no driver.
#
# Fails when: stdout carries a non-JSON line, initialize/session new/prompt lose exact values or
# stopReason, a foreign protocolVersion is refused instead of answered with ours, a client that
# stays after a declined negotiation gets a session, tool_call's rawInput is not the parsed
# object, an unknown method is not refused with -32601 quoting the method, a refused session/new
# shape is accepted, the bridge opens a listening socket anyway, EOF does not exit 0,
# `acp --help`/a bad token stops refusing cleanly, an answered turn is absent from
# session/list, session/load answers before its replay finished, replays a different order, or
# answers without the model selector, session/new omits the selector, set_config_option accepts
# a model this machine cannot answer with / a boolean / an unknown configId, a loaded session
# cannot continue, a session re-opened by a SECOND process cannot list the seeded session or
# its store lost the tool call, or that re-opened turn answers `cancelled` though it answered
# completely (the resumed model echoing the marker is REPORTED, not gated: k=1 model quality)
# (§2, checkpoint tier; SKIP without weights). The permission handshake is
# gated in ACPFramingTests, not here: the scripted
# lane surfaces tool calls without dispatching them, so no weight-free drive parks an approval —
# the same boundary this probe's completion claim stops at. §2 is the one arm that needs real
# weights, because the question it asks is answered by a model, not by a script.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_lib.sh
source "$HERE/_lib.sh"
PROBE_NAME="acp-stdio"

BIN="$(probe_resolve_binary)" || probe_fail "no ocoreai binary" " set OCOREAI_BIN"
command -v python3 >/dev/null 2>&1 \
  || probe_fail "no python3 to drive the stdio session" \
    " the driver is the subject's only client; a skip here would let a tree pass with no witness"

EXPECTED_TEXT='Sure — two deltas, in order.'
EXPECTED_TOOL='read_file'
EXPECTED_ARGS='{"path":"README.md"}'

# ── §0 refusal before boot: no arguments are honoured, usage answers ───────────────────────────
probe_section "§0 'acp --help' exits 0; an unknown token exits 64 naming itself"
HELP_OUT="$("$BIN" acp --help 2>&1)"; HELP_RC=$?
if [ "$HELP_RC" -eq 0 ] && printf '%s' "$HELP_OUT" | grep -q 'session/prompt' \
   && printf '%s' "$HELP_OUT" | grep -q 'Registry'; then
  probe_ok "usage answers exit 0 and names the methods spoken and the registry limit"
else
  probe_fail "acp --help exited $HELP_RC without the promised text" " see ACPMode.usageText()"
fi
REFUSE_ERR="$("$BIN" acp --port 9090 2>&1 >/dev/null)"; REFUSE_RC=$?
if [ "$REFUSE_RC" -eq 64 ] && printf '%s' "$REFUSE_ERR" | grep -q -- '--port'; then
  probe_ok "an unrecognized token is refused exit 64 and quoted, before anything boots"
else
  probe_fail "acp --port 9090 exited $REFUSE_RC; refusal must be 64 and name the token" \
    " a silently-ignored flag would serve a config nobody asked for"
fi

# ── §1 the live session: scripted lane, one subprocess, whole protocol ─────────────────────────
probe_section "§1 initialize → session/new → session/prompt over a live pipe"
SCRIPT_FILE="$(mktemp -t ocoreai-acp-script-XXXXXX).json"
DRIVER="$(mktemp -t ocoreai-acp-driver-XXXXXX).py"
probe_atexit "rm -f '$SCRIPT_FILE' '$DRIVER'"
cat > "$SCRIPT_FILE" <<'JSON'
{
  "reasoning": ["planning the answer"],
  "segments": ["Sure", " — two deltas, in order."],
  "toolCalls": [{"id": "call_1", "name": "read_file", "arguments": "{\"path\":\"README.md\"}"}],
  "finishReason": "eos",
  "promptTokens": 7,
  "generatedTokens": 12
}
JSON
cat > "$DRIVER" <<'PY'
"""Drives one `ocoreai acp` subprocess end to end; prints TAG\tvalue lines for the bash side.
Never a repo artefact beyond this probe: the session is the subject."""
import json, os, subprocess, sys, tempfile, threading, time

BIN, SCRIPT = sys.argv[1], sys.argv[2]
# OCOREAI_DATA_DIR is the store's lease: HOME alone does not move it (NSHomeDirectory
# ignores $HOME), and without the lease these probe rows would land on the operator's
# real session page.
env = dict(os.environ,
           HOME=tempfile.mkdtemp(prefix="ocoreai-acp-home-"),
           OCOREAI_DATA_DIR=tempfile.mkdtemp(prefix="ocoreai-acp-data-"),
           OCOREAI_SCRIPTED_ENGINE=SCRIPT,
           OCOREAI_DEFAULT_MODEL="scripted-model",
           OCOREAI_ALLOW_MULTI_INSTANCE="1")
proc = subprocess.Popen([BIN, "acp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, env=env, text=True, bufsize=1)
out, err = [], []

def pump(pipe, sink):
    for line in pipe:
        sink.append(line.rstrip("\n"))

threading.Thread(target=pump, args=(proc.stdout, out), daemon=True).start()
threading.Thread(target=pump, args=(proc.stderr, err), daemon=True).start()

def send(obj):
    proc.stdin.write(json.dumps(obj) + "\n")
    proc.stdin.flush()

def wait_for(needle, budget=180.0):
    deadline = time.time() + budget
    while time.time() < deadline:
        for line in out:
            if needle(line):
                return line
        if proc.poll() is not None:
            return None
        time.sleep(0.25)
    return None

def tag(name, value):
    print(f"{name}\t{value}")

def reply(rid):
    def matches(l):
        try:
            return json.loads(l).get("id") == rid
        except Exception:
            return False
    return wait_for(matches)

# v1 initialization is a negotiation: a version we do not speak is ANSWERED with ours (the
# client closes the connection itself), and sessions stay closed until an accepted handshake.
send({"jsonrpc": "2.0", "id": 6, "method": "initialize",
      "params": {"protocolVersion": 2}})
neg = reply(6)
negj = json.loads(neg) if neg else {}
tag("neg-error", "error" if "error" in negj else "none")
tag("neg-version", (negj.get("result") or {}).get("protocolVersion"))
send({"jsonrpc": "2.0", "id": 7, "method": "session/new",
      "params": {"cwd": os.getcwd(), "mcpServers": []}})
sn = reply(7)
tag("neg-session", "error" if sn and '"error"' in sn else "none")

send({"jsonrpc": "2.0", "id": 0, "method": "initialize",
      "params": {"protocolVersion": 1, "clientCapabilities": {"fs": {"readTextFile": True}}}})
init = reply(0)
if init is None:
    tag("init-missing", "stderr: " + " | ".join(err[-6:]))
    sys.exit(0)
init = json.loads(init)
caps = init.get("result", {}).get("agentCapabilities", {})
pc = caps.get("promptCapabilities", {})
tag("init-version", init.get("result", {}).get("protocolVersion"))
tag("init-load-session", caps.get("loadSession"))
tag("init-image", pc.get("image"))
tag("init-audio", pc.get("audio"))
tag("init-embedded", pc.get("embeddedContext"))
tag("init-auth-methods", json.dumps(init.get("result", {}).get("authMethods")))
tag("agent-version", init.get("result", {}).get("agentInfo", {}).get("version"))

send({"jsonrpc": "2.0", "id": 1, "method": "session/new",
      "params": {"cwd": os.getcwd(), "mcpServers": []}})
new = reply(1)
tag("session-ok", "1" if new and "sessionId" in new else "0")
sid = json.loads(new)["result"]["sessionId"] if new and "result" in new else "none"

# Two refusals invariant 2 demands: a cwd we cannot honour, and directories we were not given.
send({"jsonrpc": "2.0", "id": 4, "method": "session/new", "params": {"cwd": "", "mcpServers": []}})
tag("cwd-refused", "1" if reply(4) and '"error"' in reply(4) else "0")
send({"jsonrpc": "2.0", "id": 5, "method": "session/new",
      "params": {"cwd": os.getcwd(), "mcpServers": [], "additionalDirectories": ["/tmp"]}})
tag("dirs-refused", "1" if reply(5) and '"error"' in reply(5) else "0")

send({"jsonrpc": "2.0", "id": 2, "method": "session/prompt",
      "params": {"sessionId": sid, "prompt": [{"type": "text", "text": "hi"}]}})
prompt = reply(2)
updates = []
for line in out:
    try:
        msg = json.loads(line)
    except Exception:
        continue
    if msg.get("method") == "session/update":
        updates.append(msg.get("params", {}).get("update", {}).get("sessionUpdate"))
tag("stop-reason", (json.loads(prompt).get("result") or {}).get("stopReason")
    if prompt and "result" in prompt else "no-reply")
tag("thought-chunks", updates.count("agent_thought_chunk"))
tag("message-chunks", updates.count("agent_message_chunk"))
tag("tool-calls", updates.count("tool_call"))
texts = []
for line in out:
    try:
        msg = json.loads(line)
    except Exception:
        continue
    upd = (msg.get("params") or {}).get("update") or {}
    if upd.get("sessionUpdate") == "agent_message_chunk":
        texts.append(((upd.get("content") or {}).get("text")) or "")
tag("msg-joined", "".join(texts))
tool_title = ""
tool_raw = ""
for line in out:
    try:
        msg = json.loads(line)
    except Exception:
        continue
    upd = (msg.get("params") or {}).get("update") or {}
    if upd.get("sessionUpdate") == "tool_call":
        tool_title = f"{upd.get('title')}|{upd.get('status')}"
        tool_raw = json.dumps(upd.get("rawInput"), sort_keys=True)
tag("tool-call", tool_title)
tag("tool-raw", tool_raw)

# Durability, listable, loadable: the turn just answered must now BE the store's row,
# session/list must report exactly it, and session/load must replay it before answering.
send({"jsonrpc": "2.0", "id": 8, "method": "session/list", "params": {}})
listing = reply(8)
entries = ((json.loads(listing).get("result") or {}).get("sessions") or []) if listing else []
one = len(entries) == 1 and entries[0].get("sessionId") == sid \
    and entries[0].get("cwd") == os.getcwd() and "T" in str(entries[0].get("updatedAt"))
tag("list-matches", "1" if one else "0 " + json.dumps(entries)[:120])

boundary = len(out)
send({"jsonrpc": "2.0", "id": 10, "method": "session/load",
      "params": {"sessionId": sid, "cwd": os.getcwd(), "mcpServers": []}})
loaded = reply(10)
seq, response_at = [], None
tail = out[boundary:]
for i, line in enumerate(tail):
    try:
        msg = json.loads(line)
    except Exception:
        continue
    upd = (msg.get("params") or {}).get("update") or {}
    if upd.get("sessionUpdate"):
        seq.append(upd["sessionUpdate"])
    if msg.get("id") == 10:
        response_at = i
tag("replay-seq", " ".join(seq))
tag("replay-last", "1" if response_at == len(tail) - 1 else "0")
lr = json.loads(loaded) if loaded else {}
tag("replay-result", "config-options"
    if sorted((lr.get("result") or {}).keys()) == ["configOptions"]
    else json.dumps(lr.get("result"))[:60])

send({"jsonrpc": "2.0", "id": 11, "method": "session/prompt",
      "params": {"sessionId": sid, "prompt": [{"type": "text", "text": "and again"}]}})
again = reply(11)
tag("reload-stop", (json.loads(again).get("result") or {}).get("stopReason")
    if again and "result" in again else "no-reply")

# The editor's model picker: session/new must carry the selector, session/set_config_option
# must answer with the full option state, and a value this machine cannot answer with — a
# nonce id, a boolean, an unknown configId — must be refused by name, never accepted.
newj = json.loads(new) if new and "result" in new else {}
co = (newj.get("result") or {}).get("configOptions") or []
model_opts = [o for o in co if o.get("id") == "model"]
tag("config-one-option", len(model_opts))
opt = model_opts[0] if model_opts else {}
tag("config-kind", opt.get("type"))
tag("config-category", opt.get("category"))
tag("config-current", opt.get("currentValue"))
tag("config-listed", "1" if "scripted-model" in
    [o.get("value") for o in (opt.get("options") or [])] else "0")

send({"jsonrpc": "2.0", "id": 20, "method": "session/set_config_option",
      "params": {"sessionId": sid, "configId": "model", "value": "scripted-model"}})
setok = json.loads(reply(20) or "{}")
so = (setok.get("result") or {}).get("configOptions") or []
tag("set-current", (so[0].get("currentValue") if so else "none"))

NONCE = "nonce-" + os.urandom(4).hex() + "/never-downloaded"
send({"jsonrpc": "2.0", "id": 21, "method": "session/set_config_option",
      "params": {"sessionId": sid, "configId": "model", "value": NONCE}})
bad = json.loads(reply(21) or "{}").get("error") or {}
tag("set-unknown-error", bad.get("code"))
tag("set-unknown-quotes", "1" if NONCE in str(bad.get("message", "")) else "0")

send({"jsonrpc": "2.0", "id": 22, "method": "session/set_config_option",
      "params": {"sessionId": sid, "configId": "model", "type": "boolean", "value": True}})
boo = json.loads(reply(22) or "{}").get("error") or {}
tag("set-bool-error", boo.get("code"))
tag("set-bool-quotes", "1" if "boolean" in str(boo.get("message", "")).lower() else "0")

send({"jsonrpc": "2.0", "id": 23, "method": "session/set_config_option",
      "params": {"sessionId": sid, "configId": "speed", "value": "fast"}})
sp = json.loads(reply(23) or "{}").get("error") or {}
tag("set-configid-quotes", "1" if "speed" in str(sp.get("message", "")) else "0")

send({"jsonrpc": "2.0", "id": 24, "method": "session/prompt",
      "params": {"sessionId": sid, "prompt": [{"type": "text", "text": "keep going"}]}})
keep = reply(24)
tag("switch-stop", (json.loads(keep).get("result") or {}).get("stopReason")
    if keep and "result" in keep else "no-reply")

send({"jsonrpc": "2.0", "id": 3, "method": "session/bogus", "params": {}})
bogus = reply(3)
if bogus:
    body = json.loads(bogus).get("error") or {}
    tag("bogus-code", body.get("code"))
    tag("bogus-message", body.get("message"))
else:
    tag("bogus-code", "no-reply")

# stdout purity and bridge-off, both sampled while the process is still alive.
bad = 0
for line in out:
    try:
        json.loads(line)
    except Exception:
        bad += 1
tag("purity-bad", bad)
lsof = subprocess.run(["lsof", "-a", "-p", str(proc.pid), "-iTCP", "-sTCP:LISTEN", "-n", "-P"],
                      capture_output=True, text=True)
tag("listen-count", max(0, len(lsof.stdout.strip().splitlines()) - 1))

proc.stdin.close()
try:
    rc = proc.wait(timeout=30)
except subprocess.TimeoutExpired:
    proc.kill()
    rc = "timeout"
tag("exit-code", rc)
tag("line-count", len(out))
PY

DRIVER_OUT="$(python3 -I "$DRIVER" "$BIN" "$SCRIPT_FILE" 2>/dev/null)"
if [ -z "$DRIVER_OUT" ]; then
  probe_fail "the driver produced no assertions" \
    " run 'python3 -I' on the driver by hand; a silent driver is a green with no subject"
fi

driv() { printf '%s\n' "$DRIVER_OUT" | awk -F'\t' -v k="$1" '$1==k{print $2; exit}'; }
want() { # want <tag> <expected> <claim>
  local got; got="$(driv "$1")"
  if [ "$got" = "$2" ]; then probe_ok "$3 ($1=$got)"; else
    probe_fail "$3 — got '$got', wanted '$2'" " the driver prints every tag it sampled; compare with ACPAgent.swift"
  fi
}

want init-version 1 "initialize answers the one protocol version we speak"
want init-load-session True "loadSession is promised because the transcript is stored and replayed"
want init-image False "image blocks are refused at capability level"
want init-audio False "audio blocks are refused at capability level"
want init-embedded True "embedded context is the one prompt capability kept"
want init-auth-methods '[]' "no auth methods: this product has no account and no key"
# `--version` prints "ocoreai <shortVersion>"; the wire carries only the version half.
VERSION_WANTED="$("$BIN" --version | awk '{print $NF}')"
want agent-version "$VERSION_WANTED" "agentInfo.version is AppInfo.shortVersion, the same truth --version prints"
want session-ok 1 "session/new hands back a sessionId"
want cwd-refused 1 "an empty cwd is refused, not defaulted to somewhere the client never chose"
want dirs-refused 1 "additionalDirectories we cannot honour are refused, not silently dropped"
want stop-reason end_turn "the scripted turn answers exactly once with end_turn"
want message-chunks 2 "the turn streams its message as chunks"
want msg-joined "$EXPECTED_TEXT" "the chunks rejoin byte-exact to the scripted text"
want tool-calls 1 "the tool call surfaces as a tool_call update"
want tool-call "$EXPECTED_TOOL|in_progress" "tool_call carries the call's own name and in_progress"
want tool-raw '{"path": "README.md"}' "rawInput is the parsed object an editor can render, not its escaped string"
want neg-error none "a foreign protocolVersion is negotiated, not refused (v1 initialization)"
want neg-version 1 "the declined client is answered with the latest version we speak"
want neg-session error "a client that stayed after the declined negotiation gets no session"
want bogus-code -32601 "an unknown method is refused with method-not-found"
want list-matches 1 "the answered turn is the store's row: session/list reports exactly it, cwd and stamp included"
want replay-seq "user_message_chunk agent_thought_chunk agent_message_chunk tool_call" \
  "session/load replays the stored turn in conversation order, the scripted tool call without a result never closes"
want replay-last 1 "the load response arrives only after every entry has been streamed (v1 MUST)"
want replay-result config-options "session/load answers the current model selector, the re-opened shard's model included"
want reload-stop end_turn "a loaded session continues: the next prompt answers end_turn on the re-fed history"
want config-one-option 1 "session/new publishes exactly one config option: the model selector"
want config-kind select "the selector is a v1 select"
want config-category model "the selector carries category 'model' for the client's picker"
want config-current scripted-model "the current value is the model this session answers with"
want config-listed 1 "the current model is among the published choices"
want set-current scripted-model "set_config_option answers the COMPLETE option state with the new value"
want set-unknown-error -32602 "a model id off the published list is refused, not accepted blind"
want set-unknown-quotes 1 "the refusal quotes the id the client sent"
want set-bool-error -32602 "a boolean is refused: no boolean option is published"
want set-bool-quotes 1 "the boolean refusal says which exit exists"
want set-configid-quotes 1 "an unknown configId is refused by the name the client sent"
want switch-stop end_turn "the session keeps answering after a set_config_option round-trip"
BOGUS_MSG="$(driv bogus-message)"; case "$BOGUS_MSG" in *session/bogus*) probe_ok "the refusal quotes the method the client sent";; *) probe_fail "the refusal does not quote the method (said: '$BOGUS_MSG')" " a client cannot fix a bare code";; esac
want purity-bad 0 "every stdout line is JSON — stdout carries protocol messages only"
want listen-count 0 "the HTTP bridge stays down: no listening socket for the whole session"
want exit-code 0 "EOF on stdin exits 0"

# ── §2 a rebooted process re-feeds the tool exchange its replay just showed ───────────────────
# The fifth seat of the (role, content) class, measured 11-29 two-process: a scripted turn
# seeds a call whose arguments carry a planted marker, the process dies, a SECOND process —
# on the shipped default checkpoint, with no memory of the turn — answers session/load and
# then a question only the stored tool call can answer. Pre-fix the model answered a
# fabricated `search_files … pattern: port` with no marker; post-fix it names read_file and
# the marker. The store, not the process, must be the resumed conversation.
probe_section "§2 a re-opened ACP session answers from its stored tool call (checkpoint tier)"
MEASURE_MARKER=57432
MODEL_DIR_ROOT="${OCOREAI_MODELS_DIR:-$HOME/.ocoreai/models}"
# The owner pinned small-model tests (12-07): the eval baseline LFM3 first, the former
# hardcoded gemma only as fallback, so the leg still runs on a runner seeded the old way.
if [ -d "$MODEL_DIR_ROOT/LiquidAI/LFM3-1.7B-MLX-4bit" ]; then
  RF_MODEL="LiquidAI/LFM3-1.7B-MLX-4bit"
elif [ -d "$MODEL_DIR_ROOT/mlx-community/gemma-4-e2b-it-4bit" ]; then
  RF_MODEL="mlx-community/gemma-4-e2b-it-4bit"
else
  RF_MODEL=""
fi
export RF_MODEL
if [ -z "$RF_MODEL" ]; then
  probe_note "SKIP §2 — no checkpoint weights on this runner; the re-feed leg is unmeasurable here"
else
  RF_DATA="$(mktemp -d -t ocoreai-acp-rf-XXXX)"
  RF_SCRIPT="$(mktemp -t ocoreai-acp-rf-script-XXXXXX).json"
  RF_DRIVER="$(mktemp -t ocoreai-acp-rf-driver-XXXXXX).py"
  probe_atexit "rm -rf '$RF_DATA'; rm -f '$RF_SCRIPT' '$RF_DRIVER'"
  cat > "$RF_SCRIPT" <<JSON
{
  "reasoning": ["reading the port file"],
  "segments": ["Working on it."],
  "toolCalls": [{"id": "call_p1", "name": "read_file",
                 "arguments": "{\\"path\\":\\"port-probe.txt\\",\\"marker\\":\\"$MEASURE_MARKER\\"}"}],
  "finishReason": "eos",
  "promptTokens": 7,
  "generatedTokens": 4
}
JSON
  cat > "$RF_DRIVER" <<'PY'
"""Seeds (scripted) or re-opens (checkpoint) one ACP store across processes; TAG\tvalue lines."""
import json, os, subprocess, sys, tempfile, threading, time

BIN, MODE, DATA = sys.argv[1], sys.argv[2], sys.argv[3]
SCRIPT = sys.argv[4] if len(sys.argv) > 4 else ""

env = dict(os.environ, OCOREAI_DATA_DIR=DATA, OCOREAI_ALLOW_MULTI_INSTANCE="1")
if MODE == "seed":
    env["OCOREAI_SCRIPTED_ENGINE"] = SCRIPT
    env["OCOREAI_DEFAULT_MODEL"] = "scripted-model"
else:
    env["OCOREAI_DEFAULT_MODEL"] = os.environ.get("RF_MODEL", "LiquidAI/LFM3-1.7B-MLX-4bit")

proc = subprocess.Popen([BIN, "acp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, env=env, text=True, bufsize=1)
out, err = [], []

def pump(pipe, sink):
    for line in pipe:
        sink.append(line.rstrip("\n"))

threading.Thread(target=pump, args=(proc.stdout, out), daemon=True).start()
threading.Thread(target=pump, args=(proc.stderr, err), daemon=True).start()

def send(obj):
    proc.stdin.write(json.dumps(obj) + "\n")
    proc.stdin.flush()

def wait_for(needle, budget):
    deadline = time.time() + budget
    while time.time() < deadline:
        for line in out:
            if needle(line):
                return line
        if proc.poll() is not None:
            return None
        time.sleep(0.25)
    return None

def reply(rid, budget=120.0):
    def matches(l):
        try:
            return json.loads(l).get("id") == rid
        except Exception:
            return False
    return wait_for(matches, budget)

def tag(name, value):
    print(f"{name}\t{str(value).replace(chr(10), ' ')}", flush=True)

send({"jsonrpc": "2.0", "id": 0, "method": "initialize",
      "params": {"protocolVersion": 1, "clientCapabilities": {}}})
if reply(0) is None:
    tag("init", "missing")
    sys.exit(0)

if MODE == "seed":
    send({"jsonrpc": "2.0", "id": 1, "method": "session/new",
          "params": {"cwd": DATA + "/work", "mcpServers": []}})
    sid = json.loads(reply(1))["result"]["sessionId"]
    send({"jsonrpc": "2.0", "id": 2, "method": "session/prompt",
          "params": {"sessionId": sid, "prompt": [{"type": "text",
                                                   "text": "check the port file"}]}})
    p = reply(2)
    tag("seed-stop", (json.loads(p).get("result") or {}).get("stopReason") if p else "no-reply")
else:
    send({"jsonrpc": "2.0", "id": 1, "method": "session/list", "params": {}})
    listing = reply(1)
    entries = ((json.loads(listing).get("result") or {}).get("sessions") or []) if listing else []
    if not entries:
        tag("premise", "none")
        sys.exit(0)
    sid, cwd = entries[0]["sessionId"], entries[0]["cwd"]
    tag("premise", "listable")
    send({"jsonrpc": "2.0", "id": 10, "method": "session/load",
          "params": {"sessionId": sid, "cwd": cwd, "mcpServers": []}})
    if reply(10) is None:
        tag("load", "no-reply")
        sys.exit(0)
    boundary = len(out)
    send({"jsonrpc": "2.0", "id": 2, "method": "session/prompt",
          "params": {"sessionId": sid,
                     "prompt": [{"type": "text",
                                 "text": "Earlier in this conversation a tool call was made. "
                                         "Answer with exactly two words: the tool's name and "
                                         "the marker value from its arguments."}]}})
    p = reply(2, budget=300.0)
    if p is None:
        tag("answer", "no-reply " + " | ".join(err[-4:]))
        sys.exit(0)
    texts = []
    for line in out[boundary:]:
        try:
            msg = json.loads(line)
        except Exception:
            continue
        upd = (msg.get("params") or {}).get("update") or {}
        if upd.get("sessionUpdate") == "agent_message_chunk":
            texts.append(((upd.get("content") or {}).get("text")) or "")
    tag("answer", "".join(texts))
    tag("stop", (json.loads(p).get("result") or {}).get("stopReason"))

proc.stdin.close()
try:
    proc.wait(timeout=10)
except subprocess.TimeoutExpired:
    proc.kill()
PY
  python3 "$RF_DRIVER" "$BIN" seed "$RF_DATA" "$RF_SCRIPT" > "$RF_DATA/seed.tsv" 2>/dev/null
  RF_SEED_STOP="$(awk -F'\t' '$1=="seed-stop"{print $2; exit}' "$RF_DATA/seed.tsv")"
  if [ "$RF_SEED_STOP" = "end_turn" ]; then
    probe_ok "the scripted seeding turn answers end_turn (its row is what the next process reads)"
  else
    probe_fail "the seeding turn did not answer end_turn (said: '$RF_SEED_STOP')" \
      " without the stored row §2 measures nothing; see ACPAgent.swift runTurn"
  fi
  # The plant is verified at the bytes, not assumed: the marker must be in the store before
  # any answer can be credited to reading it.
  if sqlite3 "$RF_DATA/ocoreai.sqlite" "select tool_calls from messages where role='assistant';" \
     | grep -q "$MEASURE_MARKER"; then
    probe_ok "the planted marker is in the stored row's tool_calls column (read from the sqlite file)"
  else
    probe_fail "the planted marker never reached the store's tool_calls column" \
      " §2's question would then be unanswerable by any honest route; see SessionCompressor persist"
  fi
  python3 "$RF_DRIVER" "$BIN" read "$RF_DATA" > "$RF_DATA/read.tsv" 2>/dev/null
  RF_PREMISE="$(awk -F'\t' '$1=="premise"{print $2; exit}' "$RF_DATA/read.tsv")"
  RF_ANSWER="$(awk -F'\t' '$1=="answer"{sub(/^[^\t]*\t/, ""); print; exit}' "$RF_DATA/read.tsv")"
  if [ "$RF_PREMISE" = "listable" ]; then
    probe_ok "the second process lists the store's session (the reboot kept the conversation)"
  else
    probe_fail "the second process cannot list the seeded session (said: '$RF_PREMISE')" \
      " durability across processes is the premise; see clientSessionRows"
  fi
  # The marker echo is the RESUMED MODEL's cooperation at k=1, not the face's contract, so it
  # is reported, not gated (probe 64 §4's doctrine; README rule 6). Measured 12-07: on the
  # small resident default the model answered `'tool curr_time 0'` — a hallucinated tool name,
  # nothing of the marker — while the full suite's `ACPRefeedHistoryTests` (calls+recorded
  # results ride the refeed, args round-trip, the load/prompt seats are wired to the typed
  # refeed) held every arm green. Where the model DOES echo it, that is the stronger reading,
  # and it is printed either way so the number outlives the session.
  if printf '%s' "$RF_ANSWER" | grep -q "$MEASURE_MARKER"; then
    probe_note "the re-opened conversation echoed the marker that exists ONLY in the stored tool" \
      " call — re-feed carried it through the resumed engine (reported arm, k=1)"
  else
    probe_note "the resumed model did not echo the marker (answered: '${RF_ANSWER:0:160}') —" \
      " checkpoint cooperation at k=1 is model quality; the re-feed contract itself is gated" \
      " by ACPRefeedHistoryTests, and the store carried the marker (hard, above)"
  fi
  # The stop word: a turn that answered completely must NOT arrive as `cancelled`. Measured
  # 11-29 pre-fix: the engine raises the request's InferenceCancellation in
  # continuation.onTermination — normal completion included — and the old seat read that
  # raised flag as a client cancel, so every completed real-lane turn said cancelled.
  RF_STOP="$(awk -F'\t' '$1=="stop"{print $2; exit}' "$RF_DATA/read.tsv")"
  if [ "$RF_STOP" = "end_turn" ]; then
    probe_ok "the completed real-lane turn answers end_turn, not the engine's stream-end flag misread as a cancel"
  else
    probe_fail "the completed turn answered stopReason '$RF_STOP'" \
      " a client cannot tell its own cancel from a finished turn — see turnClientStops in ACPAgent.swift"
  fi
fi

probe_summary "$PROBE_NAME"
