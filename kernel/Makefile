# kernel/Makefile — build.sh wrapper (x86 -> ARM64 cross-build) + .deb packaging.
#
#   make -C kernel          build the kernel (see build.sh --help)
#   make -C kernel deb      package kernel/out/ into dist/*.deb (build first)
#   make -C kernel check    build the deb + inspect + syntax checks
#   make -C kernel clean    remove build/, out/ and dist/
#
# Deb version: <KVER>-<git describe> with '-' -> '+' (dpkg-valid): the kernel
# identity stays the upstream part, the stack release the revision part.
# Override: make deb VERSION=...  CI uses the same targets after build.sh.

PKG        := rpi5-amdgpu-kernel
KVER       := $(shell cat out/KVER 2>/dev/null)
RAW_VERSION := $(shell git describe --tags --always --dirty 2>/dev/null || echo 0)
REV        := $(shell echo $(RAW_VERSION) | sed -e 's/^v//' -e 's/-/+/g' -e 's/^[^0-9]/0+&/')
VERSION    ?= $(KVER)-$(REV)
MAINTAINER ?= pi <pi@rpi5>
ARCH       := arm64

BUILD := build/deb/$(PKG)_$(VERSION)_$(ARCH)
DEB   := dist/$(PKG)_$(VERSION)_$(ARCH).deb

IMG    := out/kernel_2712-4k.img
MODTAR := out/modules-$(KVER).tar.gz

.PHONY: all deb check clean out-guard

all:
	@./build.sh $(if $(JOBS),--jobs $(JOBS))

# the deb packages out/ and never builds it; fail early with a clear message
out-guard:
	@test -f out/KVER || { echo "error: kernel/out/ not built — run 'make -C kernel' first" >&2; exit 1; }

deb: out-guard $(DEB)

$(DEB): $(BUILD)/DEBIAN/control $(BUILD)/DEBIAN/postinst $(BUILD)/DEBIAN/postrm \
        $(BUILD)/boot/firmware/kernel_2712-4k.img $(BUILD)/lib/modules/$(KVER)/modules.dep
	mkdir -p dist
	dpkg-deb --build --root-owner-group $(BUILD) dist
	@echo "built: $(DEB)"

$(BUILD)/DEBIAN/control: packaging/control Makefile
	mkdir -p $(BUILD)/DEBIAN
	sed -e 's/@VERSION@/$(VERSION)/g' -e 's|@MAINTAINER@|$(MAINTAINER)|g' $< > $@
	[ -n "$$(tail -c1 $@)" ] && echo >> $@ || true

$(BUILD)/DEBIAN/postinst: packaging/postinst
	mkdir -p $(BUILD)/DEBIAN
	install -m 0755 $< $@

$(BUILD)/DEBIAN/postrm: packaging/postrm
	mkdir -p $(BUILD)/DEBIAN
	install -m 0755 $< $@

$(BUILD)/boot/firmware/kernel_2712-4k.img: $(IMG)
	mkdir -p $(dir $@)
	cp -a $< $@

$(BUILD)/lib/modules/$(KVER)/modules.dep: $(MODTAR)
	mkdir -p $(BUILD)
	tar -xzf $< -C $(BUILD)

check: out-guard $(DEB)
	dpkg-deb --info $(DEB)
	dpkg-deb --contents $(DEB) | grep -E 'boot/firmware/kernel_2712-4k.img|lib/modules/.+/modules.dep'
	sh -n packaging/postinst
	sh -n packaging/postrm
	gzip -t $(BUILD)/boot/firmware/kernel_2712-4k.img
	dpkg --compare-versions '$(VERSION)' gt 0
	(cd out && sha256sum -c SHA256SUMS)

clean:
	rm -rf build out dist
	@echo "cleaned build/, out/ and dist/"