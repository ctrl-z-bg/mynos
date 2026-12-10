#!/bin/sh
# A USB stick's image of MyNOS for a PC (mynos-gx3x.1): x86-64, UEFI
# (Secure Boot off). One MBR partition, FAT32: GRUB as the removable
# media's loader (EFI/BOOT/BOOTX64.EFI), Multiboot2, the kernel and its
# modules in boot/mynos; the same partition is MyNOS's /disk (fatfs: the
# first FAT partition; usbd and umsd: the stick, usb0). Like the Pi's
# card (tools/make-sd-raspi.sh): written whole with dd, nothing else.
# Build MyNOS for x86-64 first (tools/build-x86_64.sh).
#
# Usage: tools/make-usb-pc.sh [OUT [SIZE_MB]]   (tmp/mynos-pc.img, 512)
#   dd if=tmp/mynos-pc.img of=/dev/sdX bs=4M conv=fsync   (the whole stick)
# Tried in QEMU with UEFI (OVMF), the image as a USB stick:
#   qemu-system-x86_64 -machine q35 -accel kvm -m 1024 -smp 4 \
#     -bios /usr/share/ovmf/OVMF.fd -device qemu-xhci \
#     -drive file=tmp/mynos-pc.img,format=raw,if=none,id=stick \
#     -device usb-storage,drive=stick -serial null -serial stdio
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
out=${1:-tmp/mynos-pc.img}
size=${2:-512}
case "$out" in   # the container sees the repository only
    /*|../*) echo "make-usb-pc.sh: OUT must be a path inside the repository" >&2; exit 1 ;;
esac
t=build/x86_64/tree
kernel=$t/build/x86_64/kernel.elf
for f in $kernel $t/system/ocamlrun $t/services/registry/registry \
         $t/services/fs/memrofs/memrofsd $t/system/ramdisk.dsk; do
    [ -f "$f" ] || { echo "make-usb-pc.sh: no $f: build first (tools/build-x86_64.sh)" >&2; exit 1; }
done
version=$(cat $t/VERSION 2>/dev/null || tools/version.sh)
w=tmp/usb-pc
rm -rf "$w"; mkdir -p "$w" "$(dirname "$out")"
# GRUB's own configuration, built into BOOTX64.EFI: the partition with
# MyNOS, then its grub.cfg (which can be edited on the stick)
cat > "$w/embedded.cfg" <<'CFG'
insmod part_msdos
insmod fat
search --no-floppy --set=root --file /boot/mynos/kernel.elf
set prefix=($root)/boot/grub
configfile /boot/grub/grub.cfg
CFG
# a module's command line is its argv, after the file's name: argv[0]
# the program's name, as with QEMU's -initrd (tools/make-iso.sh)
cat > "$w/grub.cfg" <<CFG
set timeout=3
set default=0
insmod all_video
# the firmware's own mode (the panel's, 32 bits), not one GRUB would pick
# (QEMU's standard VGA: 24 bits, which the console does not draw)
set gfxpayload=keep
menuentry "MyNOS $version (x86-64)" {
    multiboot2 /boot/mynos/kernel.elf
    module2 /boot/mynos/ocamlrun ocamlrun
    module2 /boot/mynos/registry registry
    module2 /boot/mynos/memrofsd memrofsd
    module2 /boot/mynos/ramdisk.dsk ramdisk.dsk
    boot
}
menuentry "MyNOS $version (x86-64), its messages on the screen" {
    multiboot2 /boot/mynos/kernel.elf verbose
    module2 /boot/mynos/ocamlrun ocamlrun
    module2 /boot/mynos/registry registry
    module2 /boot/mynos/memrofsd memrofsd
    module2 /boot/mynos/ramdisk.dsk ramdisk.dsk
    boot
}
CFG
tools/in-container.sh dev-x86_64 sh -euc "
  grub-mkstandalone -O x86_64-efi -o $w/BOOTX64.EFI \
    --modules='part_msdos part_gpt fat multiboot2 normal search search_fs_file configfile efi_gop efi_uga all_video' \
    --locales= --fonts= 'boot/grub/grub.cfg=$w/embedded.cfg'
  rm -f $out
  truncate -s ${size}M $out
  # the MBR: one partition, FAT32 (0x0C, active), from 1 MB to the end
  python3 - $out $size <<'PY'
import struct, sys
path, size = sys.argv[1], int(sys.argv[2])
start, count = 2048, size * 2048 - 2048
entry = struct.pack('<B3sB3sII', 0x80, b'\xfe\xff\xff', 0x0C, b'\xfe\xff\xff', start, count)
with open(path, 'r+b') as f:
    f.seek(446); f.write(entry + bytes(48) + b'\x55\xaa')
PY
  img=$out@@1M
  mformat -i \$img -F -T $(( size * 2048 - 2048 )) -v MYNOS ::
  mmd -i \$img ::/EFI ::/EFI/BOOT ::/boot ::/boot/grub ::/boot/mynos
  mcopy -i \$img $w/BOOTX64.EFI ::/EFI/BOOT/BOOTX64.EFI
  mcopy -i \$img $w/grub.cfg ::/boot/grub/grub.cfg
  mcopy -i \$img $kernel ::/boot/mynos/kernel.elf
  mcopy -i \$img $t/system/ocamlrun $t/services/registry/registry \
    $t/services/fs/memrofs/memrofsd $t/system/ramdisk.dsk ::/boot/mynos/
  printf 'MyNOS %s for a PC (x86-64, UEFI). This partition is /disk too.\r\n' '$version' > $w/README.TXT
  mcopy -i \$img $w/README.TXT ::/README.TXT
"
rm -rf "$w"
echo "make-usb-pc.sh: $out (${size} MB): dd if=$out of=/dev/sdX bs=4M conv=fsync"
