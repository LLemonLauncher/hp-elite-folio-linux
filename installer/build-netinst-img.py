#!/usr/bin/env python3
"""Build a clean (~580 MiB) bootable ARM64 Net-Install USB image for HP Elite Folio.

Runs on an x86_64 or arm64 Debian/Ubuntu host (NO multiarch arm64 setup required!):
  sudo python3 installer/build-netinst-img.py

Before running:
  Place your two HP Elite Folio firmware files extracted from Windows directly
  into the top-level repository directory (`hp-elite-folio-linux/`):
    - `board.bin`          (QCA6390 Wi-Fi board data, 57,900 bytes)
    - `qcdxkmsuc8180.mbn`  (Adreno 680 GPU ZAP shader, 14,240 bytes)

Output:
  hp-elite-folio-netinst.img  (created in the top-level repo directory; fits on any 1 GB+ USB stick)

Dual-partition GPT layout:
  - Partition 1 (>=512 MiB, GPT ef00 EFI System, 4K-cluster FAT32, label FOLIO_INST):
      Signed Debian shim + GRUB ARM64 bootchain, kernel, initrd, DTB, SquashFS
      (with your verified Wi-Fi + GPU firmware baked in), and fallback .deb.
  - Partition 2 (64 MiB, GPT 0700 Microsoft Basic Data, FAT32, label FOLIO_FW):
      Windows-visible fallback partition containing `EXTRACT_FIRMWARE.bat` and
      `copy-firmware-from-windows.ps1` in case the image was built without firmware.
"""
import argparse
import gzip
import hashlib
import io
import lzma
import math
import os
import shutil
import subprocess as sp
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
BUILD_DIR = REPO_ROOT / 'build'
DEFAULT_OUT = REPO_ROOT / 'hp-elite-folio-netinst.img'
DTB_PATH = BUILD_DIR / 'sc8180x-hp-elite-folio.dtb'

WIFI_FW_NAME = 'board.bin'
WIFI_FW_SIZE = 57900
WIFI_FW_SHA256 = 'c86f545b3fd0bad27e06a80880ec031a82b5175bbd3b056eb1cfebe2f6321d22'

GPU_FW_NAME = 'qcdxkmsuc8180.mbn'
GPU_FW_SIZE = 14240
GPU_FW_SHA256 = '02dae5367e3dd77690db5a7181e1fe808b078da1afdd04825a10a29222a0fc5a'

GMU_FW_NAME = 'a640_gmu.bin'
GMU_FW_URL = 'https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/qcom/a640_gmu.bin'
GMU_FW_MIN_SIZE = 16384

LIVE_PACKAGES = [
    'systemd-sysv', 'udev', 'kmod', 'dbus', 'busybox-static',
    'linux-image-arm64', 'shim-signed', 'grub-efi-arm64-signed',
    'firmware-atheros', 'firmware-qcom-soc', 'wireless-regdb', 'rfkill',
    'network-manager', 'wpasupplicant', 'systemd-timesyncd',
    'debootstrap', 'debian-archive-keyring', 'gpgv', 'xz-utils', 'zstd',
    'whiptail', 'parted', 'gdisk', 'dosfstools', 'e2fsprogs',
    'util-linux', 'mount', 'curl', 'ca-certificates', 'iproute2', 'iputils-ping',
    'console-setup', 'kbd', 'fonts-terminus', 'less', 'nano',
]

INITRD_MODS = [
    'qcom_apcs_ipc_mailbox', 'qcom_hwspinlock', 'smem', 'socinfo',
    'llcc_qcom', 'qnoc_sc8180x', 'qcom_rpmh_regulator', 'fixed',
    'phy_qcom_snps_femto_v2', 'phy_qcom_qmp_combo', 'phy_qcom_qmp_usb',
    'dwc3', 'dwc3_qcom', 'xhci_plat_hcd', 'usb_storage', 'uas', 'sd_mod',
    'vfat', 'fat', 'nls_cp437', 'nls_iso8859_1', 'nls_ascii',
    'loop', 'squashfs', 'overlay',
]
OPTIONAL_INITRD_MODS = {'fat', 'nls_cp437', 'nls_iso8859_1', 'nls_ascii'}

LIVE_INIT_SCRIPT = r"""#!/bin/busybox sh
BB=/bin/busybox
$BB mkdir -p /proc /sys /dev /bin /media /ro /rw /newroot /run /tmp
$BB mount -t proc proc /proc
$BB mount -t sysfs sysfs /sys
$BB mount -t devtmpfs devtmpfs /dev
if [ -c /dev/tty0 ]; then
    exec >/dev/tty0 2>&1
elif [ -c /dev/console ]; then
    exec >/dev/console 2>&1
fi

if [ -f /etc/initrd_mods.list ]; then
    while IFS= read -r mod; do
        [ -z "$mod" ] && continue
        $BB insmod "/lib/modules/$mod" 2>/dev/null
    done < /etc/initrd_mods.list
fi

try_mount_installer() {
    for dev in /dev/sd[a-z]1 /dev/sd[a-z]; do
        [ -b "$dev" ] || continue
        if $BB mount -t vfat -o ro "$dev" /media 2>/dev/null; then
            if [ -f /media/live/FOLIO_NETINST ] && [ -f /media/live/filesystem.squashfs ]; then
                return 0
            fi
            $BB umount /media 2>/dev/null
        fi
    done
    return 1
}

FOUND=0
for i in 1 2 3 4 5 6 7; do
    if try_mount_installer; then
        FOUND=1
        break
    fi
    $BB sleep 1
done

if [ "$FOUND" -ne 1 ]; then
    echo ""
    echo "================================================================"
    echo "  INSTALLER USB STICK NOT DETECTED (7s) - FLIP USB-C 180 DEG"
    echo "================================================================"
    echo "  Unplug the USB-C stick, flip the connector 180 degrees,"
    echo "  and plug it back in (waiting up to 60s)..."
    echo "================================================================"
    w=0
    while [ "$w" -lt 60 ]; do
        if try_mount_installer; then
            FOUND=1
            break
        fi
        $BB sleep 1
        w=$((w + 1))
    done
fi

if [ "$FOUND" -ne 1 ]; then
    echo "[ERROR] Could not locate /live/filesystem.squashfs."
    while true; do $BB sleep 60; done
fi

$BB mount -t squashfs -o loop,ro /media/live/filesystem.squashfs /ro || {
    echo "[ERROR] Failed to mount filesystem.squashfs"
    while true; do $BB sleep 60; done
}
$BB mount -t tmpfs -o mode=0755 tmpfs /rw
$BB mkdir -p /rw/upper /rw/work
$BB mount -t overlay overlay -o lowerdir=/ro,upperdir=/rw/upper,workdir=/rw/work /newroot || {
    echo "[ERROR] Failed to mount overlayfs"
    while true; do $BB sleep 60; done
}

$BB mkdir -p /newroot/mnt/folio-installer-media
$BB mount --move /media /newroot/mnt/folio-installer-media 2>/dev/null || true
$BB mount --move /dev /newroot/dev 2>/dev/null || $BB umount /dev 2>/dev/null
$BB mount --move /proc /newroot/proc 2>/dev/null || $BB umount /proc 2>/dev/null
$BB mount --move /sys /newroot/sys 2>/dev/null || $BB umount /sys 2>/dev/null
exec $BB switch_root /newroot /sbin/init
echo "[ERROR] switch_root failed!"
while true; do $BB sleep 60; done
"""

GRUB_CFG = """set timeout=3
set default=0
search --no-floppy --file --set=root /live/FOLIO_NETINST

menuentry 'Install Debian 13 ARM64 on HP Elite Folio (Net-Install DT)' {
    linux /boot/vmlinuz acpi=off efi=novamap pd_ignore_unused clk_ignore_unused fw_devlink.sync_state=strict deferred_probe_timeout=60 irqchip.gicv3_nolpi=1 log_buf_len=8M consoleblank=0 panic=0 loglevel=3 quiet console=tty0
    initrd /boot/initrd.img
    devicetree /boot/sc8180x-hp-elite-folio.dtb
}

menuentry 'Install Debian 13 ARM64 (Verbose Debug Log)' {
    linux /boot/vmlinuz acpi=off efi=novamap pd_ignore_unused clk_ignore_unused fw_devlink.sync_state=strict deferred_probe_timeout=60 irqchip.gicv3_nolpi=1 log_buf_len=8M consoleblank=0 panic=0 loglevel=7 console=tty0
    initrd /boot/initrd.img
    devicetree /boot/sc8180x-hp-elite-folio.dtb
}
"""

FW_README_TXT = (
    "HP Elite Folio - Linux Firmware Extraction (Fallback Windows Helper)\r\n"
    "====================================================================\r\n\r\n"
    "If you already baked board.bin and qcdxkmsuc8180.mbn into the image during\r\n"
    "the build step, you do NOT need to run anything here -- just boot from USB!\r\n\r\n"
    "If you built the image without firmware, you can extract both files here:\r\n"
    "  1. Boot into Windows on your HP Elite Folio with this USB stick plugged in.\r\n"
    "  2. Double-click 'EXTRACT_FIRMWARE.bat' in this folder (FOLIO_FW).\r\n"
    "  3. Wait for 'SUCCESS!' (both files are copied into the 'firmware' subfolder).\r\n"
    "  4. Restart your HP Elite Folio, press F9 repeatedly, and boot from this USB stick.\r\n"
)


def require(ok, msg):
    if not ok:
        raise ValueError(msg)


def sha256_file(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(65536), b''):
            h.update(chunk)
    return h.hexdigest().lower()


def prompt_continue(prompt_text='Do you want to continue anyway? [y/N]: '):
    if not sys.stdin.isatty():
        print('Non-interactive terminal detected; aborting. (Use --allow-missing-firmware to override.)', file=sys.stderr)
        return False
    try:
        ans = input(prompt_text).strip().lower()
    except EOFError:
        return False
    return ans in ('y', 'yes')


def find_top_level_firmware(search_dir, expected_name, expected_size, expected_sha):
    """Look for a firmware file in the top-level repo directory.
    Returns (path_or_None, status) where status is 'verified', 'mismatch', or 'missing'."""
    exact_path = search_dir / expected_name
    if exact_path.is_file():
        actual = sha256_file(exact_path)
        if actual == expected_sha:
            return exact_path, 'verified'
        return exact_path, 'mismatch'

    for cand in sorted(search_dir.iterdir()):
        if not cand.is_file():
            continue
        try:
            if cand.stat().st_size == expected_size and sha256_file(cand) == expected_sha:
                return cand, 'verified'
        except OSError:
            continue

    return None, 'missing'


def locate_and_verify_firmware(search_dir, allow_missing=False):
    """Verify Wi-Fi (board.bin) and GPU (qcdxkmsuc8180.mbn) firmware in REPO_ROOT.
    Prompts individually for each missing or mismatched file."""
    print('[0/5] Checking for HP Elite Folio firmware files in %s...' % search_dir, flush=True)

    specs = [
        (
            'wifi',
            WIFI_FW_NAME,
            WIFI_FW_SIZE,
            WIFI_FW_SHA256,
            'Wi-Fi (QCA6390)',
            'internal Wi-Fi will NOT work in the installer or the installed system',
        ),
        (
            'gpu',
            GPU_FW_NAME,
            GPU_FW_SIZE,
            GPU_FW_SHA256,
            'GPU Hardware Acceleration (Adreno 680)',
            'Adreno 680 GPU hardware acceleration will NOT work (slow CPU rendering fallback)',
        ),
    ]

    found = {}
    for key, fname, fsize, fsha, label, impact in specs:
        fpath, status = find_top_level_firmware(search_dir, fname, fsize, fsha)
        if status == 'verified':
            note = '' if fpath.name == fname else ' (will be packaged as %s)' % fname
            print('  [OK] %-38s -> %s (SHA-256 verified)%s' % (label, fpath.name, note), flush=True)
            found[key] = fpath
        elif status == 'mismatch':
            actual = sha256_file(fpath)
            print('', flush=True)
            print('  [WARNING] %s firmware (%s) found, but SHA-256 checksum does NOT match!' % (label, fpath.name), flush=True)
            print('    Expected: %s' % fsha, flush=True)
            print('    Got:      %s' % actual, flush=True)
            print('    Impact:   If this is the wrong file, %s.' % impact, flush=True)
            if not allow_missing and not prompt_continue('  Do you want to continue anyway? [y/N]: '):
                raise ValueError('Build cancelled due to SHA-256 mismatch on %s.' % fpath.name)
            found[key] = fpath
        else:
            print('', flush=True)
            print('  [WARNING] %s firmware (%s) was NOT found in %s!' % (label, fname, search_dir), flush=True)
            print('    Impact:   Without %s, %s.' % (fname, impact), flush=True)
            print('    Fix:      Extract %s from Windows and place it directly inside %s.' % (fname, search_dir), flush=True)
            if not allow_missing and not prompt_continue('  Do you want to continue anyway? [y/N]: '):
                raise ValueError('Build cancelled because %s was not found in %s.' % (fname, search_dir))
            found[key] = None

    return found['wifi'], found['gpu']


def ensure_a640_gmu(cache_path):
    """Ensure upstream qcom/a640_gmu.bin (omitted by Debian 13 firmware-qcom-soc) is cached locally."""
    if cache_path.is_file() and cache_path.stat().st_size >= GMU_FW_MIN_SIZE:
        head = cache_path.read_bytes()[:16]
        if not head.lstrip().startswith(b'<'):
            print('  [OK] %-38s -> %s (cached)' % ('Adreno 680 GMU (a640_gmu.bin)', cache_path.name), flush=True)
            return cache_path
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    print('  [DL] Fetching upstream qcom/a640_gmu.bin from linux-firmware...', flush=True)
    tmp_dl = cache_path.with_suffix('.tmp')
    try:
        if shutil.which('curl'):
            sp.run(['curl', '-4', '-fsSL', '--connect-timeout', '15', '--retry', '3', '-o', str(tmp_dl), GMU_FW_URL], check=True)
        else:
            import urllib.request
            with urllib.request.urlopen(GMU_FW_URL, timeout=20) as resp:
                tmp_dl.write_bytes(resp.read())
        raw = tmp_dl.read_bytes()
        if len(raw) < GMU_FW_MIN_SIZE or raw[:16].lstrip().startswith(b'<'):
            raise ValueError('Downloaded a640_gmu.bin looks invalid (%d bytes)' % len(raw))
        tmp_dl.replace(cache_path)
        print('  [OK] %-38s -> %s (%d bytes)' % ('Adreno 680 GMU (a640_gmu.bin)', cache_path.name, len(raw)), flush=True)
        return cache_path
    except Exception as e:
        tmp_dl.unlink(missing_ok=True)
        print('  [WARNING] Could not pre-fetch a640_gmu.bin (%s); installer will retry online.' % e, flush=True)
        return None


def check_host_tools():
    needed = {
        'mmdebstrap': 'mmdebstrap',
        'mksquashfs': 'squashfs-tools',
        'sgdisk': 'gdisk',
        'mkfs.vfat': 'dosfstools',
    }
    missing_pkgs = []
    for exe, pkg in needed.items():
        if not shutil.which(exe):
            missing_pkgs.append(pkg)
    if os.uname().machine != 'aarch64':
        if not (shutil.which('qemu-aarch64-static') or shutil.which('qemu-aarch64')):
            missing_pkgs.append('qemu-user-static')
    if missing_pkgs:
        pkgs = ' '.join(sorted(set(missing_pkgs)))
        raise ValueError('Missing host build tools. Install them first:\n  sudo apt update && sudo apt install -y ' + pkgs)


def build_newc_cpio(entries):
    out = bytearray()
    ino = 1
    for name, mode, data in entries:
        nb = name.encode('utf-8') + b'\0'
        hdr = ('070701' + '%08x' * 13) % (
            ino, mode, 0, 0,
            2 if (mode & 0o170000) == 0o040000 else 1,
            0, len(data), 0, 0, 0, 0, len(nb), 0,
        )
        ino += 1
        out += hdr.encode('ascii') + nb
        if len(out) % 4:
            out += b'\0' * (4 - (len(out) % 4))
        out += data
        if len(out) % 4:
            out += b'\0' * (4 - (len(out) % 4))
    trailer = b'TRAILER!!!\0'
    thdr = ('070701' + '00000000' * 11 + '%08x' + '00000000') % len(trailer)
    out += thdr.encode('ascii') + trailer
    if len(out) % 4:
        out += b'\0' * (4 - (len(out) % 4))
    return bytes(out)


def build_live_initrd(rootfs_dir):
    bb_path = rootfs_dir / 'bin/busybox'
    if not bb_path.is_file():
        bb_path = rootfs_dir / 'usr/bin/busybox'
    require(bb_path.is_file(), 'busybox-static missing inside live rootfs')
    bb_blob = bb_path.read_bytes()

    mod_dirs = sorted((rootfs_dir / 'lib/modules').iterdir())
    require(len(mod_dirs) == 1, 'Expected 1 kernel version in /lib/modules, found: ' + str(mod_dirs))
    mod_root = mod_dirs[0]

    builtins = set()
    if (mod_root / 'modules.builtin').is_file():
        for ln in (mod_root / 'modules.builtin').read_text().splitlines():
            builtins.add(Path(ln.strip()).stem.replace('-', '_'))

    dep_map, by_name = {}, {}
    for ln in (mod_root / 'modules.dep').read_text().splitlines():
        lhs, rhs = ln.split(':', 1)
        lhs = lhs.strip()
        dep_map[lhs] = [d for d in rhs.strip().split() if d]
        base = Path(lhs).name
        for suf in ('.ko.xz', '.ko.zst', '.ko.gz', '.ko'):
            if base.endswith(suf):
                base = base[:-len(suf)]
                break
        by_name[base.replace('-', '_')] = lhs

    seen, ordered = set(), []

    def add_mod(rel):
        if rel in seen:
            return
        for d in reversed(dep_map.get(rel, [])):
            add_mod(d)
        seen.add(rel)
        ordered.append(rel)

    for m in INITRD_MODS:
        if m in by_name:
            add_mod(by_name[m])
        elif m in builtins or m in OPTIONAL_INITRD_MODS:
            continue
        else:
            raise ValueError('Required initrd module missing from Debian arm64 kernel: ' + m)

    entries = [
        ('bin', 0o040755, b''), ('dev', 0o040755, b''), ('etc', 0o040755, b''),
        ('lib', 0o040755, b''), ('lib/modules', 0o040755, b''),
        ('media', 0o040755, b''), ('ro', 0o040755, b''), ('rw', 0o040755, b''),
        ('newroot', 0o040755, b''), ('proc', 0o040755, b''), ('run', 0o040755, b''),
        ('sys', 0o040755, b''), ('tmp', 0o041777, b''),
        ('bin/busybox', 0o100755, bb_blob),
        ('init', 0o100755, LIVE_INIT_SCRIPT.encode('utf-8')),
    ]
    ko_names = []
    for rel in ordered:
        p = mod_root / rel
        raw = p.read_bytes()
        if p.name.endswith('.ko.xz'):
            ko_name, ko_data = p.name[:-3], lzma.decompress(raw)
        elif p.name.endswith('.ko.gz'):
            ko_name, ko_data = p.name[:-3], gzip.decompress(raw)
        elif p.name.endswith('.ko.zst'):
            ko_name = p.name[:-4]
            ko_data = sp.check_output(['zstd', '-dc', str(p)])
        else:
            ko_name, ko_data = p.name, raw
        entries.append(('lib/modules/' + ko_name, 0o100644, ko_data))
        ko_names.append(ko_name)
    entries.append(('etc/initrd_mods.list', 0o100644, ('\n'.join(ko_names) + '\n').encode('utf-8')))

    buf = io.BytesIO()
    with gzip.GzipFile(filename='', mode='wb', fileobj=buf, mtime=0) as gz:
        gz.write(build_newc_cpio(entries))
    return buf.getvalue(), mod_root.name, len(ko_names)


def stage_signed_uefi_bootchain(rootfs_dir, esp_tree):
    shim_cands = [
        rootfs_dir / 'usr/lib/shim/shimaa64.efi.signed',
        rootfs_dir / 'usr/lib/shim/shimaa64.efi',
    ]
    grub_cands = [
        rootfs_dir / 'usr/lib/grub/arm64-efi-signed/grubaa64.efi.signed',
        rootfs_dir / 'usr/lib/grub/arm64-efi-signed/gcdarm64.efi.signed',
    ]
    shim_src = next((p for p in shim_cands if p.is_file()), None)
    grub_src = next((p for p in grub_cands if p.is_file()), None)
    require(shim_src is not None, 'Missing shim-signed (shimaa64.efi.signed) in live rootfs')
    require(grub_src is not None, 'Missing grub-efi-arm64-signed (grubaa64.efi.signed) in live rootfs')

    shutil.copy2(shim_src, esp_tree / 'EFI/BOOT/BOOTAA64.EFI')
    shutil.copy2(grub_src, esp_tree / 'EFI/BOOT/grubaa64.efi')
    print('  UEFI bootchain: %s (%d KiB) -> %s (%d KiB)' % (
        shim_src.name, shim_src.stat().st_size // 1024,
        grub_src.name, grub_src.stat().st_size // 1024,
    ))


def customize_live_rootfs(rootfs_dir, wifi_fw=None, gpu_fw=None, gmu_fw=None, fallback_deb=None):
    # 1. Keep ONLY the firmware needed by HP Elite Folio (QCA6390 + regulatory.db + Adreno a6* firmware)
    fw_root = rootfs_dir / 'usr/lib/firmware'
    if not fw_root.is_dir():
        fw_root = rootfs_dir / 'lib/firmware'
    if fw_root.is_dir():
        for child in list(fw_root.iterdir()):
            if child.name.startswith('regulatory.db'):
                continue
            if child.name == 'ath11k':
                for sub in list(child.iterdir()):
                    if sub.name != 'QCA6390':
                        shutil.rmtree(sub, ignore_errors=True)
            elif child.name == 'qcom':
                for sub in list(child.iterdir()):
                    if not (sub.name.startswith('a6') and sub.is_file()):
                        if sub.is_dir():
                            shutil.rmtree(sub, ignore_errors=True)
                        else:
                            sub.unlink(missing_ok=True)
            else:
                if child.is_dir():
                    shutil.rmtree(child, ignore_errors=True)
                else:
                    child.unlink(missing_ok=True)

    # 1b. Bake user-provided HP Elite Folio Wi-Fi + GPU firmware directly into live SquashFS
    if wifi_fw is not None:
        wifi_dst = fw_root / 'ath11k/QCA6390/hw2.0/board.bin'
        wifi_dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(wifi_fw, wifi_dst)
        os.chmod(wifi_dst, 0o644)
    if gpu_fw is not None:
        gpu_dst = fw_root / 'qcom/hp/elite-folio/qcdxkmsuc8180.mbn'
        gpu_dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(gpu_fw, gpu_dst)
        os.chmod(gpu_dst, 0o644)
    if gmu_fw is not None:
        gmu_dst = fw_root / 'qcom/a640_gmu.bin'
        gmu_dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(gmu_fw, gmu_dst)
        os.chmod(gmu_dst, 0o644)

    # 2. Remove boot, shim/grub binaries (already staged to FAT32), apt caches & docs from SquashFS
    for sub in ('boot', 'usr/lib/grub', 'usr/lib/shim', 'var/cache/apt/archives', 'var/lib/apt/lists', 'usr/share/doc', 'usr/share/man'):
        p = rootfs_dir / sub
        if p.is_dir():
            for c in list(p.iterdir()):
                if c.is_dir():
                    shutil.rmtree(c, ignore_errors=True)
                else:
                    c.unlink(missing_ok=True)

    # 3. Install folio-install TUI + read-only firmware extractor
    for src_rel, dst_rel in (
        ('installer/folio-install.sh', 'usr/local/sbin/folio-install'),
        ('scripts/folio-extract-firmware.sh', 'usr/local/sbin/folio-extract-firmware'),
    ):
        dst = rootfs_dir / dst_rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(REPO_ROOT / src_rel, dst)
        os.chmod(dst, 0o755)

    if fallback_deb is not None and fallback_deb.is_file():
        fb_dst = rootfs_dir / 'usr/local/share/folio-installer' / fallback_deb.name
        fb_dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(fallback_deb, fb_dst)
        os.chmod(fb_dst, 0o644)

    # Remove any stale /etc/resolv.conf inherited from the build host so NetworkManager manages DNS
    resolv = rootfs_dir / 'etc/resolv.conf'
    if resolv.exists() or resolv.is_symlink():
        resolv.unlink()

    nm_conf = rootfs_dir / 'etc/NetworkManager/conf.d/90-folio-wifi-powersave-off.conf'
    nm_conf.parent.mkdir(parents=True, exist_ok=True)
    nm_conf.write_text('[connection]\nwifi.powersave = 2\n', encoding='utf-8')

    (rootfs_dir / 'etc/hostname').write_text('folio-installer\n', encoding='utf-8')
    mods_txt = (REPO_ROOT / 'config/modules-load.conf').read_text(encoding='utf-8')
    live_mods = [ln for ln in mods_txt.splitlines() if ln.strip() != 'ath11k_pci']
    (rootfs_dir / 'etc/modules-load.d/hp-elite-folio.conf').write_text('\n'.join(live_mods) + '\n', encoding='utf-8')

    mp_dir = rootfs_dir / 'etc/modprobe.d'
    mp_dir.mkdir(parents=True, exist_ok=True)
    (mp_dir / 'folio-installer-defer-wifi.conf').write_text(
        '# Deferred during early live boot so folio-install loads Wi-Fi cleanly after dmesg -n 1\n'
        'blacklist ath11k_pci\n',
        encoding='utf-8',
    )

    dropin = rootfs_dir / 'etc/systemd/system/getty@tty1.service.d/autologin.conf'
    dropin.parent.mkdir(parents=True, exist_ok=True)
    dropin.write_text(
        '[Service]\n'
        'ExecStart=\n'
        'ExecStart=-/sbin/agetty --autologin root --noclear %I $TERM\n',
        encoding='utf-8',
    )
    prof = rootfs_dir / 'root/.profile'
    prof.write_text(
        'if [ "$(tty 2>/dev/null)" = "/dev/tty1" ] && [ -x /usr/local/sbin/folio-install ]; then\n'
        '    /usr/local/sbin/folio-install\n'
        'fi\n',
        encoding='utf-8',
    )


def main():
    parser = argparse.ArgumentParser(description='Build bootable HP Elite Folio Debian 13 ARM64 Net-Install USB image.')
    parser.add_argument('-o', '--output', default=str(DEFAULT_OUT), help='Output raw .img file (default: ./hp-elite-folio-netinst.img)')
    parser.add_argument('--mirror', default='http://deb.debian.org/debian', help='Debian APT mirror')
    parser.add_argument('--allow-missing-firmware', action='store_true', help='Skip interactive prompts if firmware files are missing/mismatched')
    args = parser.parse_args()

    require(os.geteuid() == 0, 'Please run with sudo: sudo python3 installer/build-netinst-img.py')
    check_host_tools()
    require(DTB_PATH.is_file(), 'Missing compiled DTB (%s). Run `make deb` first.' % DTB_PATH)

    wifi_fw, gpu_fw = locate_and_verify_firmware(REPO_ROOT, allow_missing=args.allow_missing_firmware)
    gmu_fw = ensure_a640_gmu(BUILD_DIR / GMU_FW_NAME)

    out_img = Path(args.output).resolve()
    out_img.parent.mkdir(parents=True, exist_ok=True)
    fallback_debs = sorted(BUILD_DIR.glob('hp-elite-folio-support_*_arm64.deb'))

    with tempfile.TemporaryDirectory(prefix='folio-netinst-build-') as td:
        work = Path(td)
        rootfs = work / 'rootfs'
        esp_tree = work / 'esp'
        fw_tree = work / 'fw_part'
        for d in (
            esp_tree / 'EFI/BOOT',
            esp_tree / 'EFI/debian',
            esp_tree / 'boot/grub',
            esp_tree / '.disk',
            esp_tree / 'live',
            esp_tree / 'pool',
            esp_tree / 'firmware',
            fw_tree / 'firmware',
        ):
            d.mkdir(parents=True, exist_ok=True)

        print('[1/5] Bootstrapping lean Debian 13 (trixie) arm64 live-installer rootfs via mmdebstrap...', flush=True)
        sources = (
            'deb %s trixie main contrib non-free non-free-firmware\n'
            'deb %s trixie-updates main contrib non-free non-free-firmware\n'
            'deb http://security.debian.org/debian-security trixie-security main contrib non-free non-free-firmware\n'
        ) % (args.mirror, args.mirror)
        sp.run([
            'mmdebstrap', '--arch=arm64', '--variant=minbase',
            '--include=' + ','.join(LIVE_PACKAGES),
            'trixie', str(rootfs), '-',
        ], input=sources, text=True, check=True)

        print('[2/5] Extracting ARM64 kernel, staging Debian signed shim+GRUB & building live initrd...', flush=True)
        vmlinuz_cands = sorted((rootfs / 'boot').glob('vmlinuz-*'))
        require(len(vmlinuz_cands) >= 1, 'No vmlinuz-* found in live rootfs /boot')
        shutil.copy2(vmlinuz_cands[-1], esp_tree / 'boot/vmlinuz')
        stage_signed_uefi_bootchain(rootfs, esp_tree)
        initrd_bytes, kver, n_mods = build_live_initrd(rootfs)
        (esp_tree / 'boot/initrd.img').write_bytes(initrd_bytes)
        print('  Kernel: %s | Initrd: %.1f MiB (%d modules)' % (kver, len(initrd_bytes) / 1048576, n_mods))

        print('[3/5] Customizing live rootfs (including bundled firmware) and compressing filesystem.squashfs...', flush=True)
        customize_live_rootfs(rootfs, wifi_fw=wifi_fw, gpu_fw=gpu_fw, gmu_fw=gmu_fw, fallback_deb=(fallback_debs[-1] if fallback_debs else None))
        sqfs = esp_tree / 'live/filesystem.squashfs'
        sp.run(['mksquashfs', str(rootfs), str(sqfs), '-comp', 'xz', '-b', '256K', '-noappend'], check=True)
        (esp_tree / 'live/FOLIO_NETINST').write_text('HP Elite Folio Net-Install v0.2.1\n', encoding='utf-8')
        (esp_tree / '.disk/info').write_text('Debian 13 ARM64 HP Elite Folio Net-Install v0.2.1\n', encoding='utf-8')
        print('  SquashFS size: %.1f MiB' % (sqfs.stat().st_size / 1048576))

        print('[4/5] Staging grub.cfg (3x), DTB, fallback .deb, firmware & Windows fallback helper...', flush=True)
        for cfg_rel in ('boot/grub/grub.cfg', 'EFI/BOOT/grub.cfg', 'EFI/debian/grub.cfg'):
            (esp_tree / cfg_rel).write_text(GRUB_CFG, encoding='utf-8')
        shutil.copy2(DTB_PATH, esp_tree / 'boot/sc8180x-hp-elite-folio.dtb')
        if fallback_debs:
            shutil.copy2(fallback_debs[-1], esp_tree / 'pool' / fallback_debs[-1].name)

        if wifi_fw is not None:
            shutil.copy2(wifi_fw, esp_tree / 'firmware' / WIFI_FW_NAME)
            shutil.copy2(wifi_fw, fw_tree / 'firmware' / WIFI_FW_NAME)
        if gpu_fw is not None:
            shutil.copy2(gpu_fw, esp_tree / 'firmware' / GPU_FW_NAME)
            shutil.copy2(gpu_fw, fw_tree / 'firmware' / GPU_FW_NAME)
        if gmu_fw is not None:
            shutil.copy2(gmu_fw, esp_tree / 'firmware' / GMU_FW_NAME)

        shutil.copy2(REPO_ROOT / 'scripts/EXTRACT_FIRMWARE.bat', fw_tree / 'EXTRACT_FIRMWARE.bat')
        shutil.copy2(REPO_ROOT / 'scripts/copy-firmware-from-windows.ps1', fw_tree / 'copy-firmware-from-windows.ps1')
        (fw_tree / 'README.txt').write_bytes(FW_README_TXT.encode('ascii'))

        # Dual-partition GPT layout:
        #   p1: >=512 MiB ef00 EFI System (4K-cluster FAT32, FOLIO_INST)
        #   p2:    64 MiB 0700 Basic Data (FAT32, FOLIO_FW) - Windows-visible fallback
        total_bytes = sum(p.stat().st_size for p in esp_tree.rglob('*') if p.is_file())
        part1_mib = max(512, int(math.ceil(total_bytes / 1048576.0)) + 96)
        part2_mib = 64
        img_mib = part1_mib + part2_mib + 4
        print('[5/5] Creating dual-partition GPT image (%d MiB total: %dM FOLIO_INST + %dM FOLIO_FW)...' % (
            img_mib, part1_mib, part2_mib), flush=True)

        tmp_img = work / 'netinst.img'
        with open(tmp_img, 'wb') as f:
            f.truncate(img_mib * 1024 * 1024)
        sp.run(['sgdisk', '--zap-all', str(tmp_img)], check=True, stdout=sp.DEVNULL)
        sp.run(['sgdisk', '-n', '1:2048:+%dM' % part1_mib, '-t', '1:ef00', '-c', '1:EFI System', str(tmp_img)], check=True, stdout=sp.DEVNULL)
        sp.run(['sgdisk', '-n', '2:0:0', '-t', '2:0700', '-c', '2:FOLIO_FW', str(tmp_img)], check=True, stdout=sp.DEVNULL)

        loop_dev = sp.check_output(['losetup', '--find', '--show', '--partscan', str(tmp_img)], text=True).strip()
        mnt_esp = work / 'mnt_esp'
        mnt_fw = work / 'mnt_fw'
        mnt_esp.mkdir()
        mnt_fw.mkdir()
        try:
            p1_dev = loop_dev + 'p1'
            p2_dev = loop_dev + 'p2'
            sp.run(['mkfs.vfat', '-F', '32', '-s', '8', '-n', 'FOLIO_INST', p1_dev], check=True, stdout=sp.DEVNULL)
            sp.run(['mkfs.vfat', '-F', '32', '-s', '1', '-n', 'FOLIO_FW', p2_dev], check=True, stdout=sp.DEVNULL)

            sp.run(['mount', p1_dev, str(mnt_esp)], check=True)
            sp.run(['mount', p2_dev, str(mnt_fw)], check=True)
            try:
                for src_root, dst_root in ((esp_tree, mnt_esp), (fw_tree, mnt_fw)):
                    for item in src_root.iterdir():
                        dst = dst_root / item.name
                        if item.is_dir():
                            shutil.copytree(item, dst)
                        else:
                            shutil.copy2(item, dst)
                sp.run(['sync'], check=True)
            finally:
                sp.run(['umount', str(mnt_fw)], check=False)
                sp.run(['umount', str(mnt_esp)], check=False)
        finally:
            sp.run(['losetup', '-d', loop_dev], check=False)

        shutil.move(str(tmp_img), str(out_img))
        uid, gid = os.environ.get('SUDO_UID'), os.environ.get('SUDO_GID')
        if uid and gid:
            os.chown(out_img, int(uid), int(gid))
        sha = hashlib.sha256(out_img.read_bytes()).hexdigest()
        fw_summary = 'Wi-Fi=%s, GPU=%s' % (
            'included' if wifi_fw is not None else 'MISSING',
            'included' if gpu_fw is not None else 'MISSING',
        )
        print('\n========================================================================')
        print('  SUCCESS: %s (%.1f MiB)' % (out_img, out_img.stat().st_size / 1048576))
        print('  SHA256:  %s' % sha)
        print('  Firmware baked in: %s' % fw_summary)
        print('========================================================================')
        print('Flash directly to USB Stick A (replace /dev/sdX carefully!):')
        print('  sudo dd if=%s of=/dev/sdX bs=4M status=progress conv=fsync' % out_img.name)
        print('  sudo sgdisk -e /dev/sdX')
        if wifi_fw is not None and gpu_fw is not None:
            print('Ready to boot! Plug USB Stick A into your HP Elite Folio, press F9, and install.')
        else:
            print('Note: Missing firmware can still be extracted later in Windows via FOLIO_FW\\EXTRACT_FIRMWARE.bat.')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, sp.SubprocessError) as e:
        sys.exit('STOP | ' + str(e))
