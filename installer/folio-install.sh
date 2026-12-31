#!/bin/bash
# Guided Debian 13 (Trixie) ARM64 Net-Installer for HP Elite Folio (SC8180X)
# Runs automatically on TTY1 of the HP Elite Folio Net-Install USB image.
set -euo pipefail

export TERM="${TERM:-linux}"
GITHUB_REPO="LLemonLauncher/hp-elite-folio-linux"
MEDIA_DIR="/mnt/folio-installer-media"
FALLBACK_DEB_DIR="/usr/local/share/folio-installer"
TARGET="/target"
LOG_FILE="/tmp/folio-install.log"

# Silence kernel console logs so dmesg lines NEVER overwrite the TUI menu
dmesg -n 1 2>/dev/null || true

# Comfortable readable console font on the 1920x1280 13.5" eDP screen
for fnt in /usr/share/consolefonts/Uni3-Terminus24x12.psf.gz /usr/share/consolefonts/Lat15-Terminus24x12.psf.gz /usr/share/consolefonts/Lat15-Terminus20x10.psf.gz; do
    if [ -f "$fnt" ]; then
        setfont "$fnt" 2>/dev/null || true
        break
    fi
done

cleanup_target() {
    set +e
    umount -R "$TARGET" 2>/dev/null || true
}
trap cleanup_target EXIT

die_box() {
    # Restore real console TTY before launching whiptail / recovery shell so:
    # 1) tee -a "$LOG_FILE" closes cleanly (no infinite loop when running `cat $LOG_FILE`)
    # 2) bash starts interactively with a proper prompt
    if [ -c /dev/tty0 ]; then
        exec </dev/tty0 >/dev/tty0 2>&1
    elif [ -c /dev/console ]; then
        exec </dev/console >/dev/console 2>&1
    fi
    clear
    whiptail --title "Installation Error" --msgbox "$1\n\nLog saved at: $LOG_FILE\nPress OK to drop to a recovery shell." 14 74 || true
    clear
    echo "========================================================================"
    echo "  Recovery Shell — view log with:  less $LOG_FILE"
    echo "  or last 40 lines:                tail -n 40 $LOG_FILE"
    echo "  Restart installer:               /usr/local/sbin/folio-install"
    echo "========================================================================"
    exec /bin/bash -i
}

ensure_dns() {
    # Fix missing, empty, broken-symlink, or systemd-resolved stub resolv.conf
    if [ -L /etc/resolv.conf ] && [ ! -e /etc/resolv.conf ]; then
        rm -f /etc/resolv.conf
    fi
    if [ ! -s /etc/resolv.conf ] || ! grep -qE '^nameserver[[:space:]]+[0-9]' /etc/resolv.conf 2>/dev/null || grep -qE '^nameserver[[:space:]]+127\.' /etc/resolv.conf 2>/dev/null; then
        rm -f /etc/resolv.conf
        printf 'nameserver 1.1.1.1\nnameserver 9.9.9.9\n' > /etc/resolv.conf
        echo "[net] Wrote fallback /etc/resolv.conf (1.1.1.1, 9.9.9.9)" >>"$LOG_FILE"
    fi
}

sync_clock_http() {
    # With acpi=off the RTC is not initialized, so the system clock can be months
    # behind (breaking HTTPS/TLS cert checks). Sync UTC clock from plain HTTP Date header.
    local http_date
    http_date="$(curl -4 -fsI --connect-timeout 6 http://deb.debian.org/debian/ 2>>"$LOG_FILE" \
        | awk -F': ' 'tolower($1)=="date"{sub(/\r$/,"",$2); print $2; exit}' || true)"
    if [ -n "$http_date" ]; then
        if date -u -s "$http_date" >>"$LOG_FILE" 2>&1; then
            echo "[time] Synced system clock via HTTP Date: $(date -u)" >>"$LOG_FILE"
            return 0
        fi
    fi
    return 1
}

check_online() {
    ensure_dns
    # First test plain HTTP (works even if clock is wrong), then sync clock & verify HTTPS
    if curl -4 -fsI --connect-timeout 5 http://deb.debian.org/debian/ >/dev/null 2>>"$LOG_FILE" || curl -fsI --connect-timeout 5 http://deb.debian.org/debian/ >/dev/null 2>>"$LOG_FILE"; then
        sync_clock_http || true
        if curl -4 -fsI --connect-timeout 6 https://deb.debian.org/debian/ >/dev/null 2>>"$LOG_FILE" || curl -fsI --connect-timeout 6 https://deb.debian.org/debian/ >/dev/null 2>>"$LOG_FILE"; then
            return 0
        fi
    fi
    return 1
}

wait_for_online() {
    local tries="${1:-5}"
    local i
    for i in $(seq 1 "$tries"); do
        if check_online; then
            return 0
        fi
        sleep 2
    done
    return 1
}

# Wait briefly for udev / NVMe / PCIe probing to settle before showing UI
clear
echo "HP Elite Folio Net-Installer: initializing hardware (NVMe, Wi-Fi, Input)..."
for m in nvme phy_qcom_qmp_pcie sbs_battery qcom_tsens ntfs3; do
    modprobe "$m" 2>/dev/null || true
done
udevadm settle --timeout=10 2>/dev/null || true

# Extract HP board-specific Wi-Fi BDF (board.bin) & GPU ZAP shader (if not already baked in)
if [ -x /usr/local/sbin/folio-extract-firmware ]; then
    /usr/local/sbin/folio-extract-firmware >>"$LOG_FILE" 2>&1 || true
fi

# Unblock & reload ath11k_pci now that QCA6390/hw2.0/board.bin is in place
rm -f /etc/modprobe.d/folio-installer-defer-wifi.conf
modprobe -r ath11k_pci 2>/dev/null || true
sleep 0.5
modprobe ath11k_pci 2>/dev/null || true
rfkill unblock all 2>/dev/null || true

# Wait up to 8 seconds for Wi-Fi interface (wlp* / wlan*) to come up
for _i in 1 2 3 4 5 6 7 8; do
    if ls -d /sys/class/net/wl* >/dev/null 2>&1; then
        break
    fi
    sleep 1
done

nmcli general status >/dev/null 2>&1 || true
sleep 1
clear

# 1. Welcome
whiptail --title "HP Elite Folio - Debian 13 ARM64 Net-Installer" --msgbox \
"Welcome to the HP Elite Folio Debian 13 (Trixie) ARM64 Net-Installer!

This installer will:
  1. Connect to your Wi-Fi network & sync the system clock
  2. Partition and format your chosen target drive (USB stick or NVMe SSD)
  3. Download and install Debian 13 ARM64 + Desktop Environment
  4. Install hp-elite-folio-support and configure your Adreno 680 GPU
     & QCA6390 Wi-Fi firmware automatically

Tip: If a second USB-C stick is not detected, unplug it, flip the
USB-C connector 180 degrees, and plug it back in." 19 76

# 2. Step 1/4: Wi-Fi / Network setup (only prompt if not already online)
FIRST_NET_PROMPT=1
while ! check_online; do
    clear
    if ! ls -d /sys/class/net/wl* >/dev/null 2>&1 && ! ls -d /sys/class/net/en* /sys/class/net/eth* >/dev/null 2>&1; then
        FW_CHOICE=$(whiptail --title "Action Required: HP Wi-Fi Firmware Missing" --menu \
"No Wi-Fi adapter was detected (board.bin was not included during image
build, and Windows BitLocker blocks reading it automatically).

One-time 30-second fix in Windows (no Admin rights required):
  1. Reboot into Windows on this HP Elite Folio.
  2. Plug in this USB stick and open drive 'FOLIO_FW' in Explorer.
  3. Double-click 'EXTRACT_FIRMWARE.bat' and wait for SUCCESS.
  4. Restart, press F9, and boot from this USB stick again!

Alternative: Plug in an Android phone (USB Tethering) or USB-Ethernet." 20 76 3 \
            "REBOOT" "Reboot into Windows now to run EXTRACT_FIRMWARE.bat" \
            "RETRY"  "I plugged in USB Tethering / USB Ethernet -> Open nmtui" \
            "SHELL"  "Drop to a root shell (advanced)" 3>&1 1>&2 2>&3) || FW_CHOICE="SHELL"
        case "$FW_CHOICE" in
            REBOOT) reboot; sleep 5 ;;
            SHELL)  clear; exec /bin/bash -i ;;
            RETRY)  ;;
        esac
    elif [ "$FIRST_NET_PROMPT" -eq 1 ]; then
        FIRST_NET_PROMPT=0
        whiptail --title "Step 1/4: Connect to Wi-Fi" --msgbox \
"Next, the Wi-Fi selector (nmtui) will open.

1. Select your Wi-Fi network and press Enter.
2. Enter your Wi-Fi password and wait for the '*' next to the network.
3. Press Escape or select <Quit> to continue the installation." 13 74
    fi

    nmcli device wifi rescan 2>/dev/null || true
    sleep 1
    clear
    nmtui-connect || true

    clear
    echo "Verifying internet connection and syncing system clock..."
    if ! wait_for_online 6; then
        LAST_ERR="$(tail -n 3 "$LOG_FILE" 2>/dev/null | tr '\n' ' ' | cut -c1-160 || true)"
        clear
        if ! whiptail --title "Network Check Failed" --yesno \
"Could not reach https://deb.debian.org/debian/ yet.

Clock (UTC): $(date -u '+%Y-%m-%d %H:%M:%S')
Last message: ${LAST_ERR:-none}

Retry Wi-Fi / network setup?" 14 72; then
            die_box "Internet access is required for Net-Install."
        fi
    fi
done

# 3. Detect installer's own disk so we NEVER offer it as a target
INST_PART="$(findmnt -nro SOURCE "$MEDIA_DIR" 2>/dev/null || findmnt -nro SOURCE /run/folio-installer-media 2>/dev/null || true)"
INST_DISK=""
if [ -n "$INST_PART" ]; then
    INST_DISK="/dev/$(lsblk -no PKNAME "$INST_PART" 2>/dev/null | head -n1)"
fi
if [ -z "$INST_DISK" ] || [ "$INST_DISK" = "/dev/" ]; then
    INST_PART="$(lsblk -nrpo NAME,LABEL 2>/dev/null | awk '$2=="FOLIO_INST"{print $1; exit}' || true)"
    if [ -n "$INST_PART" ]; then
        INST_DISK="/dev/$(lsblk -no PKNAME "$INST_PART" 2>/dev/null | head -n1)"
    fi
fi

while true; do
    MENU_ITEMS=()
    while IFS='|' read -r dname dsize dtran dmodel; do
        [ -n "$dname" ] || continue
        [ "$dname" = "$INST_DISK" ] && continue
        case "$dname" in /dev/loop*|/dev/ram*|/dev/zram*) continue ;; esac
        dmodel="$(echo "${dmodel:-Unknown}" | tr -s ' ')"
        MENU_ITEMS+=("$dname" "${dsize} | ${dtran:-disk} | ${dmodel}")
    done < <(lsblk -dnrpo NAME,SIZE,TRAN,MODEL | awk '{print $1 "|" $2 "|" $3 "|" substr($0, index($0,$4))}')

    MENU_ITEMS+=("RESCAN" "Rescan disks (e.g. after plugging/flipping USB-C stick)")

    clear
    CHOICE=$(whiptail --title "Step 2/4: Select Target Disk" --menu \
"Choose the disk where Debian 13 will be installed.\nThe installer USB stick (${INST_DISK:-unknown}) is hidden for safety." 18 76 8 \
        "${MENU_ITEMS[@]}" 3>&1 1>&2 2>&3) || die_box "Installation cancelled by user."

    if [ "$CHOICE" = "RESCAN" ]; then
        udevadm settle --timeout=5 2>/dev/null || true
        sleep 2
        continue
    fi
    TARGET_DISK="$CHOICE"
    break
done

DISK_DESC="$(lsblk -dnro SIZE,TRAN,MODEL "$TARGET_DISK" | tr -s ' ')"
clear
CONFIRM=$(whiptail --title "FINAL WARNING - DATA ERASURE" --inputbox \
"ALL DATA on the following drive will be PERMANENTLY ERASED:

  Device: $TARGET_DISK
  Info:   $DISK_DESC

Type YES (all caps) to proceed:" 15 72 3>&1 1>&2 2>&3) || die_box "Installation cancelled."
[ "$CONFIRM" = "YES" ] || die_box "Confirmation did not match 'YES'. No changes were made."

# 4. User, password, hostname, keyboard, desktop
clear
HOSTNAME_VAL=$(whiptail --title "Step 3/4: System Name" --inputbox "Enter a hostname for your Folio:" 10 60 "elite-folio" 3>&1 1>&2 2>&3) || die_box "Cancelled."
HOSTNAME_VAL="$(echo "$HOSTNAME_VAL" | tr -cd 'a-zA-Z0-9-')"
[ -n "$HOSTNAME_VAL" ] || HOSTNAME_VAL="elite-folio"

while true; do
    clear
    USERNAME=$(whiptail --title "Step 3/4: Create User" --inputbox "Enter your Linux username (lowercase letters/numbers):" 10 64 "folio" 3>&1 1>&2 2>&3) || die_box "Cancelled."
    if echo "$USERNAME" | grep -qE '^[a-z_][a-z0-9_-]{1,30}$' && [ "$USERNAME" != "root" ]; then
        break
    fi
    whiptail --msgbox "Invalid username. Use lowercase letters, digits, '-' or '_'." 9 60
done

while true; do
    clear
    PASS1=$(whiptail --title "Step 3/4: User Password" --passwordbox "Enter password for user '$USERNAME' (also used for sudo):" 10 64 3>&1 1>&2 2>&3) || die_box "Cancelled."
    PASS2=$(whiptail --title "Step 3/4: Confirm Password" --passwordbox "Re-enter password for '$USERNAME':" 10 64 3>&1 1>&2 2>&3) || die_box "Cancelled."
    if [ -n "$PASS1" ] && [ "$PASS1" = "$PASS2" ]; then
        break
    fi
    whiptail --msgbox "Passwords were empty or did not match. Please try again." 9 60
done

clear
KEYMAP_CHOICE=$(whiptail --title "Step 3/4: Language & Keyboard" --menu "Select system language and keyboard layout:" 16 74 6 \
    "en_de" "English system + German keyboard (QWERTZ, Europe/Berlin)" \
    "de"    "German system + German keyboard (QWERTZ, Europe/Berlin)" \
    "us"    "US English + US keyboard (QWERTY, UTC)" \
    "uk"    "UK English + UK keyboard (Europe/London)" \
    "fr"    "French + French keyboard (AZERTY, Europe/Paris)" \
    "se"    "Swedish + Swedish keyboard (Europe/Stockholm)" 3>&1 1>&2 2>&3) || KEYMAP_CHOICE="en_de"

case "$KEYMAP_CHOICE" in
    en_de) KEYMAP="de"; LOCALE="en_US.UTF-8"; TZ="Europe/Berlin" ;;
    de)    KEYMAP="de"; LOCALE="de_DE.UTF-8"; TZ="Europe/Berlin" ;;
    uk)    KEYMAP="gb"; LOCALE="en_GB.UTF-8"; TZ="Europe/London" ;;
    fr)    KEYMAP="fr"; LOCALE="fr_FR.UTF-8"; TZ="Europe/Paris" ;;
    se)    KEYMAP="se"; LOCALE="sv_SE.UTF-8"; TZ="Europe/Stockholm" ;;
    *)     KEYMAP="us"; LOCALE="en_US.UTF-8"; TZ="UTC" ;;
esac

clear
DESKTOP=$(whiptail --title "Step 4/4: Desktop Environment" --menu "Choose installation profile:" 14 72 3 \
    "kde"     "KDE Plasma Wayland (Full Daily Driver, recommended)" \
    "minimal" "Minimal Debian Console + Wi-Fi + SSH (Fast test)" 3>&1 1>&2 2>&3) || DESKTOP="kde"

# 5. Partition and format target disk
clear
echo "========================================================================"
echo "  Installing Debian 13 (Trixie) ARM64 on $TARGET_DISK ($DESKTOP)"
echo "  Full log: $LOG_FILE"
echo "========================================================================"

exec > >(tee -a "$LOG_FILE") 2>&1

echo "[1/7] Partitioning $TARGET_DISK (GPT: 512 MiB EFI + ext4 Root)..."
umount "${TARGET_DISK}"* 2>/dev/null || true
wipefs -af "$TARGET_DISK"
sgdisk --zap-all "$TARGET_DISK"
sgdisk -n 1:2048:+512M -t 1:ef00 -c 1:"EFI System" "$TARGET_DISK"
sgdisk -n 2:0:0        -t 2:8300 -c 2:"Debian Root" "$TARGET_DISK"
partprobe "$TARGET_DISK" || true
udevadm settle
sleep 1

if echo "$TARGET_DISK" | grep -qE 'nvme|mmcblk'; then
    EFI_PART="${TARGET_DISK}p1"
    ROOT_PART="${TARGET_DISK}p2"
else
    EFI_PART="${TARGET_DISK}1"
    ROOT_PART="${TARGET_DISK}2"
fi

echo "[2/7] Formatting $EFI_PART (FAT32, 4K clusters) and $ROOT_PART (ext4)..."
mkfs.vfat -F 32 -s 8 -n DEBIAN_EFI "$EFI_PART"
mkfs.ext4 -F -L debian-root "$ROOT_PART"

mkdir -p "$TARGET"
mount "$ROOT_PART" "$TARGET"
mkdir -p "$TARGET/boot/efi"
mount "$EFI_PART" "$TARGET/boot/efi"

echo "[3/7] Running debootstrap (Debian 13 trixie arm64)..."
debootstrap --arch=arm64 trixie "$TARGET" http://deb.debian.org/debian

echo "[4/7] Configuring APT, fstab, locale, user, and Wi-Fi credentials..."
cat > "$TARGET/etc/apt/sources.list" <<'EOF'
deb http://deb.debian.org/debian trixie main contrib non-free non-free-firmware
deb http://deb.debian.org/debian trixie-updates main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security trixie-security main contrib non-free non-free-firmware
EOF

ROOT_UUID="$(blkid -s UUID -o value "$ROOT_PART")"
EFI_UUID="$(blkid -s UUID -o value "$EFI_PART")"
cat > "$TARGET/etc/fstab" <<EOF
UUID=${ROOT_UUID}  /          ext4  errors=remount-ro  0  1
UUID=${EFI_UUID}   /boot/efi  vfat  umask=0077         0  2
EOF

echo "$HOSTNAME_VAL" > "$TARGET/etc/hostname"
cat > "$TARGET/etc/hosts" <<EOF
127.0.0.1   localhost
127.0.1.1   ${HOSTNAME_VAL}
::1         localhost ip6-localhost ip6-loopback
EOF

mkdir -p "$TARGET/etc/NetworkManager/system-connections"
if [ -d /etc/NetworkManager/system-connections ]; then
    cp -a /etc/NetworkManager/system-connections/* "$TARGET/etc/NetworkManager/system-connections/" 2>/dev/null || true
    chmod 600 "$TARGET/etc/NetworkManager/system-connections/"* 2>/dev/null || true
fi

for m in dev dev/pts proc sys run; do
    mkdir -p "$TARGET/$m"
    mount --bind "/$m" "$TARGET/$m"
done
cp -f /etc/resolv.conf "$TARGET/etc/resolv.conf" 2>/dev/null || true

echo "[5/7] Installing kernel, firmware, Wi-Fi stack, signed UEFI GRUB, and desktop packages..."
mkdir -p "$TARGET/etc/apt/apt.conf.d"
cat > "$TARGET/etc/apt/apt.conf.d/99folio-installer-net" <<'EOF'
Acquire::ForceIPv4 "true";
Acquire::Retries "5";
Acquire::http::Timeout "30";
EOF

BASE_PKGS="linux-image-arm64 initramfs-tools zstd grub-efi-arm64 grub-efi-arm64-signed shim-signed efibootmgr firmware-qcom-soc firmware-misc-nonfree firmware-atheros network-manager wpasupplicant wireless-regdb rfkill avahi-daemon libnss-mdns systemd-timesyncd sudo locales console-setup keyboard-configuration openssh-server curl ca-certificates dbus-user-session"
DEBIAN_FRONTEND=noninteractive chroot "$TARGET" apt-get update
DEBIAN_FRONTEND=noninteractive chroot "$TARGET" apt-get install -y --no-install-recommends $BASE_PKGS

if [ "$DESKTOP" = "kde" ]; then
    echo "  Installing full KDE Plasma desktop (kde-standard, Discover, Breeze SDDM, Mesa, Firefox, Xournal++)..."
    KDE_PKGS="kde-standard sddm plasma-discover plasma-nm kwin-wayland qt6-wayland layer-shell-qt kscreen powerdevil libgl1-mesa-dri mesa-vulkan-drivers firefox-esr xournalpp"
    DEBIAN_FRONTEND=noninteractive chroot "$TARGET" apt-get install -y $KDE_PKGS
    DEBIAN_FRONTEND=noninteractive chroot "$TARGET" apt-get install -y sddm-theme-debian-breeze \
        || DEBIAN_FRONTEND=noninteractive chroot "$TARGET" apt-get install -y sddm-theme-breeze \
        || true
fi

chroot "$TARGET" /bin/bash -e <<CHROOT_CFG
ln -sf "/usr/share/zoneinfo/${TZ}" /etc/localtime
sed -i "s/^# *${LOCALE}/${LOCALE}/" /etc/locale.gen
sed -i "s/^# *en_US.UTF-8/en_US.UTF-8/" /etc/locale.gen
locale-gen
echo "LANG=${LOCALE}" > /etc/default/locale
cat > /etc/default/keyboard <<KBD
XKBMODEL="pc105"
XKBLAYOUT="${KEYMAP}"
XKBVARIANT=""
XKBOPTIONS=""
BACKSPACE="guess"
KBD
useradd -m -s /bin/bash -G sudo,netdev,video,render,input "${USERNAME}"
echo "${USERNAME}:${PASS1}" | chpasswd
mkdir -p "/home/${USERNAME}/.config"
cat > "/home/${USERNAME}/.config/kxkbrc" <<KXKB
[Layout]
LayoutList=${KEYMAP}
Use=true
KXKB
chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.config"
systemctl enable NetworkManager systemd-timesyncd avahi-daemon ssh || true
[ "${DESKTOP}" = "kde" ] && systemctl enable sddm || true
CHROOT_CFG

echo "[6/7] Installing hp-elite-folio-support (GitHub latest -> USB pool -> bundled SquashFS)..."
DEB_DST="$TARGET/tmp/hp-elite-folio-support.deb"
DEB_URL="$(curl -4 -fsSL --connect-timeout 10 "https://api.github.com/repos/${GITHUB_REPO}/releases/latest" 2>/dev/null | grep -oE 'https://[^"]+hp-elite-folio-support_[^"]+_arm64\.deb' | head -n1 || true)"
if [ -n "$DEB_URL" ] && curl -4 -fSL --connect-timeout 15 --retry 3 -o "$DEB_DST" "$DEB_URL"; then
    echo "  Downloaded latest release: $DEB_URL"
elif ls "${MEDIA_DIR}"/pool/hp-elite-folio-support_*_arm64.deb >/dev/null 2>&1; then
    cp "$(ls "${MEDIA_DIR}"/pool/hp-elite-folio-support_*_arm64.deb | head -n1)" "$DEB_DST"
    echo "  Using bundled fallback package from installer USB stick."
elif ls "${FALLBACK_DEB_DIR}"/hp-elite-folio-support_*_arm64.deb >/dev/null 2>&1; then
    cp "$(ls "${FALLBACK_DEB_DIR}"/hp-elite-folio-support_*_arm64.deb | head -n1)" "$DEB_DST"
    echo "  Using bundled fallback package from live installer image."
else
    die_box "Could not download hp-elite-folio-support .deb from GitHub and no local fallback was found."
fi

DEBIAN_FRONTEND=noninteractive chroot "$TARGET" apt-get install -y /tmp/hp-elite-folio-support.deb
rm -f "$DEB_DST"

# Propagate any /etc/skel/.config defaults installed by hp-elite-folio-support to the new user
if [ -d "$TARGET/etc/skel/.config" ]; then
    mkdir -p "$TARGET/home/${USERNAME}/.config"
    cp -rn "$TARGET/etc/skel/.config/." "$TARGET/home/${USERNAME}/.config/" 2>/dev/null || true
    chroot "$TARGET" chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.config"
fi

echo "[7/7] Installing verified HP GPU + Wi-Fi firmware & UEFI GRUB..."
if [ -s /lib/firmware/qcom/hp/elite-folio/qcdxkmsuc8180.mbn ]; then
    mkdir -p "$TARGET/lib/firmware/qcom/hp/elite-folio"
    install -m 0644 /lib/firmware/qcom/hp/elite-folio/qcdxkmsuc8180.mbn "$TARGET/lib/firmware/qcom/hp/elite-folio/qcdxkmsuc8180.mbn"
fi
if [ -s /lib/firmware/ath11k/QCA6390/hw2.0/board.bin ]; then
    mkdir -p "$TARGET/lib/firmware/ath11k/QCA6390/hw2.0"
    install -m 0644 /lib/firmware/ath11k/QCA6390/hw2.0/board.bin "$TARGET/lib/firmware/ath11k/QCA6390/hw2.0/board.bin"
fi
mkdir -p "$TARGET/lib/firmware/qcom"
if [ -s /lib/firmware/qcom/a640_gmu.bin ]; then
    install -m 0644 /lib/firmware/qcom/a640_gmu.bin "$TARGET/lib/firmware/qcom/a640_gmu.bin"
elif [ -s "${MEDIA_DIR}/firmware/a640_gmu.bin" ]; then
    install -m 0644 "${MEDIA_DIR}/firmware/a640_gmu.bin" "$TARGET/lib/firmware/qcom/a640_gmu.bin"
else
    echo "  Downloading Adreno 680 GMU firmware (qcom/a640_gmu.bin) from linux-firmware..."
    curl -4 -fSL --connect-timeout 15 --retry 3 -o "$TARGET/lib/firmware/qcom/a640_gmu.bin" \
        "https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/qcom/a640_gmu.bin" || echo "  WARNING: Could not download qcom/a640_gmu.bin"
fi
chroot "$TARGET" /usr/sbin/folio-extract-firmware || true

rm -f "$TARGET/etc/apt/apt.conf.d/99folio-installer-net"
chroot "$TARGET" grub-install --target=arm64-efi --efi-directory=/boot/efi --bootloader-id=debian --removable --no-nvram
chroot "$TARGET" update-initramfs -u -k all
chroot "$TARGET" update-grub

if ! grep -q "sc8180x-hp-elite-folio.dtb" "$TARGET/boot/grub/grub.cfg"; then
    die_box "GRUB verification failed: sc8180x-hp-elite-folio.dtb missing from /boot/grub/grub.cfg!"
fi

mkdir -p "$TARGET/boot/efi/EFI/BOOT"
[ -f "$TARGET/boot/efi/EFI/BOOT/grub.cfg" ] || cp -f "$TARGET/boot/grub/grub.cfg" "$TARGET/boot/efi/EFI/BOOT/grub.cfg" 2>/dev/null || true

sync
umount -R "$TARGET"

# Restore real console TTY before final whiptail dialog
if [ -c /dev/tty0 ]; then
    exec </dev/tty0 >/dev/tty0 2>&1
fi
clear
whiptail --title "Installation Complete!" --msgbox \
"Debian 13 ARM64 + HP Elite Folio Support has been installed on:
  $TARGET_DISK

Next steps:
  1. Press OK to power off.
  2. Unplug the Net-Install USB stick.
  3. Power on and select your new Debian drive in the UEFI boot menu (F9)." 15 72

poweroff
