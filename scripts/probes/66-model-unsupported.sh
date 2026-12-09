#!/usr/bin/env bash
# 66-model-unsupported.sh. Does a checkpoint this engine can NEVER load say so, once,
# in a shape that stops retries?
#
# Why (AGENTS.md invariant 2, "the surface never claims more than the engine delivered"):
# measured 12-09 with openclaw on this host as the consumer. Its provider listed
# `mlx-community/Qwen3.6-35B-A3B-MTP-4bit` (an MTP DRAFTER-only checkpoint: 46 tensors,
# fc/norm heads, zero target-layer weights) because the model scanner counts weights on
# disk. The first real turn failed at the upstream factory
# (`ModelFactoryError.unsupportedModelType`, "Unsupported model type: qwen3_5_mtp"),
# fell through the handler catch-alls to `503 overloaded_error` "Engine unavailable" —
# a retry code — and openclaw repeated the identical load 8 times before surfacing
# "temporarily overloaded". The wire also kept advertising the row as `state:"ready"`.
# The fix: the refusal answers 400 `model_unsupported` naming the cause, is memoized
# per process (`EnginePool.unsupportedLoads`), and the `/v1/models` row flips to
# `state:"unsupported"`. Offline arms: `ModelUnsupportedLoadTests`.
#
# Arms, weight-free and self-contained (no hub download, no real checkpoint): a fake
# hub-encoded snapshot dir under OCOREAI_MODELS_DIR whose config.json declares an
# impossible model_type. The refusal lands at the factory before any weights read.
#   A1 the row is listed `ready` before any attempt (disk truth — the premise, not a claim),
#   A2 the turn answers 400 (NOT 503) with error_code model_unsupported + the factory's words,
#   A3 the row reads `unsupported` afterwards (list AND retrieve),
#   A4 the second turn pays ~0 work: same 400, and the server attempted the load exactly once.
#
# Run: bash scripts/probes/66-model-unsupported.sh

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_lib.sh
source "$HERE/_lib.sh"
PROBE_NAME="model-unsupported"

SCRATCH="$(mktemp -d -t ocoreai-probe66-XXXXXX)"
probe_atexit "rm -rf '$SCRATCH'"

# A hub-encoded snapshot dir the scanner will list as `probe66/refused-arch`. The
# tokenizer files keep any tokenizer-first lane from failing for its own reason before
# the factory ever reads model_type; the dummy safetensors is never opened — the
# refusal is by config. (File set proven against a live server 12-09: this shape is
# what reached `Unsupported model type:` on the absolute-path lane.)
SNAP="$SCRATCH/models/huggingface/models--probe66--refused-arch/snapshots/pin0000000"
mkdir -p "$SNAP"
cat > "$SNAP/config.json" <<'JSON'
{
  "model_type": "definitely_not_a_real_arch_9x7",
  "hidden_size": 16,
  "intermediate_size": 32,
  "num_hidden_layers": 1,
  "num_attention_heads": 2,
  "num_key_value_heads": 2,
  "tie_word_embeddings": true,
  "vocab_size": 2
}
JSON
cat > "$SNAP/tokenizer.json" <<'JSON'
{
  "version": "1.0", "truncation": null, "padding": null, "added_tokens": [],
  "normalizer": null, "pre_tokenizer": {"type": "Whitespace"},
  "post_processor": null, "decoder": null,
  "model": {"type": "WordPiece", "vocab": {"[UNK]": 0}, "unk_token": "[UNK]",
            "continuing_subword_prefix": "", "max_input_chars_per_word": 100}
}
JSON
printf '{"model_type":"definitely_not_a_real_arch_9x7"}' > "$SNAP/tokenizer_config.json"
head -c 64 /dev/urandom > "$SNAP/model.safetensors"

export OCOREAI_MODELS_DIR="$SCRATCH/models"
MODEL_ID="probe66/refused-arch"
probe_note "fake refused checkpoint at $SNAP (OCOREAI_MODELS_DIR=$OCOREAI_MODELS_DIR)"

probe_boot

probe_api GET /v1/capabilities
BACKEND="$(probe_json "$PROBE_BODY" 'engineBackend')"
if [ "$BACKEND" = "scripted" ]; then
  probe_fail "engineBackend=scripted — the scripted lane never attempts a real load;" \
    "this probe's arms need the MLX factory. Unset OCOREAI_SCRIPTED_ENGINE."
  probe_summary "$PROBE_NAME"
fi

# A1 — the premise: the scanner counts weights on disk, so the row exists before any
# attempt. (This arm's `ready` is the claim the rest of the probe convicts.)
probe_api GET /v1/models
STATE0="$(printf '%s' "$PROBE_BODY" | python3 -I -c '
import json, sys
for m in json.load(sys.stdin).get("data", []):
    if m.get("id") == "'"$MODEL_ID"'":
        print(m.get("state", ""))
        break
')" || STATE0=""
if [ "$STATE0" = "ready" ]; then
  probe_ok "A1 premise: row $MODEL_ID lists state=ready on weights-on-disk alone"
elif [ -z "$STATE0" ]; then
  probe_fail "A1 premise: $MODEL_ID is not in /v1/models at all — the scanner does not" \
    "list the fake dir, so the refusal arms below cannot run; premise red, not A2-A4"
  probe_summary "$PROBE_NAME"
else
  probe_fail "A1 premise: state=$STATE0 before any request — the row never got to claim" \
    "ready; nothing below measures the fix"
  probe_summary "$PROBE_NAME"
fi

# A2 — the refusal reaches the wire as a permanent client error, naming its cause.
BODY="{\"model\":\"$MODEL_ID\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"max_tokens\":4,\"stream\":false}"
probe_api POST /v1/chat/completions "$BODY"
if [ "$PROBE_STATUS" != "400" ]; then
  probe_fail "A2 first turn answered HTTP=$PROBE_STATUS, not 400 — the refusal is wearing" \
    "a retry code again (12-09 measured 503 → openclaw retried 8x). Body: $PROBE_BODY"
  probe_summary "$PROBE_NAME"
fi
CODE="$(probe_json "$PROBE_BODY" 'error.error_code')"
MSG="$(probe_json "$PROBE_BODY" 'error.message')"
REASON="$(probe_json "$PROBE_BODY" 'error.reason')"
PARAM="$(probe_json "$PROBE_BODY" 'error.param')"
ETYPE="$(probe_json "$PROBE_BODY" 'error.type')"
case "$CODE" in
  model_unsupported) probe_ok "A2 error_code=model_unsupported (not overloaded, not a bare 400)" ;;
  *) probe_fail "A2 error_code='${CODE:-<absent>}' — the refusal is not branchable as permanent"
     probe_summary "$PROBE_NAME" ;;
esac
case "$REASON" in
  *"definitely_not_a_real_arch_9x7"*) probe_ok "A2 reason names the refused model_type in the factory's own words" ;;
  *) probe_fail "A2 reason='${REASON:-<absent>}' — the upstream's sentence did not reach the client"
     probe_summary "$PROBE_NAME" ;;
esac
case "$MSG" in
  *"$MODEL_ID"*) probe_ok "A2 message names the requested id (the client repairs against it)" ;;
  *) probe_fail "A2 message omits the id: $MSG" ;;
esac
if [ "$PARAM" = "model" ] && [ "$ETYPE" = "invalid_request_error" ]; then
  probe_ok "A2 param=model, type=invalid_request_error (sglang's retrieve-refusal shape)"
else
  probe_fail "A2 envelope shape: param='${PARAM:-<absent>}' type='${ETYPE:-<absent>}'" \
    "— expected model / invalid_request_error"
fi

# A3 — the row stops advertising a model the engine has refused, on both faces.
probe_api GET /v1/models
STATE1="$(printf '%s' "$PROBE_BODY" | python3 -I -c '
import json, sys
for m in json.load(sys.stdin).get("data", []):
    if m.get("id") == "'"$MODEL_ID"'":
        print(m.get("state", ""))
        break
')" || STATE1=""
if [ "$STATE1" = "unsupported" ]; then
  probe_ok "A3 list row flipped ready → unsupported after the refusal"
else
  probe_fail "A3 list row state='${STATE1:-<absent>}' — a harness budgeting off /v1/models" \
    "would still pick this id and pay the refusal"
fi
probe_api GET "/v1/models/$MODEL_ID"
RSTATE="$(probe_json "$PROBE_BODY" 'state')"
if [ "$RSTATE" = "unsupported" ]; then
  probe_ok "A3 retrieve card says unsupported too"
else
  probe_fail "A3 retrieve state='${RSTATE:-<absent>}' — the two faces disagree"
fi

# A4 — the memo: the second refusal costs no second load. `Loading model:` is the pool's
# own line per attempt; exactly one across the two turns is the fail-fast proof.
LOADS="$(grep -c "Loading model: $MODEL_ID" "$PROBE_LOG" || true)"
probe_api POST /v1/chat/completions "$BODY"
LOADS2="$(grep -c "Loading model: $MODEL_ID" "$PROBE_LOG" || true)"
if [ "$PROBE_STATUS" = "400" ] && [ "$LOADS" = "$LOADS2" ] && [ "$LOADS" = "1" ]; then
  probe_ok "A4 second turn: same 400, load attempts stayed at $LOADS — memoized, not retried"
else
  probe_fail "A4 attempts $LOADS → $LOADS2 across the second turn (HTTP=$PROBE_STATUS) —" \
    "the memo is not short-circuiting, every retry re-buys the load"
fi

probe_summary "$PROBE_NAME"
