### IMPORTANT: Please create a backup image of your current Windows installation before testing.

This project is still in its early stages and has not yet been tested on the internal NVMe drive.

Hopefully, the HP Elite Folio will eventually be supported by the official Debian ARM64 image, making this custom image builder obsolete.

--------------------------------------------------------------------------------------------------

# Linux Support for HP Elite Folio (Qualcomm Snapdragon 8cx Gen 2 / SC8180X)

Device Tree, Debian 13 (Trixie) ARM64 hardware enablement package (`hp-elite-folio-support`),
and Net-Install USB image builder for the **HP Elite Folio**.

## Working Hardware (Debian 13 ARM64, Linux 6.12)

- **GPU & Display:** Adreno 680 hardware acceleration (`msm` / Freedreno), 1920x1280 eDP panel (180-degree rotated)
- **Backlight:** Hardware PWM backlight via PMC8180C LPG (`pwm-backlight`)
- **Internal Storage:** Native NVMe SSD on PCIe2 (`1c18000.pcie`, PCIe Gen3 x2)
- **USB-C:** Both USB-C ports (`usb@a6f8800` and `usb@a8f8800`)
- **Wi-Fi:** Qualcomm QCA6390 (`ath11k_pci` on PCIe0, using board data extracted locally from your Windows installation)
- **Input:** I2C-HID Keyboard, Synaptics Touchpad, Wacom Pen & Touchscreen
- **Power & Thermal:** CPUFreq hardware scaling (`qcom-cpufreq-hw`), 26 TSENS thermal sensors with active 85 C passive CPU throttling, Lid Switch (`SW_LID`), Native IC17 SBS Smart Battery

## Current Limitations

- **Internal Bluetooth (QCA6390 UART13):** Disabled (USB Bluetooth dongles work natively)
- **Internal Speakers & Microphone (ADSP):** Disabled (USB-C audio adapters/headsets work natively via `snd-usb-audio`)

---

## Step-by-Step Fresh Installation (Net-Install USB Stick)

Because the HP Elite Folio requires a Linux Device Tree (`acpi=off`) and Qualcomm SC8180X
drivers at boot time, stock Debian ISOs will not boot directly. Use this repo's Net-Install
USB image (~580 MiB, fits on any **1 GB+ USB stick**).

### 1. Build the Net-Install Image (on any Debian/Ubuntu PC)

```sh
sudo apt update
sudo apt install -y mmdebstrap qemu-user-static squashfs-tools \
                    dosfstools e2fsprogs parted gdisk cpp device-tree-compiler dpkg-dev make git
git clone https://github.com/LLemonLauncher/hp-elite-folio-linux.git
cd hp-elite-folio-linux
make deb
sudo python3 installer/build-netinst-img.py
```

### 2. Flash the Net-Install Image to USB Stick A (1 GB+)

Check your USB stick device name with `lsblk` (for example `/dev/sdd`), write the image, and move the backup GPT header to the end of the stick:

```sh
sudo dd if=build/hp-elite-folio-netinst.img of=/dev/sdX bs=4M status=progress conv=fsync
sudo sgdisk -e /dev/sdX
```

### 3. One-Click Firmware Extraction in Windows (30 seconds, bypasses BitLocker)

Windows BitLocker encrypts `C:` by default, so Linux cannot read HP's two proprietary board
firmware files (`board.bin` for QCA6390 Wi-Fi and `qcdxkmsuc8180.mbn` for Adreno 680 GPU)
while booted from USB. The flashed USB stick includes a dedicated Windows-visible partition
(**`FOLIO_FW`**) with a 1-click helper:

1. Boot your HP Elite Folio into **Windows** normally and plug in **USB Stick A**.
2. Open File Explorer -> click the drive **`FOLIO_FW`**.
3. Double-click **`EXTRACT_FIRMWARE.bat`** (no Administrator rights required).
4. Wait ~10 seconds until **`SUCCESS!`** appears — both verified files (~72 KB total) are now saved in `FOLIO_FW\firmware\`.
5. *(Recommended)* Keep a personal backup copy of that `firmware\` folder in case you ever wipe Windows later.

*(If BitLocker is disabled on your HP Elite Folio, you can skip Step 3 — the Linux installer extracts both files automatically and read-only from your Windows NTFS partition.)*

### 4. Boot the HP Elite Folio & Install Debian 13 ARM64

1. Disable **Secure Boot** in the HP Elite Folio BIOS (`F10` at startup -> *Security* -> *Secure Boot Configuration*) if still enabled.
2. Plug **USB Stick A** (Net-Installer) into one USB-C port — and if installing onto a second USB stick, plug **USB Stick B** (16 GB+) into the second USB-C port.
3. Power on and press **`F9`** (Boot Device Options) -> select **USB Stick A**.
4. In the guided installer (`folio-install`):
   - Connect to Wi-Fi (`nmtui`)
   - Select your target drive (USB stick B or internal NVMe SSD)
   - Set hostname, username, password, keyboard layout, and desktop (`KDE Plasma Wayland`)
   - Wait for Debian 13 + `hp-elite-folio-support` + firmware to finish installing automatically.
5. Power off, unplug **USB Stick A**, power on, press **`F9`**, and boot your freshly installed Debian 13 system!

*(Tip: Because the USB-C orientation controller in the ADSP is disabled, if a USB stick is not
detected, simply unplug it, flip the USB-C connector 180 degrees, and plug it back in.)*

---

## Manual Package Install (on an already running Debian 13 ARM64 system)

```sh
sudo apt update
sudo apt install -y firmware-qcom-soc firmware-atheros ./hp-elite-folio-support_0.1.0_arm64.deb
sudo folio-extract-firmware /path/to/firmware-dir   # or omit path if Windows BitLocker is disabled
sudo update-initramfs -u
sudo update-grub
```

## Legal & Firmware Notice

This repository contains **zero proprietary binaries or vendor dumps**.
- Standard Qualcomm GPU (`a630_sqe.fw`, `a640_gmu.bin`) and Wi-Fi (`amss.bin`, `m3.bin`) firmware is installed directly from official Debian `non-free-firmware` packages (`firmware-qcom-soc`, `firmware-atheros`).
- Both board-specific HP firmware files (`qcdxkmsuc8180.mbn` for Adreno 680 ZAP and `board.bin` for QCA6390 Wi-Fi `qmi-board-id=23`) are extracted locally on the user's own machine (strictly read-only) from their pre-installed Windows DriverStore using `EXTRACT_FIRMWARE.bat` or `folio-extract-firmware`.
