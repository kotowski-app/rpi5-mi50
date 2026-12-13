#!/usr/bin/env bash
# Mechanical post-run report (liveness/sanity, not analysis).
# Usage: report.sh <out_dir> — run.sh calls it; re-runnable standalone.
# CSV parsing is header-driven (old column layouts parse too).
set -euo pipefail

D=${1:?usage: report.sh <out_dir>}
[ -d "$D" ] || { echo "no such dir: $D" >&2; exit 1; }
echo "== run report: $D =="

echo "-- artifacts:"
for f in sampler.csv sampler.err power-state.before.txt power-state.after.txt \
         result.json result.log load-time.txt versions.txt kernel-log.txt \
         metrics.frontend.before metrics.frontend.after \
         metrics.backend.before metrics.backend.after served-models.json \
         disk-read.txt mtp-acceptance.txt; do
  if [ -e "$D/$f" ]; then printf '  %-24s %s bytes\n' "$f" "$(stat -c%s "$D/$f")"
  else printf '  %-24s MISSING\n' "$f"; fi
done
if [ -s "$D/sampler.err" ]; then
  echo "  WARNING: sampler.err non-empty:"
  sed 's/^/    /' "$D/sampler.err"
fi

echo "-- server build:"
if [ -s "$D/versions.txt" ]; then sed 's/^/  /' "$D/versions.txt"; else echo "  versions.txt missing"; fi

echo "-- environment (sampler):"
if [ -s "$D/sampler.csv" ]; then
  awk -F, '
    function v(name,   i) { if (name in col) { i = col[name]; if ($(i) + 0 > 0) return $(i) + 0 } return 0 }
    function vc(name,   s) { if (name in col) { s = $(col[name]); if (s != "NA" && s != "") return s } return "" }
    NR == 1 { for (i = 1; i <= NF; i++) col[$i] = i; hasdisk = ("disk_read_mibs" in col); next }
    {
      n++
      if (hasdisk) {
        s = vc("disk_read_mibs");  if (s != "") { x = s + 0; drs += x; drn++; if (x > drmax) drmax = x }
        s = vc("disk_write_mibs"); if (s != "") { x = s + 0; dws += x; dwn++; if (x > dwmax) dwmax = x }
      }
      ts = v("ts_epoch"); if (ts && !t0) t0 = ts; if (ts) t1 = ts
      p = v("power_uw"); if (p) { ps += p; pn++; if (p > pmax) pmax = p }
      e = v("temp_edge_mc");    if (e) { es += e; en++; if (e > emax) emax = e }
      j = v("temp_junction_mc"); if (!j) j = v("temp_mc")   # old format: temp_mc = junction
      if (j) { js += j; jn++; if (j > jmax) jmax = j }
      m = v("temp_mem_mc"); if (m) { ms += m; mn++; if (m > mmax) mmax = m }
      u = v("vram_used_b"); t = v("vram_total_b")
      if (u && t) { if (u > vmax) vmax = u; vt = t }
      gc = vc("gfx_clk"); if (gc) gfx[gc]++
      mc = vc("mem_clk"); if (mc) mem[mc]++
    }
    END {
      if (!n) { print "  NO SAMPLES"; exit }
      printf "  samples: %d over %ds\n", n, t1 - t0
      if (pn) printf "  power: mean %.1f W, max %.1f W\n", ps / pn / 1000000, pmax / 1000000
      if (en) printf "  temp edge:      mean %.1f C, max %.1f C\n", es / en / 1000, emax / 1000
      if (jn) printf "  temp junction:  mean %.1f C, max %.1f C\n", js / jn / 1000, jmax / 1000
      if (mn) printf "  temp mem:       mean %.1f C, max %.1f C\n", ms / mn / 1000, mmax / 1000
      if (vt) printf "  vram:  peak %.1f GiB of %.1f GiB (%.0f%%)\n", vmax / 2^30, vt / 2^30, 100 * vmax / vt
      if (drn) printf "  disk (model-dir device): read mean %.1f max %.1f MiB/s, write mean %.1f max %.1f MiB/s\n", drs / drn, drmax, dws / dwn, dwmax
      for (c in gfx) printf "  gfx clk seen: %s x%d\n", c, gfx[c]
      for (c in mem) printf "  mem clk seen: %s x%d\n", c, mem[c]
    }' "$D/sampler.csv"
else
  echo "  sampler.csv missing or empty"
fi

echo "-- model load:"
if [ -s "$D/load-time.txt" ]; then sed 's/^/  /' "$D/load-time.txt"; else echo "  load-time.txt missing"; fi

echo "-- disk read baseline:"
if [ -e "$D/disk-read.txt" ]; then sed 's/^/  /' "$D/disk-read.txt"; else echo "  disk-read.txt missing (predates this field)"; fi

echo "-- speed (result.json):"
if [ -s "$D/result.json" ] && command -v jq >/dev/null 2>&1; then
  jq -r '.benchmarks[] |
    "  depth=\(.context_size) pp=\(.prompt_size) tg=\(.response_size): pp \((.pp_throughput.mean)|floor) [\((.pp_throughput.values|min)|floor)-\((.pp_throughput.values|max)|floor)] t/s, tg \((.tg_throughput.mean*10|floor)/10) [\((.tg_throughput.values|min*10|floor)/10)-\((.tg_throughput.values|max*10|floor)/10)] t/s"' \
    "$D/result.json" 2>/dev/null || echo "  (result.json not parseable)"
  jq -r '
    ([.benchmarks[].pp_throughput.values[]]) as $ppv |
    ([.benchmarks[].tg_throughput.values[]]) as $tgv |
    ([.benchmarks[] | {d: .context_size, v: .pp_throughput.mean}] | sort_by(.v)) as $pps |
    ([.benchmarks[] | {d: .context_size, v: .tg_throughput.mean}] | sort_by(.v)) as $tgs |
    if ($ppv | length) > 0 then
      "  overall pp: mean \(($ppv | add / length)|floor) t/s, min \($pps[0].v|floor) @depth \($pps[0].d), max \($pps[-1].v|floor) @depth \($pps[-1].d)",
      "  overall tg: mean \(($tgv | add / length * 10 | floor) / 10) t/s, min \($tgs[0].v * 10 | floor / 10) @depth \($tgs[0].d), max \($tgs[-1].v * 10 | floor / 10) @depth \($tgs[-1].d)"
    else empty end' \
    "$D/result.json" 2>/dev/null || true
else
  echo "  result.json missing or jq unavailable"
fi

echo "-- MTP acceptance:"
if [ -s "$D/mtp-acceptance.txt" ]; then
  sed 's/^/  /' "$D/mtp-acceptance.txt"
elif [ -s "$D/metrics.backend.before" ] && [ -s "$D/metrics.backend.after" ]; then
  # old run dirs: no mtp-acceptance.txt — recompute from backend metrics
  mval() { sed -n "s/^$2 //p" "$1" | tail -1; }
  awk -v bd="$(mval "$D/metrics.backend.before" llamacpp:spec_decode_num_draft_tokens_total)" \
      -v ad="$(mval "$D/metrics.backend.after" llamacpp:spec_decode_num_draft_tokens_total)" \
      -v ba="$(mval "$D/metrics.backend.before" llamacpp:spec_decode_num_accepted_tokens_total)" \
      -v aa="$(mval "$D/metrics.backend.after" llamacpp:spec_decode_num_accepted_tokens_total)" \
      -v bs="$(mval "$D/metrics.backend.before" llamacpp:spec_decode_num_drafts_total)" \
      -v as="$(mval "$D/metrics.backend.after" llamacpp:spec_decode_num_drafts_total)" 'BEGIN {
    dd = ad - bd; da = aa - ba
    if (dd > 0) printf "  drafted %d, accepted %d (%.1f%%), %d verification steps\n", dd, da, 100 * da / dd, as - bs
    else print "  no spec-decode activity in this run (drafted 0)"
  }'
else
  echo "  mtp-acceptance.txt missing and no backend metrics"
fi

echo "-- kernel log (session window):"
if [ -s "$D/kernel-log.txt" ]; then
  printf '  lines: %s\n' "$(wc -l < "$D/kernel-log.txt")"
  for pat in "gpu reset" "timeout" "correctable" "fault" "error"; do
    printf '  %-12s %s\n' "$pat:" "$(grep -ci "$pat" "$D/kernel-log.txt" || true)"
  done
  echo "  (any nonzero count: inspect kernel-log.txt)"
else
  echo "  kernel-log.txt missing"
fi

echo "-- wedge gate:"
b=$(sed -n 's/^gpu_reset_events: //p' "$D/power-state.before.txt" 2>/dev/null || true)
a=$(sed -n 's/^gpu_reset_events: //p' "$D/power-state.after.txt" 2>/dev/null || true)
if [ -z "$b" ] || [ -z "$a" ]; then
  echo "  INCONCLUSIVE (snapshot missing)"
elif [ "$b" = NA ] || [ "$a" = NA ]; then
  echo "  INCONCLUSIVE (kernel log unreadable: before=$b after=$a)"
elif [ "$b" = "$a" ]; then
  echo "  PASS (gpu_reset_events=$b stable)"
else
  echo "  FAIL (before=$b after=$a) — GPU reset mid-run, void the result"
fi

echo "-- (this report is liveness + first numbers; RESULTS.md is the analysis)"
