#!/usr/bin/env bash
# Cross-build the RPi5 amdgpu kernel (x86 host -> arm64).
# ./build.sh clones the pinned rpi-6.18.y base, applies patches/, builds Image +
# modules and stages into out/. --clean removes build/ and out/.
# flags: --jobs N, --base REF, --out DIR, --reuse (keep an existing build tree)
# out/: kernel_2712-4k.img (gzip'd Image; drop-in for /boot/firmware via config.txt),
# modules-<KVER>.tar.gz (no firmware in tree; blobs from firmware-amd-graphics),
# config-<KVER>, KVER, SHA256SUMS

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="$HERE/build"
OUT_DIR="$HERE/out"
SRC="$BUILD_DIR/linux"

# rpi-6.18.y tip 6.18.67; the patch series is verified against this commit
BASE_REF="5958a31368198f55b6570c516d6acaa933d586fb"
REPO="https://github.com/raspberrypi/linux"
BRANCH="rpi-6.18.y"
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
JOBS=""
CLEAN=0
REUSE=0

die()  { echo "error: $*" >&2; exit 1; }
note() { echo "==> $*"; }

usage() { sed -n '2,8p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --clean) CLEAN=1 ;;
    --reuse) REUSE=1 ;;
    --jobs)  JOBS="${2:?--jobs needs N}"; shift ;;
    --base)  BASE_REF="${2:?--base needs REF}"; shift ;;
    --out)   OUT_DIR="${2:?--out needs DIR}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
  shift
done

if [ "$CLEAN" = 1 ]; then
  rm -rf "$BUILD_DIR" "$OUT_DIR"
  note "cleaned $BUILD_DIR and $OUT_DIR"
  exit 0
fi

note "preflight"
for t in git make tar gzip xz bc flex bison nproc; do
  command -v "$t" >/dev/null 2>&1 || die "$t not found — sudo apt install $t"
done
[ -e /usr/include/openssl/ssl.h ] || die "libssl-dev missing — sudo apt install libssl-dev"
[ -e /usr/include/elf.h ]         || die "libelf-dev missing — sudo apt install libelf-dev"
command -v "${CROSS_COMPILE}gcc" >/dev/null 2>&1 \
  || die "${CROSS_COMPILE}gcc not found — sudo apt install gcc-aarch64-linux-gnu"
"${CROSS_COMPILE}gcc" --version | head -1

if [ "$REUSE" = 1 ] && [ -d "$SRC/.git" ]; then
  note "reusing existing tree: $SRC (skipping clone + patch apply)"
else
  note "fetching $BRANCH @ $BASE_REF (shallow)"
  rm -rf "$BUILD_DIR"
  mkdir -p "$SRC"
  git -C "$SRC" init -q
  git -C "$SRC" remote add origin "$REPO"
  if git -C "$SRC" fetch -q --depth 1 origin "$BASE_REF" 2>/dev/null; then
    git -C "$SRC" checkout -q FETCH_HEAD
  else
    # fetch-by-SHA is sometimes refused; fall back to the branch tip and
    # deepen until the pinned commit is reachable
    note "direct SHA fetch refused — fetching branch and deepening"
    git -C "$SRC" fetch -q --depth 1 origin "$BRANCH"
    for _ in 1 2 3 4 5; do
      git -C "$SRC" cat-file -e "${BASE_REF}^{commit}" 2>/dev/null && break
      git -C "$SRC" fetch -q --deepen 100 origin "$BRANCH"
    done
    git -C "$SRC" cat-file -e "${BASE_REF}^{commit}" 2>/dev/null \
      || die "base $BASE_REF not reachable on $BRANCH — override with --base REF"
    git -C "$SRC" checkout -q "$BASE_REF"
  fi
  git -C "$SRC" log --oneline -1

  note "applying vendored patches (git am -3)"
  git -C "$SRC" config user.name  "kernel-build"
  git -C "$SRC" config user.email "kernel-build@localhost"
  # shellcheck disable=SC2086
  git -C "$SRC" am -3 \
    "$HERE"/patches/0001-*.patch \
    "$HERE"/patches/0002-*.patch \
    "$HERE"/patches/0003-*.patch \
    || die "git am failed — inspect $SRC (git am --show-current-patch / --abort);
        on a moved base, 0001 may conflict: keep BOTH the tip's !ttm->pages guard
        and the patch's !IS_ENABLED(CONFIG_ARM64) guard, then git am --continue"
fi

note "config: bcm2712_defconfig + amdgpu-4k.config fragment"
MAKE=(make -C "$SRC" ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE")
"${MAKE[@]}" bcm2712_defconfig
# merge_config.sh resolves .config relative to the CWD; run it from the tree root
( cd "$SRC" && ./scripts/kconfig/merge_config.sh -m .config "$HERE/amdgpu-4k.config" )
"${MAKE[@]}" olddefconfig syncconfig

note "asserting config"
grep -q '^CONFIG_ARM64_4K_PAGES=y' "$SRC/.config" || die "CONFIG_ARM64_4K_PAGES not set"
if grep -q '^CONFIG_ARM64_16K_PAGES=y' "$SRC/.config"; then die "16K pages still set"; fi
grep -q '^CONFIG_DRM_AMDGPU=m' "$SRC/.config" || die "CONFIG_DRM_AMDGPU not =m (patch 0002 missing?)"
KVER=$("${MAKE[@]}" -s kernelrelease)
case "$KVER" in
  *-amdgpu-4k*) ;;
  *) die "unexpected kernelrelease: $KVER (want *-amdgpu-4k+)" ;;
esac
case "$KVER" in
  *16k*) die "16K flavour leaked into release string: $KVER" ;;
esac
note "KVER=$KVER"

if [ -z "$JOBS" ]; then
  MEM_AVAIL_GB=$(awk '/^MemAvailable:/{printf "%d", $2/1048576}' /proc/meminfo)
  JOBS=$(( MEM_AVAIL_GB / 2 ))
  [ "$JOBS" -lt 1 ] && JOBS=1
  NPROC=$(nproc)
  [ "$JOBS" -gt "$NPROC" ] && JOBS=$NPROC
fi
note "building Image + modules (-j$JOBS)"
"${MAKE[@]}" -j"$JOBS" Image modules

note "staging artifacts to $OUT_DIR"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/stage"
"${MAKE[@]}" modules_install INSTALL_MOD_PATH="$OUT_DIR/stage"
# modules_install leaves a build symlink that would dangle on the Pi; drop it
find "$OUT_DIR/stage/lib/modules/$KVER" -maxdepth 1 -name build -type l -delete 2>/dev/null || true
tar -C "$OUT_DIR/stage" -czf "$OUT_DIR/modules-$KVER.tar.gz" lib
gzip -9 -c "$SRC/arch/arm64/boot/Image" > "$OUT_DIR/kernel_2712-4k.img"
gzip -t "$OUT_DIR/kernel_2712-4k.img"
cp "$SRC/.config" "$OUT_DIR/config-$KVER"
echo "$KVER" > "$OUT_DIR/KVER"
( cd "$OUT_DIR" && sha256sum kernel_2712-4k.img "modules-$KVER.tar.gz" "config-$KVER" > SHA256SUMS )
rm -rf "$OUT_DIR/stage"

cat <<EOF

Build complete.
  KVER:  $KVER
  Out:   $OUT_DIR
    kernel_2712-4k.img      $(du -h "$OUT_DIR/kernel_2712-4k.img" | cut -f1)  (gzip'd Image;
                            drop-in for /boot/firmware — config.txt: kernel=kernel_2712-4k.img)
    modules-$KVER.tar.gz   $(du -h "$OUT_DIR/modules-$KVER.tar.gz" | cut -f1)  (lib/modules;
                            amdgpu firmware = firmware-amd-graphics pkg)
    config-$KVER            exact .config
    KVER, SHA256SUMS
EOF
