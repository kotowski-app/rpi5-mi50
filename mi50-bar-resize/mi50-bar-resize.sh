#!/bin/bash
# MI50 (1002:66a0) boot init: resize BAR0 to 8GiB (ReBAR) and load amdgpu.
# The resize does not survive a power cycle, so this runs every boot.
# Always exits 0, never blocks boot.
set -u

log() { echo "mi50-resize: $*"; }

find_mi50() {
    local d
    for d in /sys/bus/pci/devices/*; do
        [ "$(cat "$d/vendor" 2>/dev/null)" = "0x1002" ] || continue
        [ "$(cat "$d/device" 2>/dev/null)" = "0x66a0" ] && { basename "$d"; return 0; }
    done
    return 1
}

# The card and its internal switch can miss boot-time enumeration
EP=$(find_mi50 || true)
if [ -z "$EP" ]; then
    for i in $(seq 1 60); do
        if [ $((i % 8)) -eq 0 ]; then
            log "MI50 not present yet - PCI rescan"
            echo 1 > /sys/bus/pci/rescan 2>/dev/null || true
        fi
        sleep 2
        EP=$(find_mi50 || true)
        [ -n "$EP" ] && break
    done
fi
[ -n "$EP" ] || { log "ERROR: MI50 (1002:66a0) not found after 120 s"; exit 0; }
EP_SYS=/sys/bus/pci/devices/$EP
TARGET=$((0x200000000))   # 8 GiB
log "found MI50 at $EP"

# Combined resource file; per-BAR resource0 is mmap-backed, read() returns EIO
read -r start end _ < "$EP_SYS/resource"
size=$((end - start + 1))
log "BAR0 before: $size bytes"

# Resize BAR0; amdgpu must not hold the device
if [ "$size" -ne "$TARGET" ]; then
    for try in 1 2 3 4; do
        [ -e "$EP_SYS/driver" ] || break
        log "device held by a driver (unload attempt $try/4)"
        modprobe -r amdgpu 2>/dev/null || true
        sleep 5
    done
    if [ -e "$EP_SYS/driver" ]; then
        log "ERROR: still held (stuck probe?); RECOVERY = full dock power cycle"
        exit 0
    fi
    # size code 13 = 8 GiB; the write also expands the upstream bridge windows
    if echo 13 > "$EP_SYS/resource0_resize" 2>/dev/null; then
        log "resize write (13) OK"
    else
        log "ERROR: resize write failed"
    fi
    read -r start end _ < "$EP_SYS/resource"
    size=$((end - start + 1))
    if [ "$size" -eq "$TARGET" ]; then log "BAR0 is now 8 GiB"
    else log "ERROR: BAR0 is $size bytes after resize"; fi
else
    log "BAR0 already 8 GiB"
fi

# Probe amdgpu (params: /etc/modprobe.d/amdgpu.conf); unload between attempts,
# a failed probe leaves the module loaded but unbound
for attempt in 1 2 3; do
    [ -e "$EP_SYS/driver" ] && break
    log "probe attempt $attempt"
    modprobe -r amdgpu 2>/dev/null || true
    modprobe amdgpu 2>/dev/null || true
    sleep 5
done
if [ ! -e "$EP_SYS/driver" ]; then
    log "ERROR: amdgpu not bound after 3 attempts"
    log "RECOVERY: full dock power cycle (the informative probe is always the FIRST one after power-on), then reboot"
    exit 0
fi

# Find the DRM card of this device; do not hardcode minors, vc4/v3d take the low ones
DRM=""
for i in $(seq 1 30); do
    for c in /sys/class/drm/card[0-9]; do
        [ -e "$c/device" ] || continue
        if [ "$(readlink -f "$c/device")" = "$(readlink -f "$EP_SYS")" ]; then
            DRM="$c"; break
        fi
    done
    [ -n "$DRM" ] && break
    sleep 2
done
if [ -z "$DRM" ]; then
    log "ERROR: amdgpu bound but no DRM card appeared"
    exit 0
fi
log "DRM card: $DRM"

# Clock policy: module default (dpm=1 in /etc/modprobe.d/amdgpu.conf -> auto)
log "dpm force level: $(cat "$DRM/device/power_dpm_force_performance_level" 2>/dev/null || echo '?')"

log "done"
exit 0
