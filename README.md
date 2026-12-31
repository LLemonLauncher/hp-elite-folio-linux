### IMPORTANT: Please create a backup image of your current Windows installation before testing. **WARNING: Installing Debian onto the internal NVMe SSD currently wipes the ENTIRE drive including Windows — even if you already shrank Windows and freed up a second partition. Dual-boot on the NVMe is not supported yet, and you do NOT need to touch the NVMe — install onto a separate USB drive for now.**

> **Before booting from the installer USB stick (Read First):**
> - **Charge first:** The net-install downloads desktop packages and takes **10–15 minutes** — charge the Folio as much as possible (or keep it plugged in) beforehand.
> - **Don't get discouraged by `F9`:** The `F9` boot window is tiny (~0.3 s right after pressing Power). Missing it and landing in Windows on the first tries is normal — just try again.
> - **Use Shut down, not Restart:** In Windows, always choose **Shut down** and boot with the physical **Power button** (*Restart* usually boots straight back into Windows).
> - **If `F9` keeps missing:** While in Windows, unplug the USB stick, shut down completely, wait until it is fully off, plug the USB stick into the **other USB-C port**, then power on and spam `F9`.
> - **Power Off quirk:** Selecting *Power Off* from Linux or the installer USB currently triggers an automatic reboot instead of a true shutdown — if you want to boot back into Linux/USB, start spamming `F9` immediately after clicking *Power Off*.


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
USB image (~580 MiB, fits on any **1 GB+ USB stick**) and a second target USB stick (**16 GB+**)
to install Debian 13 ARM64.

### 1. Extract the Two Firmware Files from Windows (on your HP Elite Folio)

Because we cannot legally redistribute Qualcomm/HP proprietary firmware in this repository (and
Windows BitLocker blocks Linux from reading `C:` automatically), first extract these two small
files (~72 KB total) from your own Windows installation on the HP Elite Folio:

- **`board.bin`** — QCA6390 Wi-Fi board data (`57,900` bytes, SHA-256: `c86f545b3fd0bad27e06a80880ec031a82b5175bbd3b056eb1cfebe2f6321d22`)
- **`qcdxkmsuc8180.mbn`** — Adreno 680 GPU ZAP shader (`14,240` bytes, SHA-256: `02dae5367e3dd77690db5a7181e1fe808b078da1afdd04825a10a29222a0fc5a`)

**Easiest method (PowerShell one-liner, no Administrator rights required):**
Open PowerShell in Windows on your HP Elite Folio and run:

    irm https://raw.githubusercontent.com/LLemonLauncher/hp-elite-folio-linux/main/scripts/copy-firmware-from-windows.ps1 | iex

It extracts both verified files into `hp-elite-folio-firmware\` on your Desktop and prints their exact paths.

**Alternative (offline / 1-click ZIP):**
1. Boot your HP Elite Folio into **Windows**.
2. Download this repository as a ZIP (or download `scripts/EXTRACT_FIRMWARE.bat` and `scripts/copy-firmware-from-windows.ps1` into the same folder).
3. Double-click **`EXTRACT_FIRMWARE.bat`** and wait ~10 seconds for **`SUCCESS!`**.
4. Both verified files are now saved inside the newly created **`firmware\`** folder next to the script. Copy them to your Linux build PC (and keep a personal backup copy in case you ever wipe Windows).

### 2. Clone the Repo & Drop Both Firmware Files into the Top-Level Folder (on any Debian/Ubuntu PC)

```sh
sudo apt update
sudo apt install -y mmdebstrap qemu-user-static squashfs-tools \
                    dosfstools e2fsprogs parted gdisk cpp device-tree-compiler dpkg-dev make git
git clone https://github.com/LLemonLauncher/hp-elite-folio-linux.git
cd hp-elite-folio-linux
```

Now copy **`board.bin`** and **`qcdxkmsuc8180.mbn`** directly into this top-level
**`hp-elite-folio-linux/`** directory (right next to `Makefile` and `README.md`):

```text
hp-elite-folio-linux/
├── board.bin
├── qcdxkmsuc8180.mbn
├── Makefile
├── README.md
└── ...
```

*(Both filenames and `*.img` are listed in `.gitignore` so they will never be committed to Git by accident.)*

### 3. Build the Support Package & Net-Install USB Image

```sh
make deb
sudo python3 installer/build-netinst-img.py
```

The builder automatically detects `board.bin` and `qcdxkmsuc8180.mbn` in the top-level
`hp-elite-folio-linux/` directory, verifies their SHA-256 checksums, bakes them straight into
the image, and creates **`hp-elite-folio-netinst.img`** right in the top-level directory.

*(If either file is missing or has an unexpected SHA-256 checksum, the script will warn you
individually what will stop working and ask `Do you want to continue anyway? [y/N]` before building.)*

### 4. Flash `hp-elite-folio-netinst.img` to USB Stick A (1 GB+)

Check your USB stick device name with `lsblk` (for example `/dev/sdd`), flash the image directly
from the top-level directory, and move the backup GPT header to the end of the stick:

```sh
sudo dd if=hp-elite-folio-netinst.img of=/dev/sdX bs=4M status=progress conv=fsync
sudo sgdisk -e /dev/sdX
```

### 5. Boot the HP Elite Folio & Install Debian 13 ARM64

1. Disable **Secure Boot** in the HP Elite Folio BIOS (`F10` at startup -> *Security* -> *Secure Boot Configuration*) if still enabled.
2. Plug **USB Stick A** (1 GB+ Net-Installer) into one USB-C port and **USB Stick B** (16 GB+ target drive) into the second USB-C port.
3. Power on, press **`F9`** (Boot Device Options) repeatedly, and select **USB Stick A**.
4. In the guided installer (`folio-install`) — no extra steps needed on the Folio:
   - Connect to Wi-Fi (`nmtui`)
   - Select your target drive (**USB Stick B**)
   - Set hostname, username, password, keyboard layout, and desktop (`KDE Plasma Wayland`)
   - Wait for Debian 13 + `hp-elite-folio-support` + your baked-in Wi-Fi & GPU firmware to finish installing automatically.
5. Power off, unplug **USB Stick A**, power on, press **`F9`**, and boot your freshly installed Debian 13 system!

*(Tip: Because the USB-C orientation controller in the ADSP is disabled, if a USB stick is not
detected, simply unplug it, flip the USB-C connector 180 degrees, and plug it back in.)*

*(Fallback: If you intentionally built the image without firmware, the flashed stick also includes
a small Windows-visible `FOLIO_FW` partition with `EXTRACT_FIRMWARE.bat` so you can still extract
the two files later under Windows.)*

---

## Manual Package Install (on an already running Debian 13 ARM64 system)

```sh
sudo apt update
sudo apt install -y firmware-qcom-soc firmware-misc-nonfree firmware-atheros ./hp-elite-folio-support_0.2.1_arm64.deb
sudo folio-extract-firmware /path/to/firmware-dir   # or omit path if Windows BitLocker is disabled
sudo update-initramfs -u
sudo update-grub
```

## Legal & Firmware Notice

This repository contains **zero proprietary binaries or vendor dumps**.
- Standard Qualcomm GPU (`a630_sqe.fw`, `a640_gmu.bin`) and Wi-Fi (`amss.bin`, `m3.bin`) firmware is installed directly from official Debian `non-free-firmware` packages (`firmware-qcom-soc`, `firmware-atheros`).
- Both device-specific HP firmware files (`qcdxkmsuc8180.mbn` for Adreno 680 GPU acceleration and `board.bin` for QCA6390 Wi-Fi `qmi-board-id=23`) must be extracted locally by the user from their own Windows installation and placed into the local repository directory when building the image.
