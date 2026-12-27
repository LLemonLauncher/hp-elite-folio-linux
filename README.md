# Linux Support for HP Elite Folio (Snapdragon 8cx Gen 2 / SC8180X)

Hardware enablement package (`hp-elite-folio-support`) and Device Tree for running
**Debian 13 (Trixie) ARM64** natively in Device Tree mode on the **HP Elite Folio**.

## Working Hardware (Tested on Debian 13, Linux 6.12 ARM64)

- **GPU & Display:** Adreno 680 hardware acceleration (`msm` / Freedreno), 1920x1280 eDP panel with 180-degree rotation
- **Backlight:** Hardware PWM backlight via PMC8180C LPG (`pwm-backlight`)
- **Internal Storage:** Native NVMe SSD on PCIe2 (`1c18000.pcie`, PCIe Gen3 x2)
- **Wi-Fi:** Qualcomm QCA6390 (`ath11k_pci` on PCIe0)
- **Input:** I2C-HID Keyboard, Synaptics Touchpad, Wacom Pen & Touchscreen (with 180-degree orientation defaults)
- **Power & Thermal:** CPUFreq hardware scaling (`qcom-cpufreq-hw`), 26 TSENS thermal sensors with active 85 C passive CPU throttling, Lid Switch (`SW_LID`), Native IC17 SBS Smart Battery

## Known Limitations (Not Yet Enabled)

- **Internal Bluetooth (QCA6390 UART13):** Currently disabled (USB Bluetooth dongles work via standard Linux drivers)
- **Internal Speakers & Microphone (ADSP):** Currently disabled (USB-C audio adapters/headsets work via `snd-usb-audio`)

## Legal & Firmware Notice

This repository contains **zero proprietary binaries or vendor dumps**.
- Standard Qualcomm GPU and Wi-Fi firmware (`a630_sqe.fw`, `a640_gmu.bin`, `ath11k/QCA6390/hw2.0/*`) is installed from official Debian `non-free-firmware` packages (`firmware-qcom-soc`, `firmware-atheros`).
- The board-signed 14 KB Adreno ZAP shader (`qcdxkmsuc8180.mbn`) is extracted locally on the user's own device (read-only) from their pre-installed Windows partition using `sudo folio-extract-firmware`.

## Quick Install (on Debian 13 ARM64)

```sh
sudo apt update
sudo apt install -y firmware-qcom-soc firmware-atheros ./hp-elite-folio-support_4.0.0_arm64.deb
sudo folio-extract-firmware
sudo update-initramfs -u
sudo update-grub
```

## Building the `.deb` Locally

```sh
make deb
```
