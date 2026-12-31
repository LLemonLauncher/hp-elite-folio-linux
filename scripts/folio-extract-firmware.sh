#!/bin/sh
# Read-only extractor for HP Elite Folio proprietary board firmware:
#   1. Adreno 680 ZAP shader   -> /lib/firmware/qcom/hp/elite-folio/qcdxkmsuc8180.mbn (14240 B)
#   2. QCA6390 Wi-Fi BDF id=23 -> /lib/firmware/ath11k/QCA6390/hw2.0/board.bin        (57900 B)
#
# Search order (all strictly read-only on source media):
#   1. User-supplied file or directory argument
#   2. /run/folio-installer-media/firmware (on FOLIO_INST)
#   3. Windows-visible USB partition labeled FOLIO_FW (filled by EXTRACT_FIRMWARE.bat)
#   4. Unencrypted local Windows NTFS partitions (when BitLocker is disabled)
set -eu

ZAP_DEST="/lib/firmware/qcom/hp/elite-folio/qcdxkmsuc8180.mbn"
ZAP_SHA="02dae5367e3dd77690db5a7181e1fe808b078da1afdd04825a10a29222a0fc5a"
ZAP_SIZE="14240"

WIFI_DEST="/lib/firmware/ath11k/QCA6390/hw2.0/board.bin"
WIFI_SHA="c86f545b3fd0bad27e06a80880ec031a82b5175bbd3b056eb1cfebe2f6321d22"
WIFI_SIZE="57900"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Please run as root (sudo folio-extract-firmware [optional_path])." >&2
    exit 1
fi

is_valid() {
    f="$1"; want="$2"
    [ -f "$f" ] && [ "$(sha256sum "$f" | awk '{print $1}')" = "$want" ]
}

have_files() {
    [ -s "$ZAP_DEST" ] && [ -s "$WIFI_DEST" ]
}

install_blob() {
    cand="$1"; dest="$2"; want="$3"; label="$4"
    if is_valid "$cand" "$want"; then
        mkdir -p "$(dirname "$dest")"
        install -m 0644 "$cand" "$dest"
        echo "OK: Installed SHA256-verified $label -> $dest"
        return 0
    fi
    return 1
}

install_user_staged() {
    dir="$1"
    [ -d "$dir" ] || return 0
    scan_dir "$dir"
    if [ ! -s "$ZAP_DEST" ] && [ -s "$dir/qcdxkmsuc8180.mbn" ]; then
        mkdir -p "$(dirname "$ZAP_DEST")"
        install -m 0644 "$dir/qcdxkmsuc8180.mbn" "$ZAP_DEST"
        echo "INFO: Installed user-staged qcdxkmsuc8180.mbn from $dir (different revision hash)"
    fi
    if [ ! -s "$WIFI_DEST" ] && [ -s "$dir/board.bin" ]; then
        mkdir -p "$(dirname "$WIFI_DEST")"
        install -m 0644 "$dir/board.bin" "$WIFI_DEST"
        echo "INFO: Installed user-staged board.bin from $dir (different revision hash)"
    fi
}

scan_dir() {
    root="$1"
    [ -d "$root" ] || return 0

    if ! is_valid "$ZAP_DEST" "$ZAP_SHA"; then
        for f in $(find "$root" -maxdepth 6 -type f \( -iname 'qcdxkmsuc8180.mbn' -o -size "${ZAP_SIZE}c" \) 2>/dev/null); do
            if install_blob "$f" "$ZAP_DEST" "$ZAP_SHA" "qcdxkmsuc8180.mbn (Adreno 680 ZAP)"; then
                break
            fi
        done
    fi

    if ! is_valid "$WIFI_DEST" "$WIFI_SHA"; then
        for f in $(find "$root" -maxdepth 6 -type f \( -size "${WIFI_SIZE}c" -o -iname 'bdwlan*' -o -iname 'board.bin' \) 2>/dev/null); do
            if install_blob "$f" "$WIFI_DEST" "$WIFI_SHA" "board.bin (QCA6390 Wi-Fi BDF id=23)"; then
                break
            fi
        done
    fi
}

if is_valid "$ZAP_DEST" "$ZAP_SHA" && is_valid "$WIFI_DEST" "$WIFI_SHA"; then
    echo "OK: Both qcdxkmsuc8180.mbn and QCA6390 board.bin are already installed and verified."
    exit 0
fi

# 1. User-supplied file or directory
if [ "$#" -ge 1 ]; then
    SRC="$1"
    if [ -f "$SRC" ]; then
        install_blob "$SRC" "$ZAP_DEST" "$ZAP_SHA" "qcdxkmsuc8180.mbn (Adreno 680 ZAP)" || \
        install_blob "$SRC" "$WIFI_DEST" "$WIFI_SHA" "board.bin (QCA6390 Wi-Fi BDF id=23)" || {
            echo "ERROR: $SRC did not match expected ZAP or QCA6390 Wi-Fi SHA256." >&2
            exit 1
        }
        exit 0
    elif [ -d "$SRC" ]; then
        install_user_staged "$SRC"
        have_files && exit 0
    fi
fi

# 2. Check /firmware on the live installer media (FOLIO_INST)
for mdir in /mnt/folio-installer-media/firmware /mnt/folio-installer-media /run/folio-installer-media/firmware /run/folio-installer-media; do
    if [ -d "$mdir" ]; then
        install_user_staged "$mdir"
        have_files && exit 0
    fi
done

TMP_MNT="$(mktemp -d /tmp/folio-fw-ro.XXXXXX)"
cleanup() {
    umount "$TMP_MNT" 2>/dev/null || true
    rmdir "$TMP_MNT" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# 3. Check Windows-visible FOLIO_FW USB partition (populated via EXTRACT_FIRMWARE.bat)
for fw_part in $(lsblk -nrpo NAME,LABEL 2>/dev/null | awk '$2=="FOLIO_FW"{print $1}'); do
    echo "Checking FOLIO_FW partition ($fw_part, read-only)..."
    if mount -t vfat -o ro "$fw_part" "$TMP_MNT" 2>/dev/null || mount -o ro "$fw_part" "$TMP_MNT" 2>/dev/null; then
        install_user_staged "$TMP_MNT/firmware"
        have_files && exit 0
        install_user_staged "$TMP_MNT"
        umount "$TMP_MNT" 2>/dev/null || true
        have_files && exit 0
    fi
done

# 4. Auto-detect unencrypted local Windows NTFS partition (strictly READ-ONLY mount)
modprobe nvme 2>/dev/null || true
modprobe ntfs3 2>/dev/null || true

for part in $(lsblk -nrpo NAME,FSTYPE 2>/dev/null | awk '$2=="ntfs"{print $1}'); do
    echo "Scanning $part (read-only) for HP Elite Folio firmware..."
    if mount -t ntfs3 -o ro "$part" "$TMP_MNT" 2>/dev/null || \
       mount -t ntfs3 -o ro,force "$part" "$TMP_MNT" 2>/dev/null || \
       mount -o ro "$part" "$TMP_MNT" 2>/dev/null; then
        for sub in \
            "$TMP_MNT/Windows/System32/DriverStore/FileRepository" \
            "$TMP_MNT/Windows/System32/drivers" \
            "$TMP_MNT/Windows/Firmware"; do
            scan_dir "$sub"
            if have_files; then
                exit 0
            fi
        done
        umount "$TMP_MNT" 2>/dev/null || true
    fi
done

RC=0
if [ ! -s "$ZAP_DEST" ]; then
    echo "WARN: qcdxkmsuc8180.mbn (Adreno 680 ZAP) not found automatically." >&2
    RC=1
fi
if [ ! -s "$WIFI_DEST" ]; then
    echo "WARN: QCA6390 board.bin (Wi-Fi BDF id=23) not found automatically." >&2
    RC=1
fi
if [ "$RC" -ne 0 ]; then
    echo "Tip: Boot into Windows, open the FOLIO_FW USB drive, and double-click EXTRACT_FIRMWARE.bat." >&2
fi
exit "$RC"

# Ensure Adreno 680 GMU firmware (qcom/a640_gmu.bin, omitted from Debian 13 firmware-qcom-soc)
if [ ! -s /lib/firmware/qcom/a640_gmu.bin ]; then
    mkdir -p /lib/firmware/qcom
    for cand in /mnt/folio-installer-media/firmware/a640_gmu.bin /run/folio-installer-media/firmware/a640_gmu.bin; do
        if [ -s "$cand" ]; then
            install -m 0644 "$cand" /lib/firmware/qcom/a640_gmu.bin
            break
        fi
    done
    if [ ! -s /lib/firmware/qcom/a640_gmu.bin ] && command -v curl >/dev/null 2>&1; then
        curl -4 -fsSL --connect-timeout 10 --retry 2 -o /lib/firmware/qcom/a640_gmu.bin "https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/qcom/a640_gmu.bin" 2>/dev/null || rm -f /lib/firmware/qcom/a640_gmu.bin
    fi
fi
