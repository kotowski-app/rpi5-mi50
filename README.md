# LLM Inference on Raspberry Pi 5

AMD Radeon Instinct MI50 (32 GB, gfx906) on a Raspberry Pi 5 over PCIe.

![Overall photo](images/overall_photo.jpg)

## Hardware (~$969)

- Raspberry Pi 5 8GB (~$92, Dec 2025)
- AMD Radeon Instinct MI50 32GB with blower fan (~$657.57, Nov 2026)
- Raspberry Pi 5 power supply PD 27W 5.1V 5A USB-C, EU plug (~$8.39, Nov 2026)
- Raspberry Pi 5 PCIe to M.2 HAT (B), NVMe, with acrylic case and cooler (~$28.63, Nov 2026)
- PCIe 5.0 Oculink to PCIe x16 dock with 50 cm Oculink cable (~$78, Nov 2026)
- M-key to SFF-8612 cable adapter, 15 cm (~$6.61, Nov 2026)
- Cooler Master Elite 650W 80+ Gold PSU (~$68, Nov 2026)
- SanDisk High Endurance 64GB microSD (~$30, Dec 2025)
- USB SSD (optional, for faster model loading)

## BIOS

Original ROM was 113-D1631711-100 (no ReBAR, 16 GB BAR).

Flashed the Radeon Pro V420 32 GB BIOS (MD5 `51901dcee3815b36e829d1076e2f7111`) following [this guide](https://gist.github.com/evilJazz/14a4c82a67f2c52a6bb5f9cea02f5e13). The guide doesn't mention that Secure Boot must be disabled to flash — amdvbflash will fail otherwise.

V420 brings: ReBAR + full 32 GB BAR, UEFI support, display output, PCIe P2P, and higher max SCLK (1800 vs 1725 MHz). Trade-off: 178 W power cap instead of 225 W (~1–5% perf drop).

## Preparation

Assumes the Pi 5 booted from an SD card flashed with Raspberry Pi OS (Trixie) using the [Raspberry Pi Imager](https://downloads.raspberrypi.com/imager/imager_latest_amd64.AppImage), reachable on the network as `rpi5`, user `pi`, ssh enabled.

## Setup

### 1. Boot params

Append to the single line in `/boot/firmware/cmdline.txt`:

```
pcie_aspm=off pcie_port_pm=off
```

Without these the Pi hard-hangs during amdgpu init. Leave `config.txt` without any PCIe speed dparam — `pciex1_gen=3` is a tested dead end (see [Dead ends](#dead-ends)).

### 2. Kernel + BAR resize service

Take `rpi5-amdgpu-kernel_*_arm64.deb` and `mi50-bar-resize_*_all.deb` from the [latest release](https://github.com/kotowski-app/rpi5-mi50/releases/latest), then on the Pi:

```bash
sudo apt install ./rpi5-amdgpu-kernel_*_arm64.deb ./mi50-bar-resize_*_all.deb
sudo reboot
```

### 3. Verify the GPU

```bash
uname -r                          # 6.18.x-amdgpu-4k+
journalctl -u mi50-bar-resize -b  # "BAR0 is now 8 GiB" + "DRM card:" (amdgpu bound)
sudo apt install -y vulkan-tools
vulkaninfo --summary              # AMD Radeon Graphics (RADV VEGA20)
```

Card didn't bind? Full power cycle — shut down the Pi, cut power to both the Pi and the dock (a power strip switch is easiest), then power on.

### 4. Engine

You can install both debs, but run only one service at a time — both bind port 8089, there's no automatic switching. To switch engines, on the Pi:

```bash
sudo systemctl stop llama-cpp.service && sudo systemctl start rustingstrata.service
# and vice versa:
sudo systemctl stop rustingstrata.service && sudo systemctl start llama-cpp.service
```

Both engines have a built-in web UI — open `http://rpi5:8089` in a browser to chat directly, no client config needed (RustingStrata rejects LAN requests until you whitelist your machine — see its section below).

> [!IMPORTANT]
> Both engines serve plain HTTP on port 8089 on all interfaces with no auth — unsafe outside a trusted LAN. For production, bind the engine to localhost and put a reverse proxy with proper SSL in front.

Model load is disk-bound: on a USB SSD (~340 MB/s measured) ~1–2.5 min depending on model size; on an SD card (~80 MB/s) expect 5 min and longer.

#### llama.cpp

[Benchmark](benchmarks/RESULTS.md) — Qwen3.8-27B Q4_1 (dense 27B). 3-run mean [min–max], t/s; Context = pre-filled tokens (PP=2048, TG=512 per cell); MTP = the shipped speculative-decoding config, on vs off; Δ = MTP vs no-MTP.

| Context | pp MTP | pp no-MTP | pp Δ | tg MTP | tg no-MTP | tg Δ |
|---|---|---|---|---|---|---|
| 0 | 223 [218–227] | 226 [218–230] | −1.3% | 19.1 [18.2–19.9] | 16.8 [16.8–16.9] | **+13.7%** |
| 32K | 173 [172–173] | 178 [178–178] | −2.8% | 16.1 [15.9–16.3] | 15.0 [15.0–15.1] | **+7.3%** |
| 64K | 142 [141–142] | 147 [147–147] | −3.4% | 14.9 [13.6–17.2] | 13.6 [13.6–13.6] | **+9.6%** |
| 128K | 99 [90–104] | 110 [110–110] | −10.0% | 11.8 [10.9–12.4] | 11.5 [11.5–11.5] | **+2.6%** |

Optimized build of llama.cpp (not upstream) — download the [latest release](https://github.com/kotowski-app/llama-cpp-vulkan-rpi5-mi50/releases/latest) and install:

```bash
sudo apt install ./llama-cpp-vulkan_*_arm64.deb
```

Service auto-enables. Config: `/etc/llama-cpp/models.ini` — download the weights via the URLs listed at its top.

Smoke test:

```bash
until [ "$(curl -s -o /dev/null -w '%{http_code}' http://localhost:8089/v1/completions -d '{"model":"Qwen3.8-27B-Q4_1","prompt":"hi","max_tokens":1}')" = "200" ]; do sleep 5; done
curl -s http://localhost:8089/v1/completions -d '{"model":"Qwen3.8-27B-Q4_1","prompt":"The capital of France is","max_tokens":64}'
```

First 200 = model finished loading. Then expect 15–20 t/s generation.

#### RustingStrata

[Benchmark](benchmarks/RESULTS.md) — Qwen4-35B-A3B UD-IQ4_XS + Q8 engram (MoE 35B, 3B active).

| Context | pp MTP | pp no-MTP | pp Δ | tg MTP | tg no-MTP | tg Δ |
|---|---|---|---|---|---|---|
| 0 | 351 [340–359] | 363 [351–371] | −3.3% | 42.6 [40.1–44.4] | 36.4 [35.9–36.8] | **+17.0%** |
| 32K | 354 [312–407] | 373 [320–453] | −5.1% | 45.6 [45.1–46.5] | 37.3 [37.1–37.3] | **+22.3%** |
| 64K | 261 [242–276] | 273 [265–284] | −4.4% | 45.8 [42.6–47.8] | 36.5 [35.9–37.7] | **+25.5%** |
| 128K | 149 [147–150] | 153 [151–153] | −2.6% | 41.2 [39.5–42.1] | 34.9 [34.9–35.0] | **+18.1%** |

Optimized build of [RustingStrata](https://github.com/RustingStudio/RustingStrata) (not upstream) — download the [latest release](https://github.com/kotowski-app/rustingstrata-vulkan-rpi5-mi50/releases/latest) and install:

```bash
sudo apt install ./rustingstrata-vulkan_*_arm64.deb
sudo systemctl enable --now rustingstrata         # not auto-enabled, make sure to disable llama.cpp first
```

Config: `/etc/rustingstrata/models.toml` — download the weights via the URLs listed at its top.

Smoke test:

```bash
curl -s http://localhost:8089/v1/chat/completions -H "Content-Type: application/json" -d '{"messages":[{"role":"user","content":"The capital of France is"}],"max_tokens":64}'
```

The first request waits for the model to load.

> [!NOTE]
> RustingStrata sees 24 GiB of the card's 32 GiB VRAM. Mesa/RADV exposes the 8 GiB BAR window (the resized BAR0) as a second device-local heap, and RustingStrata counts only the first one. The model fits in 24 GiB, so this costs headroom, not speed; using the full 32 GiB needs an upstream fix.

RustingStrata only accepts `localhost`/`127.0.0.1` Host headers by default (DNS-rebinding guard) — requests from other machines get `403 bad Host header`. To use it over the LAN, whitelist the name or IP clients use to reach the server:

```bash
sudo mkdir -p /etc/systemd/system/rustingstrata.service.d
sudo nano /etc/systemd/system/rustingstrata.service.d/allowed-hosts.conf
```

Add (replace with your server's hostname/IP, comma-separated):

```
[Service]
Environment=STRATA_ALLOWED_HOSTS=rpi5,192.168.1.50
```

Then apply:

```bash
sudo systemctl daemon-reload && sudo systemctl restart rustingstrata
```

### 5. Client config

Both engines speak the OpenAI chat-completions API, so any OpenAI-compatible client works. Example for [opencode](https://opencode.ai) — add to `~/.config/opencode/opencode.jsonc` (create it if missing):

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "providers": {
    "rpi5-mi50": {
      "name": "rpi5-mi50",
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": {
        "baseURL": "http://rpi5:8089/v1",
        "apiKey": "none"
      },
      "models": {
        "Qwen3.8-27B-Q4_1": {
          "name": "Qwen3.8-27B",
          "limit": { "context": 196608 }
        },
        "Qwen4-35B-A3B-UD-IQ4_XS": {
          "name": "Qwen4-35B-A3B",
          "limit": { "context": 262144 }
        }
      }
    }
  },
  "model": "rpi5-mi50/Qwen3.8-27B-Q4_1"
}
```

Then pick the model with `/models` (or keep `"model"` as the session default). One provider covers both engines: whichever is running answers its model; the other entry errors until you switch engines.

- `baseURL`: keep the `/v1` suffix — RustingStrata serves only under `/v1` (llama.cpp answers both). Running the client on the Pi itself? Use `http://localhost:8089/v1`.
- Model IDs are the ones the shipped configs serve — `curl http://rpi5:8089/v1/models` lists whatever is actually loaded. Different weights? llama.cpp: the `models.ini` name; RustingStrata: the model file name without `.gguf` and without a split-model suffix.
- `limit.context` matches each config's context (`ctx-size` in `models.ini`, `ctx` in `models.toml`) so the client doesn't overfill the server — lower it if you run with a smaller context.
- `apiKey`: the client package requires the field, but neither engine authenticates by default — any string works, it's ignored.

## Dead ends

Each was tested to conclusion on this hardware:

| Temptation | Verdict |
|---|---|
| `dtparam=pciex1_gen=3` for more bandwidth | The link trains at 8 GT/s, then degrades within ~2 s → GPU init failure (`PSP load sys drv failed!`). The FPC→M.2→OCuLink chain tops out at Gen2 x1 (~450 MB/s). The 2.5 GT/s idle reading is a normal downshift, not degradation — always read `LnkSta` under load |
| ROCm/HIP via box64/FEX dynamic binary translation | Platform-dead: BCM2712 PCIe doesn't snoop caches, so ROCm's userland AQL queue rings go stale → deterministic `HSA_STATUS_ERROR_ILLEGAL_INSTRUCTION` on first packet submission. Vulkan works because its path is kernel-submitted + TTM-dmacoherent |
| [llama-cpp-turboquant](https://github.com/TheTom/llama-cpp-turboquant) fork (TurboQuant KV cache) | Prefill drops 30–50%. The WHT-rotation and quantization kernels want matrix-multiply throughput; gfx906 (Vega 20) predates AMD's Matrix Cores (CDNA gfx908+) and cannot feed them efficiently |
| Unsloth UD (dynamic) quantized weights on llama.cpp | Similar 30–50% prefill penalty — same root cause, no Matrix Cores on this card |
| Mesa 26.3.x from source | llama.cpp −37% prompt / −31% generation on gfx906. Stay on system Mesa 26.2.8 |
| Manual `modprobe amdgpu` on a live card | Hard-hung the whole Pi historically (masked as a "cold reset"). The scripted blacklist→resize→probe path (`mi50-bar-resize` service) is what makes binding reliable — keep the blacklist |
| Raising the power cap to 225 W | VBIOS accepts it (resets on power cycle) but zero perf gain at stock clocks. Stock 178 W stands |
| Forcing DPM to `high` | Auto clocks are already stable on the current kernel — the bench showed no speed gain and +12 W idle |

## Thanks

This project was inspired by [Jeff Geerling](https://www.jeffgeerling.com/). Even though his projects targeted other GPUs, most of the Pi optimizations were crucial for understanding the hardware part.
