# Build the mi50-bar-resize .deb with plain dpkg-deb (no debhelper).
# Version comes from git describe; '-' becomes '+' and a non-digit
# start gets a '0+' prefix, to stay dpkg-version-valid.

PKG        := mi50-bar-resize
RAW_VERSION := $(shell git describe --tags --always --dirty 2>/dev/null || echo 0)
VERSION    ?= $(shell echo $(RAW_VERSION) | sed -e 's/^v//' -e 's/-/+/g' -e 's/^[^0-9]/0+&/')
MAINTAINER ?= pi <pi@rpi5>
ARCH       := all

BUILD := build/$(PKG)_$(VERSION)_$(ARCH)
DEB   := dist/$(PKG)_$(VERSION)_$(ARCH).deb

.PHONY: all deb check clean
all: deb

deb: $(DEB)

$(DEB): $(BUILD)/DEBIAN/control $(BUILD)/DEBIAN/postinst $(BUILD)/DEBIAN/postrm \
        $(BUILD)/DEBIAN/conffiles $(BUILD)/usr/sbin/$(PKG).sh \
        $(BUILD)/lib/systemd/system/$(PKG).service \
        $(BUILD)/etc/modprobe.d/99-blacklist-amdgpu.conf \
        $(BUILD)/etc/modprobe.d/amdgpu.conf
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

$(BUILD)/usr/sbin/$(PKG).sh: $(PKG).sh
	mkdir -p $(BUILD)/usr/sbin
	install -m 0755 $< $@

$(BUILD)/lib/systemd/system/$(PKG).service: $(PKG).service
	mkdir -p $(BUILD)/lib/systemd/system
	install -m 0644 $< $@

$(BUILD)/DEBIAN/conffiles: packaging/conffiles
	mkdir -p $(BUILD)/DEBIAN
	install -m 0644 $< $@

$(BUILD)/etc/modprobe.d/%.conf: modprobe.d/%.conf
	mkdir -p $(BUILD)/etc/modprobe.d
	install -m 0644 $< $@

check: $(DEB)
	dpkg-deb --info $(DEB)
	dpkg-deb --contents $(DEB)
	bash -n $(PKG).sh
	sh -n packaging/postinst
	sh -n packaging/postrm

clean:
	rm -rf build dist