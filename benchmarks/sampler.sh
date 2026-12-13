#!/usr/bin/env bash
# 1 Hz sysfs + diskstats sampler — runs ON THE GPU BOX over ssh (read-only).
# Usage:
#   sampler.sh csv [interval_s]   CSV on stdout until SIGTERM
#   sampler.sh snapshot           point-in-time state on stdout
# Non-obvious: the AMD card is auto-detected via mem_info_vram_total (index can
# shift); power1_input is µW (hwmon convention); pp_dpm_* marks the active level
# with a trailing "*"; temp sensors are picked by label; fan readings are
# untrustworthy on this chassis (manual control) — not sampled. Disk columns are
# per-second MiB/s for the block device backing DISK_PATH (the model dir — where
# engram/expert demand reads land); NA when it can't be resolved.
# Override with CARD/POWER_FILE/TEMP_*_FILE/DISK_PATH on other kernels.
set -u

# Block device behind the model dir; strip the partition suffix (sda1 -> sda).
DISK_PATH=${DISK_PATH:-/home/pi/models}
DISK_DEV=""
if src=$(df --output=source "$DISK_PATH" 2>/dev/null | tail -1) && [ -n "$src" ]; then
  DISK_DEV=$(printf '%s' "$src" | sed -E 's|.*/||; s|p?[0-9]+$||')
fi
disk_sectors() { awk -v d="$DISK_DEV" 'length(d) && $3 == d {print $6, $10; exit}' /proc/diskstats 2>/dev/null; }

if [ -z "${CARD:-}" ]; then
  for d in /sys/class/drm/card*/device; do
    if [ -e "$d/mem_info_vram_total" ]; then CARD=$d; break; fi
  done
fi
CARD=${CARD:?no AMD card found (no mem_info_vram_total under /sys/class/drm/card*/device)}

# Power and temp sensors can live in different hwmon dirs — pick each file independently.
pick_file() {
  local h
  for h in "$CARD"/hwmon/hwmon*; do
    if [ -e "$h/$1" ]; then echo "$h/$1"; return; fi
  done
  echo "$1" # not found anywhere: bare name -> read_f yields NA
}
pick_temp() { # $1=label (edge|junction|mem), $2=index fallback, $3=suffix (_input|_crit)
  local h f h0
  for h in "$CARD"/hwmon/hwmon*; do
    for f in "$h"/temp*_input; do
      if [ -e "$f" ] && [ "$(cat "${f%_input}_label" 2>/dev/null)" = "$1" ]; then
        echo "${f%_input}$3"
        return
      fi
    done
  done
  h0=$(printf '%s\n' "$CARD"/hwmon/hwmon* 2>/dev/null | head -n1)
  echo "$h0/temp$2$3"
}

POWER_FILE=${POWER_FILE:-$(pick_file power1_input)}
TEMP_EDGE_FILE=${TEMP_EDGE_FILE:-$(pick_temp edge 1 _input)}
TEMP_JUNCTION_FILE=${TEMP_JUNCTION_FILE:-$(pick_temp junction 2 _input)}
TEMP_MEM_FILE=${TEMP_MEM_FILE:-$(pick_temp mem 3 _input)}
SCLK_FILE=$CARD/pp_dpm_sclk
MCLK_FILE=$CARD/pp_dpm_mclk

read_f() { cat "$1" 2>/dev/null || echo NA; }
cur_clk() { awk '/\*/ {for (i = 1; i <= NF; i++) if ($i ~ /[Mm][Hh]z/) {print $i; exit}}' "$1" 2>/dev/null || echo NA; }

csv() {
  local interval=${1:-1}
  trap 'exit 0' TERM INT HUP
  echo 'ts_epoch,power_uw,gfx_clk,mem_clk,temp_edge_mc,temp_junction_mc,temp_mem_mc,vram_used_b,vram_total_b,disk_read_mibs,disk_write_mibs'
  local pr pw cr cw dr dw
  read -r pr pw <<< "$(disk_sectors)"
  while :; do
    read -r cr cw <<< "$(disk_sectors)"
    dr=NA; dw=NA
    if [ -n "${cr:-}" ]; then
      dr=$(awk -v a="${pr:-0}" -v b="$cr" -v i="$interval" 'BEGIN {printf "%.1f", (b - a) * 512 / 1048576 / i}')
      dw=$(awk -v a="${pw:-0}" -v b="${cw:-0}" -v i="$interval" 'BEGIN {printf "%.1f", (b - a) * 512 / 1048576 / i}')
      pr=$cr; pw=$cw
    fi
    printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
      "$(date +%s)" \
      "$(read_f "$POWER_FILE")" \
      "$(cur_clk "$SCLK_FILE")" \
      "$(cur_clk "$MCLK_FILE")" \
      "$(read_f "$TEMP_EDGE_FILE")" \
      "$(read_f "$TEMP_JUNCTION_FILE")" \
      "$(read_f "$TEMP_MEM_FILE")" \
      "$(read_f "$CARD/mem_info_vram_used")" \
      "$(read_f "$CARD/mem_info_vram_total")" \
      "$dr" "$dw"
    sleep "$interval"
  done
}

snapshot() {
  # Wedge gate: a reset count that changed mid-session voids the result;
  # NA = log unreadable. The full kernel window is captured separately by run.sh.
  echo "== $(date -Is) =="
  local klog
  klog=$( { journalctl -k --no-pager 2>/dev/null || dmesg 2>/dev/null; } )
  if [ -n "$klog" ]; then
    echo "gpu_reset_events: $(printf '%s\n' "$klog" | grep -ci 'gpu reset' || true)"
  else
    echo "gpu_reset_events: NA"
  fi
  echo "fan: manual, physically set to 100% (sysfs readings untrustworthy — not sampled)"
  for f in "$CARD/power_dpm_state" "$POWER_FILE" "$(pick_file power1_cap)" \
           "$(pick_file power1_cap_default)" "$SCLK_FILE" "$MCLK_FILE" \
           "$TEMP_EDGE_FILE" "$TEMP_JUNCTION_FILE" "$TEMP_MEM_FILE" \
           "$(pick_temp edge 1 _crit)" "$(pick_temp junction 2 _crit)" "$(pick_temp mem 3 _crit)" \
           "$CARD/mem_info_vram_used" "$CARD/mem_info_vram_total"; do
    printf '%s: %s\n' "$f" "$(read_f "$f")"
  done
}

case ${1:-} in
  csv) shift; csv "$@" ;;
  snapshot) snapshot ;;
  *) echo "usage: $0 csv [interval_s] | snapshot" >&2; exit 2 ;;
esac
