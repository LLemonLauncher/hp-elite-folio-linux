#!/bin/sh
# Read-only extractor for HP Elite Folio Adreno 680 ZAP shader (qcdxkmsuc8180.mbn).
# Extracts the board-signed firmware locally from the user's own Windows partition
# or a user-supplied path/directory without redistributing proprietary binaries.
set -eu

DEST_DIR="/lib/firmware/qcom/hp/elite-folio"
DEST_FILE="${DEST_DIR}/qcdxkmsuc8180.mbn"
WANT_SHA="02dae5367e3dd77690db5a7181e1fe808b078da1afdd04825a10a29222a0fc5a"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Please run as root (sudo folio-extract-firmware [optional_path])." >&2
    exit 1
fi

install_if_valid() {
    cand="$1"
    [ -f "$cand" ] || return 1
    got="$(sha256sum "$cand" | awk '{print $1}')"
    if [ "$got" != "$WANT_SHA" ]; then
        echo "  Skipping $cand (SHA256 mismatch: $got)" >&2
        return 1
    fi
    mkdir -p "$DEST_DIR"
    install -m 0644 "$cand" "$DEST_FILE"
    echo "OK: Installed verified qcdxkmsuc8180.mbn ($WANT_SHA) -> $DEST_FILE"
    return 0
}

if [ -f "$DEST_FILE" ] && [ "$(sha256sum "$DEST_FILE" | awk '{print $1}')" = "$WANT_SHA" ]; then
    echo "OK: $DEST_FILE is already installed and SHA256-verified."
    exit 0
fi

# 1. User-supplied file or directory
if [ "$#" -ge 1 ]; then
    SRC="$1"
    if [ -f "$SRC" ]; then
        install_if_valid "$SRC" && exit 0
        echo "ERROR: $SRC did not match expected SHA256 ($WANT_SHA)." >&2
        exit 1
    elif [ -d "$SRC" ]; then
        for f in $(find "$SRC" -maxdepth 6 -type f -iname 'qcdxkmsuc8180.mbn' 2>/dev/null); do
            install_if_valid "$f" && exit 0
        done
        echo "ERROR: Verified qcdxkmsuc8180.mbn not found under $SRC." >&2
        exit 1
    fi
fi

# 2. Auto-detect local Windows NTFS partition (strictly READ-ONLY mount)
TMP_MNT="$(mktemp -d /tmp/folio-win-ro.XXXXXX)"
cleanup() {
    umount "$TMP_MNT" 2>/dev/null || true
    rmdir "$TMP_MNT" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

for part in $(lsblk -nrpo NAME,FSTYPE | awk '$2=="ntfs"{print $1}'); do
    echo "Scanning $part (read-only) for qcdxkmsuc8180.mbn..."
    if mount -t ntfs3 -o ro "$part" "$TMP_MNT" 2>/dev/null || mount -o ro "$part" "$TMP_MNT" 2>/dev/null; then
        for f in "$TMP_MNT"/Windows/System32/DriverStore/FileRepository/*/qcdxkmsuc8180.mbn                  "$TMP_MNT"/Windows/System32/drivers/qcdxkmsuc8180.mbn; do
            if [ -f "$f" ] && install_if_valid "$f"; then
                exit 0
            fi
        done
        umount "$TMP_MNT" 2>/dev/null || true
    fi
done

echo "ERROR: Could not find verified qcdxkmsuc8180.mbn automatically." >&2
echo "Copy qcdxkmsuc8180.mbn from your Windows installation and run:" >&2
echo "  sudo folio-extract-firmware /path/to/qcdxkmsuc8180.mbn" >&2
exit 1
