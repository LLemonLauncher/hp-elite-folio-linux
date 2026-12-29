#!/bin/sh
# Read-only extractor for HP Elite Folio proprietary board firmware:
#   1. Adreno 680 ZAP shader   -> /lib/firmware/qcom/hp/elite-folio/qcdxkmsuc8180.mbn (14240 B)
#   2. QCA6390 Wi-Fi BDF id=23 -> /lib/firmware/ath11k/QCA6390/hw2.0/board.bin        (57900 B)
#
# Extracts both files locally and strictly READ-ONLY from the user's own Windows
# NTFS partition (or a user-supplied file/directory, or /run/folio-installer-media/firmware)
# so this project never redistributes proprietary binaries.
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

install_blob() {
    cand="$1"; dest="$2"; want="$3"; label="$4"
    if is_valid "$cand" "$want"; then
        mkdir -p "$(dirname "$dest")"
        install -m 0644 "$cand" "$dest"
        echo "OK: Installed verified $label -> $dest"
        return 0
    fi
    return 1
}

have_all() {
    is_valid "$ZAP_DEST" "$ZAP_SHA" && is_valid "$WIFI_DEST" "$WIFI_SHA"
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

if have_all; then
    echo "OK: Both qcdxkmsuc8180.mbn and QCA6390 board.bin are already installed and verified."
    exit 0
fi

# 1. User-supplied file or directory
if [ "$#" -ge 1 ]; then
    SRC="$1"
    if [ -f "$SRC" ]; then
        install_blob "$SRC" "$ZAP_DEST" "$ZAP_SHA" "qcdxkmsuc8180.mbn (Adreno 680 ZAP)" ||         install_blob "$SRC" "$WIFI_DEST" "$WIFI_SHA" "board.bin (QCA6390 Wi-Fi BDF id=23)" || {
            echo "ERROR: $SRC did not match expected ZAP or QCA6390 Wi-Fi SHA256." >&2
            exit 1
        }
        exit 0
    elif [ -d "$SRC" ]; then
        scan_dir "$SRC"
        have_all && exit 0
    fi
fi

# 2. Check optional /firmware folder on the live installer USB stick
for mdir in /run/folio-installer-media/firmware /run/folio-installer-media; do
    if [ -d "$mdir" ]; then
        scan_dir "$mdir"
        have_all && exit 0
    fi
done

# 3. Auto-detect local Windows NTFS partition (strictly READ-ONLY mount)
modprobe nvme 2>/dev/null || true
modprobe ntfs3 2>/dev/null || true

TMP_MNT="$(mktemp -d /tmp/folio-win-ro.XXXXXX)"
cleanup() {
    umount "$TMP_MNT" 2>/dev/null || true
    rmdir "$TMP_MNT" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

for part in $(lsblk -nrpo NAME,FSTYPE | awk '$2=="ntfs"{print $1}'); do
    echo "Scanning $part (read-only) for HP Elite Folio firmware..."
    if mount -t ntfs3 -o ro "$part" "$TMP_MNT" 2>/dev/null ||        mount -t ntfs3 -o ro,force "$part" "$TMP_MNT" 2>/dev/null ||        mount -o ro "$part" "$TMP_MNT" 2>/dev/null; then
        for sub in             "$TMP_MNT/Windows/System32/DriverStore/FileRepository"             "$TMP_MNT/Windows/System32/drivers"             "$TMP_MNT/Windows/Firmware"; do
            scan_dir "$sub"
            if have_all; then
                exit 0
            fi
        done
        umount "$TMP_MNT" 2>/dev/null || true
    fi
done

RC=0
if ! is_valid "$ZAP_DEST" "$ZAP_SHA"; then
    echo "WARN: Verified qcdxkmsuc8180.mbn (Adreno 680 ZAP) not found automatically." >&2
    RC=1
fi
if ! is_valid "$WIFI_DEST" "$WIFI_SHA"; then
    echo "WARN: Verified QCA6390 board.bin (Wi-Fi BDF id=23) not found automatically." >&2
    RC=1
fi
if [ "$RC" -ne 0 ]; then
    echo "Tip: Copy qcdxkmsuc8180.mbn / board.bin from Windows and run:" >&2
    echo "  sudo folio-extract-firmware /path/to/firmware-dir" >&2
fi
exit "$RC"
