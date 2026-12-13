# Raspberry Pi 5 Kernel with support for AMD GPUs

Custom Raspberry Pi 5 kernel enabling the AMDGPU stack with 4 KiB host pages. Built from:

- [the official Raspberry Pi kernel tree](https://github.com/raspberrypi/linux)
- three patches
- a config fragment

It was tested only with an MI50 32 GB (gfx906), flashed with the Radeon Pro V420 32 GB BIOS, but might work with other AMD GPUs.

## What the kernel brings

| Path | What |
|---|---|
| `patches/0001-ttm-dmacoherent-arm64.patch` | TTM cached mappings become `pgprot_dmacoherent` on ARM64 — fixes cache-incoherent GPU buffers on non-snooping PCIe host bridges. |
| `patches/0002-defconfig-enable-amdgpu-radeon.patch` | Enables `DRM_AMDGPU`/`DRM_RADEON` (modules; SI/CIK built-in) and HDA audio in the Pi defconfigs. |
| `patches/0003-amdgpu-bounded-mailbox-timeout.patch` | Caps the SR-IOV mailbox retry loop at ~5 s: a dead/wedged card fails probe with `-ETIMEDOUT` instead of hanging forever. |
| `amdgpu-4k.config` | 4 KiB host pages — mandatory for RADV/Vulkan. |
| `build.sh` + `Makefile` | One-command x86→ARM64 cross-build. |

## Build Manually

```bash
make -C kernel
```

The artifacts land in `kernel/out/`.

The amdgpu firmware blobs come from the `firmware-amd-graphics` package, not this tree.