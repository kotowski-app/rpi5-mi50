#!/usr/bin/env bash
# Full benchmark session: every model in MODELS, sequentially, via run.sh — no agent
# needed between runs. Wraps run.sh with phase logging, a cooling wait between runs
# (hottest sensor <= COOLDOWN_TEMP), and fail-fast: any failed run aborts the session.
# Shape env vars (PP/TG/RUNS/DEPTH/...) pass through to run.sh automatically.
# Usage:
#   URL=http://host:8089 PI=user@host [ENGINE=llama|strata] [MODELS="arm1 arm2"] ./benchmarks/session.sh
#   ./benchmarks/session.sh status
# Launch detached:  nohup ./benchmarks/session.sh > /dev/null 2>&1 &
# Check in:         ./benchmarks/session.sh status   or   tail -f tmp/bench-session-latest.log
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)

if [ "${1:-}" = status ]; then
  echo "== session log (last 15 lines) =="
  tail -15 "$HERE/../tmp/bench-session-latest.log" 2>/dev/null || echo "no session yet"
  r=$(readlink "$HERE/../tmp/bench-latest" 2>/dev/null || true)
  echo "== bench-latest -> ${r:-none}"
  if [ -n "$r" ] && [ -s "$r/report.txt" ]; then
    echo "== last finished run: wedge gate =="
    sed -n '/-- wedge gate/,+4p' "$r/report.txt"
  fi
  exit 0
fi

: "${URL:?usage: URL=http://host:8089 PI=user@host [ENGINE=llama|strata] [MODELS='arm1 arm2'] ./session.sh}"
: "${PI:?usage: URL=http://host:8089 PI=user@host [ENGINE=llama|strata] [MODELS='arm1 arm2'] ./session.sh}"
ENGINE=${ENGINE:-llama}
export ENGINE
if [ -z "${MODELS:-}" ]; then
  if [ "$ENGINE" = strata ]; then
    # served name = model file stem without .gguf and without a split-model suffix.
    # One arm per session: MTP vs lean is `mtp` in models.toml — flip it and re-run.
    MODELS="Qwen4-35B-A3B-UD-IQ4_XS"
  else
    MODELS="Qwen3.8-27B-Q4_1 Qwen3.8-27B-Q4_1-lean"
  fi
fi
COOLDOWN_TEMP=${COOLDOWN_TEMP:-40000}   # mC; gate on the HOTTEST sensor (conservative)
COOLDOWN_MAX_MIN=${COOLDOWN_MAX_MIN:-90}

LOG="$HERE/../tmp/bench-session-$(date +%Y%m%d-%H%M%S).log"
ln -sfn "$(basename "$LOG")" "$HERE/../tmp/bench-session-latest.log"
log() { echo "$(date -Is) $*" | tee -a "$LOG"; }

# Max of all card temp sensors — no label logic needed for a cooling gate.
max_temp() {
  ssh -o BatchMode=yes -o ConnectTimeout=10 "$PI" \
    'd=$(for x in /sys/class/drm/card*/device; do [ -e "$x/mem_info_vram_total" ] && { echo "$x"; break; }; done); cat "$d"/hwmon/hwmon*/temp*_input 2>/dev/null | sort -rn | head -1' \
    || echo NA
}

wait_cool() {
  local i=0 t
  while [ "$i" -lt $((COOLDOWN_MAX_MIN * 2)) ]; do
    t=$(max_temp)
    case "$t" in ''|*[!0-9]*) t=NA ;; esac   # garbage/unreadable -> NA, never a bash error
    if [ "$t" != NA ] && [ "$t" -le "$COOLDOWN_TEMP" ]; then
      log "cooling done: hottest sensor ${t}mC"
      return 0
    fi
    log "cooling: hottest sensor ${t}mC (target <=${COOLDOWN_TEMP}mC)"
    i=$((i + 1))
    sleep 30
  done
  log "WARNING: cooling timed out after ${COOLDOWN_MAX_MIN}min (last ${t}mC) — starting anyway"
}

total=$(wc -w <<< "$MODELS")
log "session start: $total runs, URL=$URL, log=$LOG"
n=0
for m in $MODELS; do
  n=$((n + 1))
  [ "$n" -gt 1 ] && wait_cool
  # A shared OUT would collide across runs — nest per model when set.
  [ -n "${OUT:-}" ] && export OUT="${OUT%/}/$m"
  log "== run $n/$total: $m =="
  if ! MODEL="$m" "$HERE/run.sh" >>"$LOG" 2>&1; then
    log "run $n ($m) FAILED — session aborted; artifacts up to that point are in the last out_dir"
    exit 1
  fi
  log "== run $n/$total ($m) done =="
done
log "session complete"
