PKG_NAME := hp-elite-folio-support
PKG_VER  := 0.2.1
ARCH     := arm64
BUILD    := build
STAGE    := $(BUILD)/pkg
DTB_OUT  := $(BUILD)/sc8180x-hp-elite-folio.dtb
DEB_OUT  := $(BUILD)/$(PKG_NAME)_$(PKG_VER)_$(ARCH).deb

# Override LINUX_SRC to point to a local Linux 6.12 tree (containing arch/arm64/boot/dts/qcom/sc8180x.dtsi
# and include/dt-bindings/) for offline builds. If unset, defaults to build/linux-6.12.
LINUX_SRC ?= $(BUILD)/linux-6.12
DTSI_DIR  ?= $(LINUX_SRC)/arch/arm64/boot/dts/qcom
INC_DIR   ?= $(LINUX_SRC)/include

.PHONY: all dtb deb clean check

all: deb

$(BUILD)/linux-6.12/arch/arm64/boot/dts/qcom/sc8180x.dtsi:
	@mkdir -p $(BUILD)
	[ -d $(BUILD)/linux-6.12/.git ] || git clone --depth=1 --filter=blob:none --sparse --branch v6.12 https://github.com/torvalds/linux.git $(BUILD)/linux-6.12
	git -C $(BUILD)/linux-6.12 sparse-checkout set arch/arm64/boot/dts/qcom include/dt-bindings

dtb: $(DTB_OUT)

$(DTB_OUT): dts/sc8180x-hp-elite-folio.dts
	@if [ ! -f "$(DTSI_DIR)/sc8180x.dtsi" ]; then $(MAKE) $(BUILD)/linux-6.12/arch/arm64/boot/dts/qcom/sc8180x.dtsi; fi
	@mkdir -p $(BUILD)
	cpp -P -nostdinc -undef -D__DTS__ -x assembler-with-cpp \
	    -I "$(INC_DIR)" -I "$(DTSI_DIR)" \
	    dts/sc8180x-hp-elite-folio.dts $(BUILD)/sc8180x-hp-elite-folio.pp
	dtc -I dts -O dtb -o $(DTB_OUT) $(BUILD)/sc8180x-hp-elite-folio.pp
	@echo "Built $(DTB_OUT)"

deb: $(DTB_OUT)
	rm -rf $(STAGE)
	mkdir -p $(STAGE)/DEBIAN \
	         $(STAGE)/usr/share/hp-elite-folio \
	         $(STAGE)/usr/libexec/hp-elite-folio \
	         $(STAGE)/usr/sbin \
	         $(STAGE)/usr/share/initramfs-tools/hooks \
	         $(STAGE)/etc/default/grub.d \
	         $(STAGE)/etc/grub.d \
	         $(STAGE)/etc/modules-load.d \
	         $(STAGE)/etc/modprobe.d \
	         $(STAGE)/etc/environment.d \
	         $(STAGE)/etc/xdg/plasma-workspace/env \
	         $(STAGE)/etc/fonts/conf.d \
	         $(STAGE)/etc/sddm.conf.d \
	         $(STAGE)/etc/X11/xorg.conf.d
	install -m 0644 $(DTB_OUT) $(STAGE)/usr/share/hp-elite-folio/sc8180x-hp-elite-folio.dtb
	install -m 0755 scripts/folio-extract-firmware.sh $(STAGE)/usr/sbin/folio-extract-firmware
	install -m 0755 scripts/folio-kwin-greeter.sh $(STAGE)/usr/libexec/hp-elite-folio/kwin-greeter.sh
	install -m 0755 initramfs/hook-hp-elite-folio $(STAGE)/usr/share/initramfs-tools/hooks/hp-elite-folio
	install -m 0644 config/grub-default.cfg $(STAGE)/etc/default/grub.d/90-hp-elite-folio.cfg
	install -m 0755 config/09_hp_elite_folio $(STAGE)/etc/grub.d/09_hp_elite_folio
	install -m 0644 config/modules-load.conf $(STAGE)/etc/modules-load.d/hp-elite-folio.conf
	install -m 0644 config/modprobe.conf $(STAGE)/etc/modprobe.d/hp-elite-folio.conf
	install -Dm644 config/sleep-no-suspend.conf $(STAGE)/etc/systemd/sleep.conf.d/10-folio-no-suspend.conf
	install -Dm644 config/nm-stable-mac.conf $(STAGE)/etc/NetworkManager/conf.d/91-folio-stable-mac.conf
	install -Dm755 scripts/folio-input-fix.sh $(STAGE)/usr/libexec/hp-elite-folio/folio-input-fix.sh
	install -Dm755 scripts/xournalpp-x11.sh $(STAGE)/usr/libexec/hp-elite-folio/xournalpp-x11
	install -Dm644 config/folio-input-fix.desktop $(STAGE)/etc/xdg/autostart/folio-input-fix.desktop
	install -Dm644 config/sddm-kwinoutputconfig.json $(STAGE)/etc/skel/.config/kwinoutputconfig.json
	install -Dm644 config/nm-wifi-powersave-off.conf $(STAGE)/etc/NetworkManager/conf.d/90-folio-wifi-powersave-off.conf
	install -m 0644 config/environment.conf $(STAGE)/etc/environment.d/60-hp-elite-folio.conf
	install -m 0755 config/plasma-env.sh $(STAGE)/etc/xdg/plasma-workspace/env/60-hp-elite-folio.sh
	install -m 0644 config/fontconfig-subpixel.conf $(STAGE)/etc/fonts/conf.d/65-hp-elite-folio-subpixel.conf
	install -m 0644 config/kcminputrc $(STAGE)/etc/xdg/kcminputrc
	install -m 0644 config/sddm-kwinoutputconfig.json $(STAGE)/usr/share/hp-elite-folio/sddm-kwinoutputconfig.json
	install -m 0644 config/sddm.conf $(STAGE)/etc/sddm.conf.d/50-hp-elite-folio.conf
	install -m 0644 config/xorg-msm.conf $(STAGE)/etc/X11/xorg.conf.d/25-hp-elite-folio.conf
	install -m 0644 debian/control $(STAGE)/DEBIAN/control
	install -m 0644 debian/conffiles $(STAGE)/DEBIAN/conffiles
	install -m 0755 debian/postinst $(STAGE)/DEBIAN/postinst
	install -m 0755 debian/postrm $(STAGE)/DEBIAN/postrm
	dpkg-deb --root-owner-group --build $(STAGE) $(DEB_OUT)
	@echo "Built $(DEB_OUT)"

clean:
	rm -rf $(BUILD)
