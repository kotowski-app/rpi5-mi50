# Benchmark Methodology

[llama-benchy](https://github.com/eugr/llama-benchy): llama-bench-style pp/tg measurement against any OpenAI-compatible endpoint; counts per-chunk `token_ids` where the server provides them — llama-server's OpenAI stream does not, so benchy falls back to usage token counts (equivalent for counting output tokens, accepted drafts included); natural-text corpus. Install at the pinned commit from Setup.

Scope: service-level speed — pp/tg at context depths; accuracy at depth is out of scope. Every number is observed *service* performance (network/queueing included), never engine performance.

One methodology, both engines. `ENGINE=llama` (default) | `strata` selects the plumbing — tokenizer, service bring-up, MTP-acceptance source — never the measurement: same benchy invocation, same depth ladder, same shapes, same sampler, same report. That identity is the point: engines measured identically are comparable.

**One model per run.** The MTP-vs-no-MTP dimension is measured as separate runs and compared in analysis, never inside one invocation — for llama.cpp as two model names, for RustingStrata as two sessions with `mtp` flipped in `models.toml` (see Models).

Topology: the runner and llama-benchy execute on the analysis host (developer's x86 machine) and hit the endpoint over the LAN — that path is part of every number. `sampler.sh` executes on the Pi over ssh: read-only sysfs, nothing installed, nothing left behind (RustingStrata additionally: `systemctl restart`, so its `ExecStartPre` cache eviction runs). The Pi never runs benchmark tooling.

Engine-specific pieces, all isolated in `run.sh`:

| Piece | llama.cpp | RustingStrata |
|---|---|---|
| Tokenizer | `Qwen/Qwen3.8-27B` (HF id) | local `tmp/qwen4-tokenizer/tokenizer.json` (Setup) |
| Bring-up | server already up; fail fast on `/health` | `systemctl restart` (runs cache eviction), lazy load on first request |
| MTP acceptance | backend `/metrics` diff (port from `served-models.json`) | journal scrape (`MTP drafts accepted X/Y`) |
| Version probe | `llama-server --version`, `llama-cpp-vulkan` deb | `rustingstrata --version`, `rustingstrata-vulkan` deb |
| Served model name | `models.ini` preset name | model file stem, `.gguf` and split-model suffix dropped (or `--alias`) |

Both write the same normalized `mtp-acceptance.txt`, so `report.sh` stays engine-agnostic.

## Inputs

| Input | Meaning |
|---|---|
| `ENGINE` | `llama` (default) or `strata` |
| `URL` | engine endpoint (llama.cpp: router mode — the model auto-loads per request; RustingStrata: single preset from `models.toml`) |
| `MODEL` | one model name — a single model per run; the MTP-vs-no-MTP comparison is separate runs |
| `MODEL_FILE` | optional; GGUF path for the disk-read baseline. Default: derived from RustingStrata's `models.toml`; unset → baseline skipped |

## Env vars

| Var | Default | Meaning |
|---|---|---|
| `PI` | *(required)* | ssh target (`user@host`) where `sampler.sh` runs |
| `PP` | `2048` | prompt size (tokens) |
| `TG` | `512` | generation length — the tool default 32 is too short for stable t/s |
| `RUNS` | `3` | repeats per shape — measured: pp std ≈0–6 t/s, tg std ≤1.6 t/s (worst cells: MTP arm at depth — draft-acceptance variance) |
| `DEPTH` | `0 32768 65536 131072` | baseline + standard ladder (32/64/128K); pp+depth must fit the model's ctx (llama.cpp: server-side ini property; RustingStrata: `ctx` in `models.toml`). Near-max (ctx − PP) = separate stress probe, not standard |
| `PREWARM_TIMEOUT` | `1800` | seconds pre-warm keeps retrying while the model loads; also caps a single attempt (`--max-time`) so a hung RustingStrata load cannot block past the budget |

## Arguments

One invocation per run; every arg, no command dump

| Arg | Value | Why |
|---|---|---|
| `--base-url` | `$URL` | the endpoint under test |
| `--model` | `$MODEL` | the only model-related input; one per run |
| `--tokenizer` | per `ENGINE` (see above) | one model only; an unresolvable id falls back to gpt2 with an explicit warning in the log — check the first log lines before trusting prompt sizes. llama.cpp: HF id. RustingStrata: the Qwen4 HF repo keeps its fast tokenizer in `tokenizer-compat/` (root 404s), so benchy gets the local `tokenizer.json` — `run.sh` fails fast if it's missing rather than risk the gpt2 fallback |
| `--pp` | `$PP` | prefill shape (tokens) |
| `--tg` | `$TG` | generation shape (tokens) |
| `--depth` | `$DEPTH` | depths to measure at |
| `--runs` | `$RUNS` | repeats per shape |
| `--latency-mode` | `generation` | subtracts measured probe overhead |
| `--no-cache` | — | UUID per request — no cache-reuse artifacts |
| `--save-result` | `<out_dir>/result.json` | raw artifact; the tool metadata is the manifest |
| `--format` | `json` | machine-readable artifact |

`run.sh` emits exactly these invocations; the table is the source of truth.

## Metrics and conditions

Collected per run by `run.sh` into `out_dir`:

- tg shapes end naturally: benchy passes no `--exact-tg`, so a request may stop a few tokens short of TG on EOS. Bound from measurement (backend-counter arithmetic: emitted = steps + accepted): ≤ ~1% of requested tokens across the 16 cell requests. t/s is normalized over actual output tokens and the measured tg std (≤1.6 t/s) covers this — rates unaffected. `--exact-tg` remains available for length-strict shapes; it was declined because forcing generation past EOS distorts the natural-text MTP acceptance numbers.
- Per cell: pp/tg t/s (benchy JSON — `pp_throughput`/`tg_throughput`/`peak_throughput` per `context_size`/`prompt_size`/`response_size`).
- MTP acceptance → normalized `mtp-acceptance.txt` (drafted, accepted, %, source). llama.cpp: benchy's JSON carries no draft fields and the frontend `/metrics` does not proxy them — `run.sh` scrapes the model BACKEND's `/metrics` via ssh (port parsed from `served-models.json` `status.args`, assigned per load): diff `llamacpp:spec_decode_num_draft_tokens_total` / `_accepted_tokens_total` / `_drafts_total`; acceptance = Δaccepted / Δdraft_tokens. RustingStrata: no backend `/metrics` — `run.sh` aggregates the service journal over the session window (`MTP drafts accepted X/Y` lines); session-aggregate, not per-cell.
- Model load time: pre-warm elapsed (±2 s poll), in `load-time.txt`. The GGUF loads from the **USB SSD** — an SD card would be slower, so load time is hardware-dependent and only comparable across runs on the same box. ~0 means the model was already resident.
- Disk-read baseline: `disk-read.txt` — 2 GiB O_DIRECT sequential read of the served GGUF at run start (`MODEL_FILE`), in MiB/s. O_DIRECT bypasses the page cache, so the number is the storage itself; it decomposes load time (read vs GPU-upload/init) and catches USB-SSD degradation. Box-level metric: both engines load from the same SSD, so it is comparable across engine runs. Not cache-busted per cell — one baseline number per run.
- Environment package — `sampler.sh` on the Pi, 1 Hz, whole session: power (raw µW, hwmon convention), gfx+mem clock, edge+junction+mem temperature series (sensors picked by LABEL, index fallback), VRAM used/total, disk read/write MiB/s for the block device backing the model dir (1 s deltas from `/proc/diskstats` — engram/expert demand reads land here; NA when unresolvable); the AMD card is auto-detected by `mem_info_vram_total` (never hardcode the card index — it can shift across reboots). mean/max tables and VRAM occupancy % (peak = column max) derived from it. Snapshots additionally record the temp crit thresholds and power caps. The GPU reset counter (wedge gate — must stay stable across the session) is a before/after snapshot value, not a CSV column: a kernel-log reset count that changed between snapshots voids the whole run.
- Provenance — `versions.txt` captured at session start (engine binary `--version`, installed deb, kernel); `kernel-log.txt` = the full kernel-journal window of the session. The wedge gate only counts `gpu reset` lines — soft-recovered ring timeouts and correctable errors appear only in the raw window.
- Fixed conditions: fan 100% is MANUAL/physical — sysfs fan/pwm readings on this chassis are untrustworthy, so fan state is not recorded in snapshots and no device write is involved; TDP at VBIOS default (snapshots record `power1_cap` == `power1_cap_default`, 178 W, no OC); air temperature ≈28 °C.

Raw artifacts in `out_dir`: `sampler.csv` (+ `sampler.err`), `power-state.{before,after}.txt`, `result.json`, `result.log`, `load-time.txt`, `disk-read.txt`, `versions.txt`, `kernel-log.txt`, `mtp-acceptance.txt`, `metrics.{frontend,backend}.{before,after}`, `served-models.json`, `report.txt`. `report.txt` is the runner's mechanical liveness report (server build, per-cell pp/tg mean with min–max range, overall pp/tg mean/min/max with the depth each occurred at, sampler mean/max incl. all three temps + disk read/write rates, disk-read baseline, MTP acceptance, kernel-log event counts, wedge-gate verdict, artifact checklist) — sanity, not analysis; written at the end of every run, re-runnable standalone via `report.sh <out_dir>` (header-driven CSV parsing, so old runs parse too). Graphs optional — derived from `sampler.csv` only when the analysis needs a time series; mean/max tables are the report form.

## Procedure

1. Bring-up. llama.cpp: the runner fails fast on `/health` before starting anything. RustingStrata: `systemctl restart rustingstrata` — the unit's `ExecStartPre=+` evicts the page cache first (the shipped mitigation for the probabilistic load hang) and the restart picks up the current `models.toml`. Then one chat completion, retry until 200 (2 s poll): llama-server answers 503 "Loading model" while loading, RustingStrata holds the request through its lazy load; llama-benchy does not retry HTTP errors. Elapsed is recorded as the load time. Budget: `PREWARM_TIMEOUT`; a timeout aborts the session — for RustingStrata a timeout is the hang signature, not a slow disk.
2. Run the whole depth ladder in a single benchy invocation. The model loads once at pre-warm and stays loaded for every cell — nothing in the run requests a second model, so the router (`--models-max 1`) never evicts it and RustingStrata's single slot is never asked to switch. A context-dimension run that reloads mid-ladder invalidates the depth comparison. A failed cell aborts the session — fail fast, don't bank partial results. Between runs of a comparison pair, cool the box to a similar starting junction temperature (first `sampler.csv` row) — the two arms matched pp within ±5 t/s despite a warm heatsink, so the effect is small but must be recorded, not assumed.
3. Save into `RESULTS.md`: per-engine speed tables (mean [min–max] + Δ), MTP acceptance, load times where clean, residency/hit-rate, key findings. The rest — env var values, server build, wedge-gate verdict, power/clock package, served args (llama.cpp: `/v1/models` → `status.args`, selected by model id — the endpoint lists every preset and unloaded entries keep stale args), tool commit + dirty flag — stays in this doc and each run's artifacts (`out_dir`); `RESULTS.md` is the curated published record. A summary without its result JSONs is not a benchmark result. `RESULTS.md` is written by hand from the artifacts — never by the runner.

## Setup

Needs internet (GitHub clone + HF tokenizer fetch).

    git clone https://github.com/eugr/llama-benchy
    git -C llama-benchy checkout e9be344
    cd llama-benchy && uv venv && uv pip install -e .

Point `BENCHY` at the venv binary (or keep the venv active). Record for `RESULTS.md`: `git -C llama-benchy rev-parse HEAD` and `git -C llama-benchy status --porcelain` (dirty flag). The book corpus caches in `~/.cache/llama-benchy` and the llama.cpp tokenizer resolves from HF on first use — internet once per engine. RustingStrata's tokenizer is a file fetch instead (the HF id 404s at the root — see Arguments):

    mkdir -p tmp/qwen4-tokenizer
    curl -L -o tmp/qwen4-tokenizer/tokenizer.json https://huggingface.co/Qwen/Qwen4-35B-A3B/resolve/main/tokenizer-compat/tokenizer.json

## Run

All arms in one detached command:

    URL=http://<host>:8089 PI=<user>@<host> nohup ./benchmarks/session.sh > /dev/null 2>&1 &

`session.sh` passes `ENGINE` through and runs each name in `MODELS` through `run.sh` (llama default: both arms; RustingStrata default: one arm — the served name), waits between runs until the hottest card sensor ≤ `COOLDOWN_TEMP` (default 40000 mC; `COOLDOWN_MAX_MIN`=90, then starts anyway with a warning), and aborts the session on any failed run. Shape env vars pass through. Check in anytime: `./benchmarks/session.sh status` (log tail + bench-latest + last wedge verdict) or `tail -f tmp/bench-session-latest.log`; a run has landed when `tmp/bench-latest` repoints — its `report.txt` is the finished-run summary.

RustingStrata MTP arms: one `session.sh` run per arm — flip `mtp` in `/etc/rustingstrata/models.toml` between them; `run.sh`'s restart makes each run pick the current file up. The served name is the same for both arms (it is the file name, not the config), so record the arm in the results by hand.

Shape overrides are plain env vars — the smoke/calibration run:

    PP=128 TG=32 DEPTH=0 RUNS=1 URL=http://<host>:8089 PI=<user>@<host> MODEL=<name> ./benchmarks/run.sh

Wall clock per model ≈ (RUNS + warmup_runs) × [Σ(D+PP)/pp_tps + n_depths × TG/tg_tps] + load_s — benchy discards one warmup run per cell by default (`--warmup-runs 1`, forced on by `adapt_prompt`), and each cell's request carries its depth context, so tg cells re-prefill the depth too. Standard ladder: Σ(D+PP) = 237,568 → ≈ 950K prefill + 8.2K generated tokens per model. Measured (llama.cpp session): 2 h 24 m (MTP arm) / 2 h 25 m (lean) — pp degrades 223 → 99 t/s from depth 0 to 128K, so the deep cells dominate; small-prompt smoke rates (257 t/s @ 128 tok) overestimate speed. Measured (RustingStrata session): 1 h 28 m (MTP) / 1 h 27 m (lean) — faster than the llama.cpp session: pp peaks at 32K (354 t/s) instead of degrading monotonically, and decode stays 41–46 t/s across the whole ladder. Use the measured times for scheduling; the formula is for changed shapes only.

Artifacts land in `tmp/bench-<engine>-<model>-<timestamp>/` (gitignored); every run ends with the mechanical `report.txt` — liveness/sanity, never a result. Each run also repoints `tmp/bench-latest` at its `out_dir` the moment it starts: `tail -f tmp/bench-latest/sampler.csv` watches a live run, `cat tmp/bench-latest/report.txt` reads the finished one.

## Models

llama.cpp — reference mirror of the server's `/etc/llama-cpp/models.ini` (the source of truth) — valid `MODEL` values, each its own run:

| Name | GGUF | ctx-size | MTP | Vision |
|---|---|---|---|---|
| `Qwen3.8-27B-Q4_1` | `Qwen3.8-27B-Q4_1.gguf` | 196608 | on — `draft-mtp`, n-max 2 | on — `mmproj-F16` |
| `Qwen3.8-27B-Q4_1-lean` | same GGUF | 262144 | off | off |

RustingStrata — reference mirror of `/etc/rustingstrata/models.toml` (the source of truth). Served `MODEL` = model file without `.gguf`:

| Name | GGUF | ctx | MTP | Notes |
|---|---|---|---|---|
| `Qwen4-35B-A3B-UD-IQ4_XS` | + Q8 engram `ple` + `mmproj-F16` | 262144 | `mtp = 1` (shipped default) | served name drops the `-00001-of-00002` split suffix; lean arm: `mtp` off, one session per arm |

Known RustingStrata caveats: the load hang is probabilistic and config-independent — the unit's eviction mitigation ships in the deb; a pre-warm timeout is the hang signature, retry the run, and record it. RustingStrata rejects non-localhost Host headers (403, DNS-rebinding guard) — LAN runs need the `STRATA_ALLOWED_HOSTS` drop-in (README); without it every pre-warm attempt 403s until the budget runs out. Weights live on the USB SSD under `/home/pi/models` — the disk-read baseline covers exactly this path.
