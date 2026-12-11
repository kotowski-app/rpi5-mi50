# Resizable BAR Activation on AMD Instinct MI50

Boot-time GPU init for the MI50 (gfx906) on Raspberry Pi 5, shipped as the `mi50-bar-resize` package. By default the card enumerates with a 256 MiB BAR0 and the resize does not survive a power cycle: every boot must resize BAR0 to 8 GiB before use. The probe at 256 MiB survives driver init — the wedge hits later, when an LLM load maps VRAM through the undersized window.

Clocks are left to the module (`dpm=1` → auto), around 20 W idle.

## What the deb installs

| Path | What |
|---|---|
| `/usr/sbin/mi50-bar-resize.sh` | resize BAR0, load amdgpu, wait for the DRM card |
| `/lib/systemd/system/mi50-bar-resize.service` | oneshot, runs every boot |
| `/etc/modprobe.d/99-blacklist-amdgpu.conf` | keeps udev from probing pre-resize (conffile) |
| `/etc/modprobe.d/amdgpu.conf` | `aspm=0 runpm=0 dpm=1 bapm=0` (conffile) |

postinst enables the service for the next boot only — never starts it, the resize unloads amdgpu. postrm reverts everything, config included.

## Build Manually

```bash
make deb      # dist/mi50-bar-resize_<version>_all.deb, no root needed
make check    # build + inspect + syntax checks
sudo dpkg -i dist/mi50-bar-resize_*.deb
```

Version comes from `git describe`; override with `make deb VERSION=1.0.0`.
