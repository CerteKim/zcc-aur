#!/usr/bin/env bash
set -euo pipefail

# Build a lightweight CLI Live USB image for Xiaomi Book S 12.4 (SC8180X).
#
# Layout (GPT disk image, ready for `dd` to USB):
#   Partition 1 (EF00, FAT32, label MIBOOK_EFI, 384 MiB):
#     - /EFI/BOOT/BOOTAA64.EFI    (reused host embedded-DTB GRUB EFI; no grub-install)
#     - /grub/grub.cfg & modules  (matches bootaa64.efi prefix `(,gpt1)/grub`)
#     - /vmlinuz-linux-mibook-mainline, /initramfs-mibook-live.img, /dtb/...
#     - /firmware/README.txt      (~280 MiB free space for user drop-in vendor blobs)
#   Partition 2 (8300, ext4, label MIBOOK_LIVE):
#     - /airootfs.sfs             (zstd SquashFS rootfs, mounted with tmpfs overlayfs)
#
# Zero proprietary firmware is bundled in the image.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="${REPO_DIR:-$ROOT_DIR/repo}"
WORK_DIR="${WORK_DIR:-$SCRIPT_DIR/work}"
OUT_DIR="${OUT_DIR:-$SCRIPT_DIR/out}"

BOOTAA64_EFI="${BOOTAA64_EFI:-/boot/EFI/Boot/bootaa64.efi}"
GRUB_MOD_DIR="${GRUB_MOD_DIR:-/boot/grub/arm64-efi}"
ESP_SIZE_MIB="${ESP_SIZE_MIB:-384}"

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: Please run as root (e.g. sudo ./archiso/build-iso.sh)" >&2
    exit 1
fi

for cmd in pacstrap arch-chroot mksquashfs mkfs.fat mmd mcopy mkfs.ext4 sgdisk dd; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ERROR: Missing required tool: $cmd" >&2
        exit 1
    fi
done

if [[ ! -f "$BOOTAA64_EFI" ]]; then
    echo "ERROR: Working GRUB EFI not found at $BOOTAA64_EFI" >&2
    echo "       Set BOOTAA64_EFI=/path/to/bootaa64.efi" >&2
    exit 1
fi

if [[ ! -d "$GRUB_MOD_DIR" ]]; then
    echo "ERROR: GRUB arm64-efi modules directory not found at $GRUB_MOD_DIR" >&2
    exit 1
fi

if [[ ! -f "$REPO_DIR/zcc-aur.db" ]]; then
    echo "ERROR: Local repo DB not found at $REPO_DIR/zcc-aur.db" >&2
    exit 1
fi

echo "==> Cleaning previous work directory: $WORK_DIR"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR/rootfs" "$WORK_DIR/live_part" "$OUT_DIR"

PACMAN_CONF="$WORK_DIR/pacman.conf"
sed "s|@REPO_DIR@|$REPO_DIR|g" "$SCRIPT_DIR/pacman.conf.in" > "$PACMAN_CONF"

mapfile -t PKGS < <(grep -vE '^\s*(#|$)' "$SCRIPT_DIR/packages.aarch64")

echo "==> Bootstrapping rootfs (${#PKGS[@]} packages)..."
pacstrap -C "$PACMAN_CONF" -c -G -M "$WORK_DIR/rootfs" "${PKGS[@]}"

ROOTFS="$WORK_DIR/rootfs"

echo "==> Installing Live overlay files and initcpio hook..."
cp -a "$SCRIPT_DIR/airootfs/." "$ROOTFS/"
chmod 0755 "$ROOTFS/usr/local/bin/mibook-load-firmware"
install -Dm644 "$SCRIPT_DIR/initcpio/install/mibook-live" \
    "$ROOTFS/usr/lib/initcpio/install/mibook-live"
install -Dm644 "$SCRIPT_DIR/initcpio/hooks/mibook-live" \
    "$ROOTFS/usr/lib/initcpio/hooks/mibook-live"

cat > "$ROOTFS/etc/mkinitcpio-mibook-live.conf" <<'EOF'
MODULES=()
BINARIES=()
FILES=()
HOOKS=(base udev modconf keyboard block mibook-live)
COMPRESSION="zstd"
EOF

echo "==> Configuring Live system defaults..."
echo "mibook-live" > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" <<'EOF'
127.0.0.1 localhost
::1       localhost
127.0.1.1 mibook-live.localdomain mibook-live
EOF
ln -sf /usr/share/zoneinfo/UTC "$ROOTFS/etc/localtime"
echo "LANG=C.UTF-8" > "$ROOTFS/etc/locale.conf"

# Allow passwordless root login on tty1 autologin
arch-chroot "$ROOTFS" passwd -d root >/dev/null

# Enable essential networking & Qualcomm userspace services
for svc in \
    iwd.service \
    dhcpcd.service \
    systemd-resolved.service \
    sshd.service \
    qrtr-ns.service \
    pd-mapper.service \
    rmtfs.service \
    tqftpserv.service; do
    if [[ -e "$ROOTFS/usr/lib/systemd/system/$svc" ]]; then
        ln -sf "/usr/lib/systemd/system/$svc" \
            "$ROOTFS/etc/systemd/system/multi-user.target.wants/$svc"
    fi
done

# Configure iwd for automatic DHCP via built-in or dhcpcd
mkdir -p "$ROOTFS/etc/iwd"
cat > "$ROOTFS/etc/iwd/main.conf" <<'EOF'
[General]
EnableNetworkConfiguration=true
EOF

# Detect installed kernel release
KVER="$(basename "$(echo "$ROOTFS"/usr/lib/modules/*-mibook-mainline)")"
echo "==> Generating Live initramfs for kernel $KVER..."
arch-chroot "$ROOTFS" mkinitcpio \
    -c /etc/mkinitcpio-mibook-live.conf \
    -k "$KVER" \
    -g /boot/initramfs-mibook-live.img

echo "==> Staging boot assets..."
cp "$ROOTFS/boot/vmlinuz-linux-mibook-mainline" "$WORK_DIR/vmlinuz-linux-mibook-mainline"
cp "$ROOTFS/boot/initramfs-mibook-live.img" "$WORK_DIR/initramfs-mibook-live.img"
cp "$ROOTFS/boot/dtb/linux-mibook-mainline/qcom/sc8180x-xiaomi-book-12.4.dtb" \
    "$WORK_DIR/sc8180x-xiaomi-book-12.4.dtb"

echo "==> Trimming unnecessary non-QCOM firmware and caches from Live rootfs..."
for fwdir in \
    amdgpu nvidia radeon i915 xe intel mellanox netronome liquidio \
    cavium marvell mrvl ti-connectivity mediatek brcm rtlwifi rtl_bt \
    cypress broadcom cirrus cxgb4 qlogic bnx2x; do
    rm -rf "$ROOTFS/usr/lib/firmware/$fwdir"
done
rm -rf "$ROOTFS"/var/cache/pacman/pkg/* \
       "$ROOTFS"/boot/* \
       "$ROOTFS"/usr/share/doc/* \
       "$ROOTFS"/usr/share/man/*

echo "==> Building SquashFS (airootfs.sfs)..."
mksquashfs "$ROOTFS" "$WORK_DIR/live_part/airootfs.sfs" \
    -comp zstd -Xcompression-level 15 -noappend -processors 4

echo "==> Building Partition 1: FAT32 ESP (${ESP_SIZE_MIB} MiB, label MIBOOK_EFI)..."
ESP_IMG="$WORK_DIR/esp.img"
truncate -s "${ESP_SIZE_MIB}M" "$ESP_IMG"
mkfs.fat -F 32 -n MIBOOK_EFI "$ESP_IMG" >/dev/null

mmd -i "$ESP_IMG" ::/EFI ::/EFI/BOOT ::/grub ::/grub/arm64-efi ::/dtb ::/firmware
mcopy -i "$ESP_IMG" "$BOOTAA64_EFI" ::/EFI/BOOT/BOOTAA64.EFI
mcopy -i "$ESP_IMG" "$SCRIPT_DIR/grub.cfg" ::/grub/grub.cfg
mcopy -i "$ESP_IMG" "$GRUB_MOD_DIR"/*.mod "$GRUB_MOD_DIR"/*.lst ::/grub/arm64-efi/
mcopy -i "$ESP_IMG" "$WORK_DIR/vmlinuz-linux-mibook-mainline" ::/vmlinuz-linux-mibook-mainline
mcopy -i "$ESP_IMG" "$WORK_DIR/initramfs-mibook-live.img" ::/initramfs-mibook-live.img
mcopy -i "$ESP_IMG" "$WORK_DIR/sc8180x-xiaomi-book-12.4.dtb" ::/dtb/sc8180x-xiaomi-book-12.4.dtb
mcopy -i "$ESP_IMG" "$SCRIPT_DIR/firmware-README.txt" ::/firmware/README.txt

echo "==> Building Partition 2: ext4 Live rootfs (label MIBOOK_LIVE)..."
SFS_BYTES="$(stat -c %s "$WORK_DIR/live_part/airootfs.sfs")"
LIVE_MIB="$(( (SFS_BYTES / 1048576) + 32 ))"
LIVE_IMG="$WORK_DIR/live.img"
truncate -s "${LIVE_MIB}M" "$LIVE_IMG"
mkfs.ext4 -q -F -L MIBOOK_LIVE -d "$WORK_DIR/live_part" "$LIVE_IMG"

echo "==> Assembling GPT Live USB disk image..."
# 1 MiB header + ESP + LIVE + 1 MiB backup GPT tail
TOTAL_MIB="$(( 1 + ESP_SIZE_MIB + LIVE_MIB + 1 ))"
OUT_IMG="$OUT_DIR/archlinux-mibook-12.4-${KVER}-aarch64.img"
rm -f "$OUT_IMG"
truncate -s "${TOTAL_MIB}M" "$OUT_IMG"

P1_START_SEC=2048
P1_END_SEC="$(( P1_START_SEC + (ESP_SIZE_MIB * 2048) - 1 ))"
P2_START_SEC="$(( P1_END_SEC + 1 ))"
P2_END_SEC="$(( P2_START_SEC + (LIVE_MIB * 2048) - 1 ))"

sgdisk -Z "$OUT_IMG" >/dev/null
sgdisk \
    -n "1:${P1_START_SEC}:${P1_END_SEC}" -t 1:ef00 -c 1:MIBOOK_EFI \
    -n "2:${P2_START_SEC}:${P2_END_SEC}" -t 2:8300 -c 2:MIBOOK_LIVE \
    "$OUT_IMG" >/dev/null

dd if="$ESP_IMG"  of="$OUT_IMG" bs=1M seek=1 conv=notrunc status=none
dd if="$LIVE_IMG" of="$OUT_IMG" bs=1M seek="$(( 1 + ESP_SIZE_MIB ))" conv=notrunc status=none

if [[ -n "${SUDO_UID:-}" && -n "${SUDO_GID:-}" ]]; then
    chown -R "$SUDO_UID:$SUDO_GID" "$OUT_DIR"
fi

echo
echo "==> Done! Live USB image created:"
ls -lh "$OUT_IMG"
sgdisk -p "$OUT_IMG"
echo
echo "Write to USB:"
echo "  sudo dd if=$OUT_IMG of=/dev/sdX bs=4M status=progress conv=fsync"
echo "Then copy your vendor firmware into the MIBOOK_EFI/firmware/ directory."
