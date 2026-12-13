#!/usr/bin/env bash
# Benchmark runner — one model per run; benchmarks/METHODOLOGY.md is the spec.
# ENGINE=llama (default) | strata. Runs on the analysis host; the GPU box is only
# touched for read-only sampler/snapshots (plus, for strata, restarting the service).
set -euo pipefail

: "${URL:?usage: URL=http://host:8089 PI=user@host MODEL=<name> [ENGINE=llama|strata] ./run.sh}"
: "${PI:?usage: URL=http://host:8089 PI=user@host MODEL=<name> ./run.sh}"
: "${MODEL:?usage: URL=http://host:8089 PI=user@host MODEL=<name> ./run.sh}"

ENGINE=${ENGINE:-llama}
PP=${PP:-2048}
TG=${TG:-512}
RUNS=${RUNS:-3}
DEPTH=${DEPTH:-0 32768 65536 131072}
PREWARM_TIMEOUT=${PREWARM_TIMEOUT:-1800}
SAMPLER_INTERVAL=${SAMPLER_INTERVAL:-1}
BENCHY=${BENCHY:-llama-benchy}
MODEL_FILE=${MODEL_FILE:-}
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${OUT:-$HERE/../tmp/bench-${ENGINE}-${MODEL}-$(date +%Y%m%d-%H%M%S)}

mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
echo "artifacts: $OUT (engine=$ENGINE)"

ln -sfn "$OUT" "$HERE/../tmp/bench-latest"

case "$ENGINE" in
  llama)
    TOKENIZER=${TOKENIZER:-Qwen/Qwen3.8-27B}
    SVC=""
    ;;
  strata)
    # the Qwen4 HF repo keeps its fast tokenizer in tokenizer-compat/ — benchy needs the file locally
    TOKENIZER=${TOKENIZER:-$HERE/../tmp/qwen4-tokenizer/tokenizer.json}
    SVC="rustingstrata"
    # disk-read baseline reads the GGUF from the strata preset
    [ -n "$MODEL_FILE" ] || MODEL_FILE=$(ssh "$PI" "sed -n 's/^model[[:space:]]*=[[:space:]]*\"//;s/\".*//p' /etc/rustingstrata/models.toml 2>/dev/null | head -1" || true)
    ;;
  *) echo "unknown ENGINE=$ENGINE (llama|strata)" >&2; exit 1 ;;
esac

# benchy posts {base-url}/chat/completions: llama-server serves that bare, strata only under /v1
API_URL=$URL
[ "$ENGINE" = strata ] && API_URL=${URL%/}/v1

# a wrong tokenizer id silently falls back to gpt2 and the numbers are junk — fail fast
if [ "$ENGINE" = strata ] && [ ! -f "$TOKENIZER" ]; then
  echo "tokenizer not found: $TOKENIZER" >&2
  echo "fetch once: mkdir -p '$(dirname "$TOKENIZER")' && curl -L -o '$TOKENIZER' https://huggingface.co/Qwen/Qwen4-35B-A3B/resolve/main/tokenizer-compat/tokenizer.json" >&2
  exit 1
fi

# O_DIRECT so the page cache cannot inflate the result
if [ -n "$MODEL_FILE" ]; then
  echo "== disk read baseline: 2 GiB O_DIRECT from $MODEL_FILE"
  mibs=$(ssh "$PI" "f='$MODEL_FILE'; t0=\$(date +%s%3N); dd if=\"\$f\" of=/dev/null bs=1M iflag=direct count=2048 >/dev/null 2>&1; t1=\$(date +%s%3N); awk -v a=\$t0 -v b=\$t1 'BEGIN{ if (b>a) printf \"%.1f\", 2048000/(b-a); else print \"NA\" }'")
  echo "disk_read_mibs: ${mibs:-NA} (2 GiB O_DIRECT sequential from $MODEL_FILE)" > "$OUT/disk-read.txt"
  echo "  ${mibs:-NA} MiB/s"
else
  echo "disk_read_mibs: skipped (MODEL_FILE unset/empty)" > "$OUT/disk-read.txt"
fi

if [ "$ENGINE" = strata ]; then
  # restart picks up the current models.toml and runs ExecStartPre cache eviction;
  # the model itself lazy-loads on first request
  ssh "$PI" "sudo systemctl restart $SVC"
  for _ in $(seq 1 15); do ssh "$PI" "systemctl is-active --quiet $SVC" && break; sleep 2; done
  ssh "$PI" "systemctl is-active $SVC" 2>/dev/null | grep -q active || { echo "strata service failed to start" >&2; exit 1; }
else
  code=$(curl -s -o /dev/null -w '%{http_code}' "$URL/health" || true)
  [ "$code" = 200 ] || { echo "endpoint not healthy: HTTP $code ($URL/health)" >&2; exit 1; }
fi

# anchors the journalctl --since window below
PI_START=$(ssh "$PI" date +%s)

{
  if [ "$ENGINE" = strata ]; then
    ssh "$PI" 'rustingstrata --version 2>&1 | head -3'
    ssh "$PI" 'dpkg-query -W rustingstrata-vulkan 2>/dev/null || echo "dpkg: rustingstrata-vulkan not found"'
  else
    ssh "$PI" 'llama-server --version 2>&1 | head -3'
    ssh "$PI" 'dpkg-query -W llama-cpp-vulkan 2>/dev/null || echo "dpkg: llama-cpp-vulkan not found"'
  fi
  ssh "$PI" 'uname -r'
} > "$OUT/versions.txt" 2>&1

ssh "$PI" "bash -s -- csv $SAMPLER_INTERVAL" < "$HERE/sampler.sh" \
  > "$OUT/sampler.csv" 2> "$OUT/sampler.err" &
SAMPLER=$!
trap 'kill $SAMPLER 2>/dev/null || true' EXIT

ssh "$PI" "bash -s -- snapshot" < "$HERE/sampler.sh" > "$OUT/power-state.before.txt"

# poll until the first request succeeds — elapsed here is the model load time.
# --max-time caps a single attempt so a hung strata load cannot block past the budget.
echo "== $MODEL ($ENGINE): pre-warm (load budget ${PREWARM_TIMEOUT}s)"
t0=$SECONDS
deadline=$((t0 + PREWARM_TIMEOUT))
while :; do
  code=$(curl -s --max-time "$PREWARM_TIMEOUT" -o /dev/null -w '%{http_code}' "$URL/v1/chat/completions" \
    -H 'Content-Type: application/json' \
    -d "{\"model\": \"$MODEL\", \"messages\": [{\"role\": \"user\", \"content\": \"hi\"}], \"max_tokens\": 1}")
  [ "$code" = 200 ] && break
  [ "$SECONDS" -ge "$deadline" ] && { echo "pre-warm: timeout (last HTTP $code)" >&2; exit 1; }
  sleep 2
done
echo "load_s: $((SECONDS - t0))" > "$OUT/load-time.txt"

curl -s "$URL/v1/models" > "$OUT/served-models.json" 2>/dev/null || echo "{}" > "$OUT/served-models.json"
curl -s "$URL/metrics" > "$OUT/metrics.frontend.before" 2>/dev/null || echo "# no /metrics on this engine" > "$OUT/metrics.frontend.before"

# llama.cpp MTP counters live on the model backend's /metrics, port assigned per load
BACKEND_PORT=""
if [ "$ENGINE" = llama ]; then
  BACKEND_PORT=$(jq -r --arg m "$MODEL" '.data[]? | select(.id == $m) | .status.args | .[index("--port") + 1]' "$OUT/served-models.json" 2>/dev/null || true)
  if [ -n "$BACKEND_PORT" ] && [ "$BACKEND_PORT" != null ]; then
    ssh "$PI" "curl -s -m 10 http://127.0.0.1:$BACKEND_PORT/metrics" > "$OUT/metrics.backend.before"
  else
    echo "WARNING: backend port not found in served-models.json — no MTP metrics this run" >&2
    : > "$OUT/metrics.backend.before"
  fi
fi

# one invocation for the whole ladder; --depth unquoted on purpose (space-separated)
"$BENCHY" --base-url "$API_URL" --model "$MODEL" --tokenizer "$TOKENIZER" \
  --pp "$PP" --tg "$TG" --depth $DEPTH --runs "$RUNS" \
  --latency-mode generation --no-cache \
  --save-result "$OUT/result.json" --format json 2>&1 | tee "$OUT/result.log"
curl -s "$URL/metrics" > "$OUT/metrics.frontend.after" 2>/dev/null || echo "# no /metrics on this engine" > "$OUT/metrics.frontend.after"
if [ "$ENGINE" = llama ] && [ -n "$BACKEND_PORT" ] && [ "$BACKEND_PORT" != null ]; then
  ssh "$PI" "curl -s -m 10 http://127.0.0.1:$BACKEND_PORT/metrics" > "$OUT/metrics.backend.after"
fi

# strata has no backend /metrics — acceptance comes from the journal
if [ "$ENGINE" = strata ]; then
  raw=$(ssh "$PI" "journalctl -u $SVC --since @$PI_START -o cat --no-pager 2>/dev/null | grep -E 'MTP drafts accepted [0-9]+/[0-9]+' || true")
  if [ -n "$raw" ]; then
    echo "$raw" | awk '{for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\/[0-9]+$/) {split($i, xy, "/"); a += xy[1]; b += xy[2]}} END {printf "drafted %d, accepted %d (%.1f%%), journal-aggregated over the session\n", b, a, 100 * a / b}' > "$OUT/mtp-acceptance.txt"
  else
    echo "no 'MTP drafts accepted X/Y' lines in the journal window (lean arm, or format changed — check journalctl -u $SVC)" > "$OUT/mtp-acceptance.txt"
  fi
else
  mval() { sed -n "s/^$2 //p" "$1" | tail -1; }
  awk -v bd="$(mval "$OUT/metrics.backend.before" llamacpp:spec_decode_num_draft_tokens_total 2>/dev/null)" \
      -v ad="$(mval "$OUT/metrics.backend.after" llamacpp:spec_decode_num_draft_tokens_total 2>/dev/null)" \
      -v ba="$(mval "$OUT/metrics.backend.before" llamacpp:spec_decode_num_accepted_tokens_total 2>/dev/null)" \
      -v aa="$(mval "$OUT/metrics.backend.after" llamacpp:spec_decode_num_accepted_tokens_total 2>/dev/null)" \
      -v bs="$(mval "$OUT/metrics.backend.before" llamacpp:spec_decode_num_drafts_total 2>/dev/null)" \
      -v as="$(mval "$OUT/metrics.backend.after" llamacpp:spec_decode_num_drafts_total 2>/dev/null)" 'BEGIN {
    bd+=0; ad+=0; ba+=0; aa+=0; bs+=0; as+=0
    dd = ad - bd; da = aa - ba
    if (dd > 0) printf "drafted %d, accepted %d (%.1f%%), %d verification steps\n", dd, da, 100 * da / dd, as - bs
    else print "no spec-decode activity in this run (drafted 0)"
  }' > "$OUT/mtp-acceptance.txt"
fi
echo "MTP acceptance: $(cat "$OUT/mtp-acceptance.txt")"

kill $SAMPLER 2>/dev/null || true
wait $SAMPLER 2>/dev/null || true
ssh "$PI" "bash -s -- snapshot" < "$HERE/sampler.sh" > "$OUT/power-state.after.txt"

{
  echo "# kernel log since pi-epoch $PI_START (captured $(date -Is))"
  ssh "$PI" "journalctl -k --since @$PI_START --no-pager" 2>&1 || echo "# journal capture FAILED"
} > "$OUT/kernel-log.txt"

"$HERE/report.sh" "$OUT" > "$OUT/report.txt" 2>&1 || echo "report.sh failed — see $OUT/report.txt" >&2
cat "$OUT/report.txt"
trap - EXIT

echo "done. Wedge gate: gpu_reset_events must match in power-state.{before,after}.txt"
echo "RESULTS.md is written by hand from $OUT — never by the runner."