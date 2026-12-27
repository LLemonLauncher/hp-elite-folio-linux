#!/usr/bin/env python3
"""Build a lean (~320-450 MB) bootable ARM64 Net-Install USB image for HP Elite Folio.

Runs on an x86_64 or arm64 Debian/Ubuntu host (NO multiarch arm64 setup required!):
  sudo python3 installer/build-netinst-img.py

Output:
  build/hp-elite-folio-netinst.img  (GPT raw image with single FAT32 EFI partition,
                                     fits comfortably even on a 1 GB USB stick!)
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
DEFAULT_OUT = BUILD_DIR / 'hp-elite-folio-netinst.img'
DTB_PATH = BUILD_DIR / 'sc8180x-hp-elite-folio.dtb'

LIVE_PACKAGES = [
    'systemd-sysv', 'udev', 'kmod', 'dbus', 'busybox-static',
    'linux-image-arm64', 'grub-efi-arm64-bin',
    'firmware-atheros', 'wireless-regdb', 'rfkill',
    'network-manager', 'wpasupplicant',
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

echo "HP Elite Folio Net-Installer: loading USB/SquashFS/Overlay modules..."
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

$BB mkdir -p /newroot/run/folio-installer-media
$BB mount --move /media /newroot/run/folio-installer-media 2>/dev/null || true
$BB mount --move /dev /newroot/dev 2>/dev/null || $BB umount /dev 2>/dev/null
$BB mount --move /proc /newroot/proc 2>/dev/null || $BB umount /proc 2>/dev/null
$BB mount --move /sys /newroot/sys 2>/dev/null || $BB umount /sys 2>/dev/null
exec $BB switch_root /newroot /sbin/init
echo "[ERROR] switch_root failed!"
while true; do $BB sleep 60; done
"""

GRUB_CFG = """set timeout=3
set default=0

menuentry 'Install Debian 13 ARM64 on HP Elite Folio (Net-Install DT)' {
    search --no-floppy --label --set=root FOLIO_INST
    linux /boot/vmlinuz acpi=off efi=novamap pd_ignore_unused clk_ignore_unused fw_devlink.sync_state=strict deferred_probe_timeout=60 irqchip.gicv3_nolpi=1 console=tty0
    initrd /boot/initrd.img
    devicetree /boot/sc8180x-hp-elite-folio.dtb
}
"""


def require(ok, msg):
    if not ok:
        raise ValueError(msg)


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


def build_grub_efi(rootfs_dir, dst_efi):
    """Build BOOTAA64.EFI using arm64 GRUB modules bootstrapped inside rootfs_dir
    (zero host multiarch arm64 packages required!)."""
    grub_dir = rootfs_dir / 'usr/lib/grub/arm64-efi'
    require(grub_dir.is_dir(), 'grub-efi-arm64-bin modules missing inside live rootfs')
    wanted = [
        'part_gpt', 'part_msdos', 'fat', 'normal', 'boot', 'linux', 'fdt',
        'configfile', 'search', 'search_label', 'search_fs_uuid',
        'echo', 'test', 'loadenv', 'gzio', 'all_video', 'efi_gop',
        'font', 'gfxterm', 'minicmd', 'ls', 'help', 'reboot', 'halt',
    ]
    mods = [m for m in wanted if (grub_dir / (m + '.mod')).is_file()]
    require(len(mods) >= 10, 'Too few GRUB arm64-efi modules found in ' + str(grub_dir))

    # Prefer host grub-mkimage (fast native execution), fall back to arm64 chroot grub-mkimage
    host_mk = shutil.which('grub-mkimage')
    if host_mk:
        r = sp.run([
            host_mk, '-O', 'arm64-efi', '-d', str(grub_dir),
            '-p', '/boot/grub', '-o', str(dst_efi),
        ] + mods, stdout=sp.PIPE, stderr=sp.PIPE, text=True)
        if r.returncode == 0 and dst_efi.is_file() and dst_efi.stat().st_size > 10000:
            return
    sp.run([
        'chroot', str(rootfs_dir), '/usr/bin/grub-mkimage',
        '-O', 'arm64-efi', '-d', '/usr/lib/grub/arm64-efi',
        '-p', '/boot/grub', '-o', '/tmp/BOOTAA64.EFI',
    ] + mods, check=True)
    shutil.move(str(rootfs_dir / 'tmp/BOOTAA64.EFI'), str(dst_efi))


def customize_live_rootfs(rootfs_dir):
    # 1. Keep only QCA6390 Wi-Fi firmware + regulatory.db inside live SquashFS so image stays <= 450 MB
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
            else:
                if child.is_dir():
                    shutil.rmtree(child, ignore_errors=True)
                else:
                    child.unlink(missing_ok=True)

    # 2. Remove boot, grub modules (already compiled into BOOTAA64.EFI), apt caches & docs from SquashFS
    for sub in ('boot', 'usr/lib/grub', 'var/cache/apt/archives', 'var/lib/apt/lists', 'usr/share/doc', 'usr/share/man'):
        p = rootfs_dir / sub
        if p.is_dir():
            for c in list(p.iterdir()):
                if c.is_dir():
                    shutil.rmtree(c, ignore_errors=True)
                else:
                    c.unlink(missing_ok=True)

    # 3. Install folio-install TUI script, hardware modules-load & TTY1 autologin
    inst_dst = rootfs_dir / 'usr/local/sbin/folio-install'
    inst_dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(REPO_ROOT / 'installer/folio-install.sh', inst_dst)
    os.chmod(inst_dst, 0o755)

    (rootfs_dir / 'etc/hostname').write_text('folio-installer\n', encoding='utf-8')
    (rootfs_dir / 'etc/modules-load.d/hp-elite-folio.conf').write_text(
        (REPO_ROOT / 'config/modules-load.conf').read_text(encoding='utf-8'), encoding='utf-8'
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
    parser.add_argument('-o', '--output', default=str(DEFAULT_OUT), help='Output raw .img file')
    parser.add_argument('--mirror', default='http://deb.debian.org/debian', help='Debian APT mirror')
    args = parser.parse_args()

    require(os.geteuid() == 0, 'Please run with sudo: sudo python3 installer/build-netinst-img.py')
    check_host_tools()
    require(DTB_PATH.is_file(), 'Missing compiled DTB (%s). Run `make deb` first.' % DTB_PATH)

    out_img = Path(args.output).resolve()
    out_img.parent.mkdir(parents=True, exist_ok=True)
    fallback_debs = sorted(BUILD_DIR.glob('hp-elite-folio-support_*_arm64.deb'))

    with tempfile.TemporaryDirectory(prefix='folio-netinst-build-') as td:
        work = Path(td)
        rootfs = work / 'rootfs'
        esp_tree = work / 'esp'
        for d in (esp_tree / 'EFI/BOOT', esp_tree / 'boot/grub', esp_tree / 'live', esp_tree / 'pool'):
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

        print('[2/5] Extracting ARM64 kernel, building BOOTAA64.EFI & lean Folio live initrd...', flush=True)
        vmlinuz_cands = sorted((rootfs / 'boot').glob('vmlinuz-*'))
        require(len(vmlinuz_cands) >= 1, 'No vmlinuz-* found in live rootfs /boot')
        shutil.copy2(vmlinuz_cands[-1], esp_tree / 'boot/vmlinuz')
        build_grub_efi(rootfs, esp_tree / 'EFI/BOOT/BOOTAA64.EFI')
        initrd_bytes, kver, n_mods = build_live_initrd(rootfs)
        (esp_tree / 'boot/initrd.img').write_bytes(initrd_bytes)
        print('  Kernel: %s | Initrd: %.1f MiB (%d modules)' % (kver, len(initrd_bytes) / 1048576, n_mods))

        print('[3/5] Customizing live rootfs and compressing filesystem.squashfs...', flush=True)
        customize_live_rootfs(rootfs)
        sqfs = esp_tree / 'live/filesystem.squashfs'
        sp.run(['mksquashfs', str(rootfs), str(sqfs), '-comp', 'xz', '-b', '256K', '-noappend'], check=True)
        (esp_tree / 'live/FOLIO_NETINST').write_text('HP Elite Folio Net-Install v4.0.1\n', encoding='utf-8')
        print('  SquashFS size: %.1f MiB' % (sqfs.stat().st_size / 1048576))

        print('[4/5] Staging grub.cfg, DTB & fallback .deb...', flush=True)
        (esp_tree / 'boot/grub/grub.cfg').write_text(GRUB_CFG, encoding='utf-8')
        shutil.copy2(DTB_PATH, esp_tree / 'boot/sc8180x-hp-elite-folio.dtb')
        if fallback_debs:
            shutil.copy2(fallback_debs[-1], esp_tree / 'pool' / fallback_debs[-1].name)

        total_bytes = sum(p.stat().st_size for p in esp_tree.rglob('*') if p.is_file())
        part_mib = int(math.ceil(total_bytes / 1048576.0)) + 64
        img_mib = part_mib + 4
        print('[5/5] Creating GPT raw disk image (%d MiB total; fits on 1 GB+ USB stick)...' % img_mib, flush=True)

        tmp_img = work / 'netinst.img'
        with open(tmp_img, 'wb') as f:
            f.truncate(img_mib * 1024 * 1024)
        sp.run(['sgdisk', '--zap-all', str(tmp_img)], check=True, stdout=sp.DEVNULL)
        sp.run(['sgdisk', '-n', '1:2048:-2048', '-t', '1:ef00', '-c', '1:FOLIO_INST', str(tmp_img)], check=True, stdout=sp.DEVNULL)

        loop_dev = sp.check_output(['losetup', '--find', '--show', '--partscan', str(tmp_img)], text=True).strip()
        mnt_dir = work / 'mnt'
        mnt_dir.mkdir()
        try:
            part_dev = loop_dev + 'p1'
            sp.run(['mkfs.vfat', '-F', '32', '-n', 'FOLIO_INST', part_dev], check=True, stdout=sp.DEVNULL)
            sp.run(['mount', part_dev, str(mnt_dir)], check=True)
            try:
                for item in esp_tree.iterdir():
                    dst = mnt_dir / item.name
                    if item.is_dir():
                        shutil.copytree(item, dst)
                    else:
                        shutil.copy2(item, dst)
                sp.run(['sync'], check=True)
            finally:
                sp.run(['umount', str(mnt_dir)], check=False)
        finally:
            sp.run(['losetup', '-d', loop_dev], check=False)

        shutil.move(str(tmp_img), str(out_img))
        uid, gid = os.environ.get('SUDO_UID'), os.environ.get('SUDO_GID')
        if uid and gid:
            os.chown(out_img, int(uid), int(gid))
        sha = hashlib.sha256(out_img.read_bytes()).hexdigest()
        print('\n========================================================================')
        print('  SUCCESS: %s (%.1f MiB)' % (out_img, out_img.stat().st_size / 1048576))
        print('  SHA256:  %s' % sha)
        print('========================================================================')
        print('Flash to your installer USB stick (replace /dev/sdX carefully!):')
        print('  sudo dd if=%s of=/dev/sdX bs=4M status=progress conv=fsync' % out_img)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, sp.SubprocessError) as e:
        sys.exit('STOP | ' + str(e))
