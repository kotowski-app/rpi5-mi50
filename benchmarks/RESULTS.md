# Benchmark Results

Same harness for both engines — shapes, corpus, conditions, method: [METHODOLOGY.md](METHODOLOGY.md).

## llama.cpp — Qwen3.8-27B Q4_1 (dense 27B)

Speed — 3-run mean [min–max], t/s:

| Context | pp MTP | pp no-MTP | tg MTP | tg no-MTP | Δ tg (MTP−no-MTP) |
|---|---|---|---|---|---|
| 0 | 223 [218–227] | 226 [218–230] | 19.1 [18.2–19.9] | 16.8 [16.8–16.9] | **+2.3 (+13.7%)** |
| 32K | 173 [172–173] | 178 [178–178] | 16.1 [15.9–16.3] | 15.0 [15.0–15.1] | **+1.1 (+7.3%)** |
| 64K | 142 [141–142] | 147 [147–147] | 14.9 [13.6–17.2] | 13.6 [13.6–13.6] | **+1.3 (+9.6%)** |
| 128K | 99 [90–104] | 110 [110–110] | 11.8 [10.9–12.4] | 11.5 [11.5–11.5] | **+0.3 (+2.6%, within MTP spread)** |

- MTP acceptance: **61.5%** — 4,521 accepted of 7,355 drafted over 3,679 verification steps (n-max 2); per position: pos0 71.7%, pos1 51.2%. Lean arm: zero drafts (sanity check passed).
- Deep cells are thermally limited: junction reached 100–101 °C (fan already at physical 100%).

Findings:

- **MTP pays at shallow context, nearly vanishes at depth**: +13.7% tg at 0, +7.3% / +9.6% mid-ladder, +2.6% at 128K (within MTP spread). At deep context, attention over the KV cache dominates generation and the draft head's contribution is swamped. (The 64K MTP cell carries one 17.2 t/s outlier run — std 1.6 t/s.)
- **Prefill costs the MTP arm, increasingly with depth**: −1.3% at 0, −2.8% / −3.4% mid-ladder, −10.0% at 128K — the 128K MTP pp cell is the noisiest cell of the session (std 6.3 t/s, one 90.4 run).
- **Depth costs**: pp 223 → 99 (−55%), tg 19.1 → 11.8 (−38%) from 0 to 128K on the MTP arm.
- **The lean arm's real advantage** is not decode speed at ≤128K — it is the 262,144 ctx (33% more headroom), no vision/MTP overhead, and faster prefill at depth.

## RustingStrata — Qwen4-35B-A3B UD-IQ4_XS + Q8 engram (MoE 35B, 3B active), ctx 262144, kv q8

Speed — 3-run mean [min–max], t/s:

| Context | pp MTP | pp no-MTP | tg MTP | tg no-MTP | Δ tg (MTP−no-MTP) |
|---|---|---|---|---|---|
| 0 | 351 [340–359] | 363 [351–371] | 42.6 [40.1–44.4] | 36.4 [35.9–36.8] | **+6.2 (+17.0%)** |
| 32K | 354 [312–407] | 373 [320–453] | 45.6 [45.1–46.5] | 37.3 [37.1–37.3] | **+8.3 (+22.3%)** |
| 64K | 261 [242–276] | 273 [265–284] | 45.8 [42.6–47.8] | 36.5 [35.9–37.7] | **+9.3 (+25.5%)** |
| 128K | 149 [147–150] | 153 [151–153] | 41.2 [39.5–42.1] | 34.9 [34.9–35.0] | **+6.3 (+18.1%)** |

- MTP acceptance: **79.9%** session-aggregate — 3,610 accepted of 4,516 drafted (mtp = 1, one draft per step; per-request range 77.4–88.2%). Fewer drafts than llama.cpp's n-max 2, much higher hit rate. Lean arm: no MTP activity (sanity check passed).
- Cold load from USB SSD (after cache eviction): **68 s** (MTP) / **65 s** (lean). Load is the only disk-bound phase: during prefill/decode the disk shows 5–35 MiB/s cold-row bursts and zero writes — the engram/expert working set is served from page cache + VRAM.
- Full residency both arms: 10,496/10,496 experts (MTP) / 10,240/10,240 (lean), 100% expert hit rate in every request. Four cold loads, zero load hangs (the eviction mitigation held).
- Junction peaked at 86 °C — no thermal limiting (the MoE workload runs materially cooler than the dense session).

Findings:

- **MTP pays at every depth**: +17.0 → +22.3 → +25.5 → +18.1% tg — the gains hold or grow with depth, vs llama.cpp's fade to +2.6% at 128K. MoE decode stays draft-limited, so accepted drafts keep buying throughput to 128K.
- **Decode is nearly depth-flat**: 42.6 → 41.2 from 0 to 128K (−3%), vs llama.cpp's −38%.
- **32K pp is the wobbly cell** (±13–18% ranges, heavily overlapping) — treat those means with caution.
- **Prefill is MTP-neutral-to-slightly-negative**: the MTP arm is 2.6–5.1% slower on pp everywhere; within run spread except at 128K, where the ranges do not overlap ([147–150] vs [151–153]) — lean consistently prefills ~4 t/s (2.6%) faster at the deepest cell. Plausible mechanism: the MTP head + buffers add ~400 MB of VRAM where placement is tightest.

