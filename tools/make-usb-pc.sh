#!/bin/sh
# A USB stick's image of MyNOS for a PC (mynos-gx3x.1): x86-64, UEFI
# (Secure Boot off). One MBR partition, FAT32: GRUB as the removable
# media's loader (EFI/BOOT/BOOTX64.EFI), Multiboot2, the kernel and its
# modules in boot/mynos; the same partition is MyNOS's disk, /mnt/disk0 (fatfs: the
# first FAT partition; usbd and umsd: the stick, usb0). Like the Pi's
# card (tools/make-sd-raspi.sh): written whole with dd, nothing else.
# Build MyNOS for x86-64 first (tools/build-x86_64.sh).
#
# An old PC with a BIOS boots it too (mynos-gx3x.11: an Atom N270, a
# processor of 32 bits): GRUB for a BIOS in the MBR and the gap before the
# partition, and MyNOS for the i386 beside the x86-64's (boot/mynos/i386,
# if it is built: tools/build-all.sh); a processor without long mode
# starts the i386's in a VBE mode (its console and windows on it; an entry
# keeps VGA's text), another the x86-64's in a VBE mode.
# I386=0 leaves the i386's out.
# ROUND=1 makes a stick that does a hardware round by itself at each boot
# (tests/hwround/hwround.ml; ROUND_SWITCHES="igfxwindows ..." for
# /home/user): build with tools/build-all.sh first. With it, UVD_CLIPS (a
# folder: tests/hwround/uvd-clips.sh's, tmp/uvd-clips by default) the
# Radeon Palm's video decoder's clips, ROUND_UVDCLK its clock dividers.
#
# EXT2=1: two partitions (doc/decisions/ext2-system-disk.md): GRUB and the
# kernels on a small FAT one, BOOT; MyNOS's own disk ext2, MYNOS. Needs
# e2fsprogs here; a stick already in use: tools/ext2-disk.py card.
#
# PKGS="name...": packages installed on the stick already, as pkg install
# would (tools/pkgs-preinstall.py: bytecode ones, from this build's
# tmp/packages; their services as pkg writes them). Unset: the imager
# (mynos-36y6.2), if built; PKGS= none.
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
[ -z "${EXT2:-}" ] || "$root/tools/ext2-disk.py" check        # (now, not after all the work)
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
# each module's checksum (CRC-32, zlib's) on its line: the kernel checks
# it at boot and says it (mynos-gx3x.12: a damaged RAM disk on the Y11)
crc() { python3 -c 'import sys, zlib; print("crc32=%08x" % (zlib.crc32(open(sys.argv[1], "rb").read()) & 0xffffffff))' "$1"; }
c_run=$(crc $t/system/ocamlrun) c_reg=$(crc $t/services/registry/registry)
c_mem=$(crc $t/services/fs/memrofs/memrofsd) c_rd=$(crc $t/system/ramdisk.dsk)
# the i386's, if built (and wanted)
i386=
if [ "${I386:-1}" != 0 ] && [ -f mynos-core/kernel/kernel.elf ] && [ -f system/ramdisk.dsk ] &&
   [ -f "$(tools/ocamlrun-path.sh)" ] && [ -f services/registry/registry ]; then
    i386=yes
    ocamlrun32=$(tools/ocamlrun-path.sh)
    ocamlrun32=${ocamlrun32#"$root"/}      # (the container sees the repository only)
    c_run32=$(crc "$ocamlrun32") c_reg32=$(crc services/registry/registry)
    c_mem32=$(crc services/fs/memrofs/memrofsd) c_rd32=$(crc system/ramdisk.dsk)
fi
w=tmp/usb-pc
rm -rf "$w"; mkdir -p "$w" "$(dirname "$out")"
# PKGS: their files made ready in $w/pkgs (pkg/NAME/..., bin/...)
pkgs_ready=
PKGS=${PKGS-?imager}
if [ -n "$PKGS" ]; then
  tools/pkgs-preinstall.py "$t/tmp/packages" "$w/pkgs" $PKGS
  pkgs_ready=yes
fi
# a hardware round (mynos-eblt), ROUND=1: tests/hwround's program, its
# page and viewer.byte in /home/user, /etc/autostart running the program
# at boot (both named vncd: displayd gives the keys and the pointer to
# that one only, mynos-ljp7): the stick does the round by itself; ROUND_SWITCHES, files for
# /etc/drivers (igfxwindows...; round...: /home/user) that the round wants from the first boot
round=
if [ "${ROUND:-0}" = 1 ]; then
  for f in tests/hwround/hwround.byte tests/hwround/long2.html tests/viewer/viewer.byte; do
    [ -f "$f" ] || { echo "make-usb-pc.sh: no $f: build first (tools/build-all.sh)" >&2; exit 1; }
  done
  round=yes
  mkdir -p "$w/round"
  printf '/home/user/round/vncd.byte\n' > "$w/round/autostart"
  for s in ${ROUND_SWITCHES:-}; do : > "$w/round/$s"; done
  # (ROUND_UVDCLK="V:D": the UVD's clock dividers, /etc/drivers/uvdclk (gpud's UVD module),
  # read off a Linux on the same machine: the round tries them after the
  # firmware's clocks)
  if [ -n "${ROUND_UVDCLK:-}" ]; then
    printf '%s\n' "$ROUND_UVDCLK" > "$w/round/uvdclk"
    ROUND_SWITCHES="${ROUND_SWITCHES:-} uvdclk"
  fi
fi
# Intel's Wi-Fi firmware for iwmd (mynos-gx3x.8: the Wireless-AC 3165's),
# linux-firmware's, from this machine (IWLWIFI_FW, or /lib/firmware, as
# it is or compressed), with its licence (Intel's: redistributed in binary
# form, its notice beside it); without it, no Wi-Fi on such a PC
iwlfw=
for f in ${IWLWIFI_FW:-} /lib/firmware/iwlwifi-7265D-29.ucode /lib/firmware/iwlwifi-7265D-29.ucode.zst \
         /lib/firmware/iwlwifi-7265D-29.ucode.xz; do
  [ -f "$f" ] || continue
  case $f in
    *.zst) zstd -q -d -c < "$f" > "$w/iwlwifi-7265D-29.ucode" || continue ;;   # (stdin: zstd skips a link given by name)
    *.xz) xz -d -c < "$f" > "$w/iwlwifi-7265D-29.ucode" || continue ;;
    *) cp "$f" "$w/iwlwifi-7265D-29.ucode" ;;
  esac
  iwlfw=yes
  break
done
if [ -n "$iwlfw" ]; then
  lic=/usr/share/doc/linux-firmware-intel-wireless/copyright
  [ -f "$lic" ] || lic=/usr/share/doc/linux-firmware/copyright
  awk '/^License: Redistributable-iwlwifi_firmware/{c++} c==2&&/^License:/&&!/iwlwifi/{exit} c==2' "$lic" \
    2>/dev/null | sed 's/^ //; s/^\.$//' > "$w/LICENCE.iwlwifi.txt"
  [ -s "$w/LICENCE.iwlwifi.txt" ] || printf 'Intel iwlwifi firmware: see LICENCE.iwlwifi_firmware in linux-firmware.\n' > "$w/LICENCE.iwlwifi.txt"
else
  echo "make-usb-pc.sh: no iwlwifi-7265D-29.ucode here (linux-firmware): no Wi-Fi for an Intel 3165" >&2
fi
# Ralink's Wi-Fi microcode for rt2860d (mynos-9a4o: the ASUS X501U's
# RT5390, rt2860.bin; an RT3290's, rt3290.bin), linux-firmware's, from this
# machine (RALINK_FW, a folder with them, or /lib/firmware, as they are or
# compressed), with their licence (Ralink's: redistributed in binary form,
# its notice beside them; not in MyNOS's repository nor its packages);
# without them, no Wi-Fi on such a PC
ralfw=
for n in rt2860.bin rt3290.bin; do
  for f in ${RALINK_FW:+$RALINK_FW/$n} /lib/firmware/$n /lib/firmware/$n.zst /lib/firmware/$n.xz; do
    [ -f "$f" ] || continue
    case $f in
      *.zst) zstd -q -d -c < "$f" > "$w/$n" || continue ;;   # (stdin: zstd skips a link given by name)
      *.xz) xz -d -c < "$f" > "$w/$n" || continue ;;
      *) cp "$f" "$w/$n" ;;
    esac
    ralfw="$ralfw $n"
    break
  done
done
if [ -n "$ralfw" ]; then
  lic=/usr/share/doc/linux-firmware-mediatek/copyright
  [ -f "$lic" ] || lic=/usr/share/doc/linux-firmware/copyright
  [ -n "${RALINK_FW:-}" ] && [ -f "$RALINK_FW/LICENCE.ralink-firmware.txt" ] && lic=$RALINK_FW/LICENCE.ralink-firmware.txt
  case $lic in
    *LICENCE.ralink-firmware.txt) cp "$lic" "$w/LICENCE.ralink-firmware.txt" ;;
    *) awk '/^License: Redistributable-ralink-firmware$/{c++} c==2&&/^License:/&&!/ralink-firmware$/{exit} c==2' "$lic" \
         2>/dev/null | sed 's/^ //; s/^\.$//' > "$w/LICENCE.ralink-firmware.txt" ;;
  esac
  [ -s "$w/LICENCE.ralink-firmware.txt" ] || printf 'Ralink firmware: see LICENCE.ralink-firmware.txt in linux-firmware.\n' > "$w/LICENCE.ralink-firmware.txt"
else
  echo "make-usb-pc.sh: no rt2860.bin here (linux-firmware): no Wi-Fi for a Ralink RT5390" >&2
fi
# Broadcom's Wi-Fi microcode for brcmsd (mynos-6k1h: the Samsung 305U's
# BCM4313), linux-firmware's brcm/bcm43xx-0.fw and its table
# bcm43xx_hdr-0.fw, from this machine (BRCM_FW, a folder with them, or
# /lib/firmware/brcm, as they are or compressed), with their licence
# (Broadcom's: redistributed complete and unmodified with the agreement
# beside them; not in MyNOS's repository nor its packages); without them,
# no Wi-Fi on such a PC
brcmfw=
for n in bcm43xx-0.fw bcm43xx_hdr-0.fw; do
  for f in ${BRCM_FW:+$BRCM_FW/$n} /lib/firmware/brcm/$n /lib/firmware/brcm/$n.zst /lib/firmware/brcm/$n.xz; do
    [ -f "$f" ] || continue
    case $f in
      *.zst) zstd -q -d -c < "$f" > "$w/$n" || continue ;;   # (stdin: zstd skips a link given by name)
      *.xz) xz -d -c < "$f" > "$w/$n" || continue ;;
      *) cp "$f" "$w/$n" ;;
    esac
    brcmfw="$brcmfw $n"
    break
  done
done
case $brcmfw in
  *bcm43xx-0.fw*bcm43xx_hdr-0.fw*) ;;
  *) [ -n "$brcmfw" ] && echo "make-usb-pc.sh: only$brcmfw of Broadcom's two microcode files here: none taken" >&2
     brcmfw= ;;
esac
if [ -n "$brcmfw" ]; then
  lic=/usr/share/doc/linux-firmware-broadcom-wireless/copyright
  [ -f "$lic" ] || lic=/usr/share/doc/linux-firmware/copyright
  [ -n "${BRCM_FW:-}" ] && [ -f "$BRCM_FW/LICENCE.broadcom_bcm43xx" ] && lic=$BRCM_FW/LICENCE.broadcom_bcm43xx
  case $lic in
    *LICENCE.broadcom_bcm43xx) cp "$lic" "$w/LICENCE.broadcom_bcm43xx.txt" ;;
    *) awk '/^License: Redistributable-broadcom_bcm43xx$/{c++} c==2&&/^License:/&&!/broadcom_bcm43xx$/{exit} c==2' "$lic" \
         2>/dev/null | sed 's/^ //; s/^\.$//' > "$w/LICENCE.broadcom_bcm43xx.txt" ;;
  esac
  [ -s "$w/LICENCE.broadcom_bcm43xx.txt" ] || printf 'Broadcom bcm43xx firmware: see LICENCE.broadcom_bcm43xx in linux-firmware.\n' > "$w/LICENCE.broadcom_bcm43xx.txt"
else
  echo "make-usb-pc.sh: no brcm/bcm43xx-0.fw here (linux-firmware): no Wi-Fi for a Broadcom BCM4313" >&2
fi
# AMD's Radeon microcode for gpud (mynos-rawl.1: the Samsung 305U's and
# the ASUS X501U's Radeon Palm): linux-firmware's radeon/PALM_pfp.bin and
# PALM_me.bin (the command processor's), SUMO_rlc.bin (its RLC's) and
# SUMO_uvd.bin (the video decoder's, gpud's UVD module), from this machine
# (RADEON_FW, a folder with them, or /lib/firmware/radeon, as they are or
# compressed), with their licence (AMD's LICENSE.radeon: redistributed in
# binary form, its notice beside them; not in MyNOS's repository nor its
# packages); without them, gpud's DMA engine only (no microcode)
radfw=
for n in PALM_pfp.bin PALM_me.bin SUMO_rlc.bin SUMO_uvd.bin; do
  for f in ${RADEON_FW:+$RADEON_FW/$n} /lib/firmware/radeon/$n /lib/firmware/radeon/$n.zst /lib/firmware/radeon/$n.xz; do
    [ -f "$f" ] || continue
    case $f in
      *.zst) zstd -q -d -c < "$f" > "$w/$n" || continue ;;   # (stdin: zstd skips a link given by name)
      *.xz) xz -d -c < "$f" > "$w/$n" || continue ;;
      *) cp "$f" "$w/$n" ;;
    esac
    radfw="$radfw $n"
    break
  done
done
if [ -n "$radfw" ]; then
  lic=/usr/share/doc/linux-firmware-amd-graphics/copyright
  [ -f "$lic" ] || lic=/usr/share/doc/linux-firmware/copyright
  [ -n "${RADEON_FW:-}" ] && [ -f "$RADEON_FW/LICENSE.radeon" ] && lic=$RADEON_FW/LICENSE.radeon
  case $lic in
    *LICENSE.radeon) cp "$lic" "$w/LICENSE.radeon.txt" ;;
    *) awk '/^License: Redistributable-radeon$/{c++} c==2&&/^License:/&&!/radeon$/{exit} c==2' "$lic" \
         2>/dev/null | sed 's/^ //; s/^\.$//' > "$w/LICENSE.radeon.txt" ;;
  esac
  [ -s "$w/LICENSE.radeon.txt" ] || printf 'AMD radeon firmware: see LICENSE.radeon in linux-firmware.\n' > "$w/LICENSE.radeon.txt"
else
  echo "make-usb-pc.sh: no radeon/PALM_pfp.bin here (linux-firmware): gpud without a Radeon's command processor" >&2
fi
# the round's H.264 clips for the UVD (ROUND=1; UVD_CLIPS, a folder of
# tests/hwround/uvd-clips.sh's, made where ffmpeg has libx264): in
# /home/user/uvd, with mediatool (MEDIATOOL_CHECK: the UVD against
# openh264), the x86-64's and the i386's
uvdclips=
if [ -n "$round" ] && [ -d "${UVD_CLIPS:-tmp/uvd-clips}" ] && ls "${UVD_CLIPS:-tmp/uvd-clips}"/*.mp4 >/dev/null 2>&1; then
  uvdclips=${UVD_CLIPS:-tmp/uvd-clips}
  case $uvdclips in /*|../*) echo "make-usb-pc.sh: UVD_CLIPS must be inside the repository" >&2; exit 1 ;; esac
fi
# GRUB's own configuration, built into BOOTX64.EFI: the partition with
# MyNOS, then its grub.cfg (which can be edited on the stick). Under UEFI
# GRUB's root is the partition it was loaded from (its prefix names no
# device: grub-mkimage's -p /boot/grub; a standalone image's $cmdpath is
# empty), the search's first, its hint: a machine with two MyNOS disks
# (this stick and its own disk, where the imager installed MyNOS on a GPT:
# mynos-85gq) starts the one its firmware started; else, and under a
# BIOS, the first partition with MyNOS's kernel. (Not test -f: GRUB 2.12's
# says no to the kernel on a GPT's FAT partition that ls lists, 12-29)
cat > "$w/embedded.cfg" <<'CFG'
insmod part_msdos
insmod part_gpt
insmod fat
search --no-floppy --set=root --hint="$root" --file /boot/mynos/kernel.elf
set prefix=($root)/boot/grub
configfile /boot/grub/grub.cfg
CFG
# a module's command line is its argv, after the file's name: argv[0]
# the program's name, as with QEMU's -initrd (tools/make-iso.sh)
# the modes each entry asks for, set after its multiboot line: GRUB's
# Multiboot loaders put the kernel header's video request in gfxpayload as
# they load it (the i386's 1024x600x32: none on the N510's BIOS, then
# 'auto', 640x480 there; x86-64's 'any': 800x600 on the Y11 booted the
# BIOS's way), so a gfxpayload set before was lost (12-10)
modes64=1920x1080x32,1366x768x32,1280x800x32,1280x720x32,1024x768x32,800x600x32,auto
cat > "$w/grub.cfg" <<CFG
set timeout=3
set default=0
insmod all_video
# the volume GRUB started from, for MyNOS: disk= on init's line (ocamlrun's
# module), so that fatfs takes the same disk for /mnt/disk0 when there are
# two (a stick, a disk with MyNOS installed: mynos-85gq). Its serial is the
# FAT volume's, new at each copy the imager makes
probe --set=mynos_disk --fs-uuid (\$root)
export mynos_disk
# The x86-64's screen, UEFI's (GOP) or a BIOS's (VBE): a mode of 32 bits,
# the common panels' first, set after the multiboot2 line. Not 'keep'
# under UEFI: the menu is on the firmware's text console, GRUB's video
# never set up, so it kept nothing and the kernel got no framebuffer
# (922c41ed to 12-11); nor the kernel header's 'any': GRUB picked 800x600
# on the Y11's 1920x1080 panel (its GOP gives no EDID). A processor
# without long mode (cpuid -l) starts the i386's (the fourth entry). The
# third: 800x600 with the kernel's messages, a screen any panel shows
# (the Y11 once failed to load its programs at 1920x1080, 12-11; booted
# at 1920x1080 at the next try: mynos-gx3x.12)
if [ "\$grub_platform" = pc ]; then
    if ! cpuid -l; then set default=3; fi
fi
menuentry "MyNOS $version (x86-64)" {
    multiboot2 /boot/mynos/kernel.elf
    module2 /boot/mynos/ocamlrun ocamlrun /sbin/init.byte disk=\$mynos_disk firmware=\$grub_platform $c_run
    module2 /boot/mynos/registry registry $c_reg
    module2 /boot/mynos/memrofsd memrofsd $c_mem
    module2 /boot/mynos/ramdisk.dsk ramdisk.dsk $c_rd
    set gfxpayload=$modes64
    boot
}
menuentry "MyNOS $version (x86-64), its messages on the screen" {
    multiboot2 /boot/mynos/kernel.elf verbose
    module2 /boot/mynos/ocamlrun ocamlrun /sbin/init.byte disk=\$mynos_disk firmware=\$grub_platform $c_run
    module2 /boot/mynos/registry registry $c_reg
    module2 /boot/mynos/memrofsd memrofsd $c_mem
    module2 /boot/mynos/ramdisk.dsk ramdisk.dsk $c_rd
    set gfxpayload=$modes64
    boot
}
menuentry "MyNOS $version (x86-64, 800x600, its messages on the screen)" {
    multiboot2 /boot/mynos/kernel.elf verbose
    module2 /boot/mynos/ocamlrun ocamlrun /sbin/init.byte disk=\$mynos_disk firmware=\$grub_platform $c_run
    module2 /boot/mynos/registry registry $c_reg
    module2 /boot/mynos/memrofsd memrofsd $c_mem
    module2 /boot/mynos/ramdisk.dsk ramdisk.dsk $c_rd
    set gfxpayload=800x600x32,auto
    boot
}
CFG
if [ -n "$i386" ]; then
    # an old PC's VBE modes (the N510's, NVIDIA's: 640x480, 800x600,
    # 1024x768, 1360x768 at 32 bits; its panel is 1366x768): 1360x768 first
    # (the N510's, 12-11: pitch 5440, within the 4 MB of framebuffer the
    # i386's console maps, arch/i386/fbcon.c; a 1366x768 line padded past
    # 5461 bytes would not fit), then 1024x768, a small netbook's 1024x600;
    # an entry for 1024x768 (a BIOS whose 1360x768 is padded: a black
    # screen), one for 800x600 (any panel shows it), one in VGA's text
    for e in "i386: a PC of 32 bits, with a BIOS|1360x768x32,1024x768x32,1024x600x32,800x600x32,auto" \
             "i386, 1024x768|1024x768x32,800x600x32,auto" \
             "i386, 800x600|800x600x32,auto" \
             "i386, VGA's text only: no graphical session|text"; do
        cat >> "$w/grub.cfg" <<CFG
menuentry "MyNOS $version (${e%%|*})" {
    # an Intel 9xx's video BIOS lists no mode of a netbook's panel (the
    # Aspire One's 945GSE: 800x600 at most for a 1024x600 panel): GRUB's
    # 915resolution writes 1024x600 at 32 bits into its unused mode 5c,
    # as Linux's users did. Only where the graphics are a 945GSE's
    # (8086:27ae) or a 945GM's (8086:27a2): on another chipset it stops
    # the boot (QEMU's, 12-21), so setpci asks first
    unset gfx945
    insmod setpci
    setpci -d 8086:27ae -v gfx945 0.w
    if [ -z "\$gfx945" ]; then setpci -d 8086:27a2 -v gfx945 0.w; fi
    if [ -n "\$gfx945" ]; then
        insmod 915resolution
        915resolution -q 5c 1024 600 32
    fi
    multiboot /boot/mynos/i386/kernel.elf
    module /boot/mynos/i386/ocamlrun ocamlrun /sbin/init.byte disk=\$mynos_disk firmware=\$grub_platform $c_run32
    module /boot/mynos/i386/registry registry $c_reg32
    module /boot/mynos/i386/memrofsd memrofsd $c_mem32
    module /boot/mynos/i386/ramdisk.dsk ramdisk.dsk $c_rd32
    set gfxpayload=${e#*|}
    boot
}
CFG
    done
fi
firstuser=${FIRSTUSER:-ask}; [ -z "${round:-}" ] || firstuser=${FIRSTUSER:-user}
serial=$(od -An -N4 -tx4 /dev/urandom | tr -d ' ')
tools/in-container.sh dev-x86_64 sh -euc "
  # UEFI's GRUB: its modules in it (the others in boot/grub/x86_64-efi,
  # loaded by name), the prefix without a device: the partition it came from
  # (--disable-shim-lock: with Secure Boot on and the loader enrolled as
  # trusted, GRUB 2.12 asked for shim to check the kernel: 'shim_lock
  # protocol not found'; there is no shim, mynos-emck)
  grub-mkimage -O x86_64-efi -o $w/BOOTX64.EFI -c $w/embedded.cfg -p /boot/grub --disable-shim-lock \
    part_msdos part_gpt fat multiboot2 normal search search_fs_file search_fs_uuid configfile \
    efi_gop efi_uga all_video test cpuid probe echo sleep
  # a BIOS's GRUB: its core (the modules it needs in it, the same
  # embedded configuration) for the gap before the partition
  grub-mkimage -O i386-pc -o $w/core.img -c $w/embedded.cfg -p '(hd0,msdos1)/boot/grub' \
    biosdisk part_msdos part_gpt fat multiboot multiboot2 normal search search_fs_file configfile \
    cpuid test all_video probe
  rm -f $out
  truncate -s ${size}M $out
  # the MBR: GRUB's boot.img (it loads the core from sector 1: what
  # grub-bios-setup does), one partition, FAT32 (0x0C, active), from 1 MB
  # to the end; the core in sectors 1 to 2047
  python3 - $out $size $w/core.img /usr/lib/grub/i386-pc/boot.img <<'PY'
import struct, sys
path, size, core, boot = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
start, count = 2048, size * 2048 - 2048
c = open(core, 'rb').read()
if len(c) > 2047 * 512: sys.exit('make-usb-pc.sh: GRUB core.img too big for the gap: %d' % len(c))
b = bytearray(open(boot, 'rb').read()[:440])
b[0x5C:0x64] = struct.pack('<Q', 1)      # the core's first sector
b[0x64] = 0xFF                           # the drive: the BIOS's (DL)
b[0x66:0x68] = b'\x90\x90'               # a hard disk's (a stick's): no floppy check
first = struct.unpack('<QHH', c[0x1F4:0x200])
if first[0] != 2: sys.exit('make-usb-pc.sh: core.img blocklist starts at %d, not 2' % first[0])
entry = struct.pack('<B3sB3sII', 0x80, b'\xfe\xff\xff', 0x0C, b'\xfe\xff\xff', start, count)
with open(path, 'r+b') as f:
    f.write(bytes(b))
    f.seek(446); f.write(entry + bytes(48) + b'\x55\xaa')
    f.seek(512); f.write(c)
PY
  img=$out@@1M
  # (a serial of its own: mformat's is the same for volumes made alike,
  # and GRUB's disk= tells MyNOS's disks by it)
  mformat -i \$img -F -T $(( size * 2048 - 2048 )) -v MYNOS -N $serial ::
  mmd -i \$img ::/EFI ::/EFI/BOOT ::/boot ::/boot/grub ::/boot/mynos
  # MyNOS's folders (tools/disk-folders.sh's: mynos-ewyy.2); hwinfo writes
  # its machine's description only into /var/hwinfo
  for d in etc etc/secrets home home/user var var/log var/trace var/cache var/hwinfo local local/bin local/pkg; do
    mmd -i \$img ::/\$d
  done
  # the first user's name: FIRSTUSER=NAME, else asked at the first start (not
  # where a round of tests starts by itself)
  echo '$firstuser' > $w/firstuser
  mcopy -i \$img $w/firstuser ::/etc/firstuser
  mcopy -i \$img $w/BOOTX64.EFI ::/EFI/BOOT/BOOTX64.EFI
  mcopy -i \$img $w/grub.cfg ::/boot/grub/grub.cfg
  # a BIOS's GRUB, its other modules (its core has only what booting
  # needs): its command line loads them by name (videoinfo, to see the
  # VBE modes a BIOS offers: the N510's)
  mmd -i \$img ::/boot/grub/i386-pc ::/boot/grub/x86_64-efi
  mcopy -i \$img /usr/lib/grub/i386-pc/*.mod /usr/lib/grub/i386-pc/*.lst ::/boot/grub/i386-pc/
  mcopy -i \$img /usr/lib/grub/x86_64-efi/*.mod /usr/lib/grub/x86_64-efi/*.lst ::/boot/grub/x86_64-efi/
  mcopy -i \$img $kernel ::/boot/mynos/kernel.elf
  mcopy -i \$img $t/system/ocamlrun $t/services/registry/registry \
    $t/services/fs/memrofs/memrofsd $t/system/ramdisk.dsk ::/boot/mynos/
  if [ -n '$i386' ]; then
    mmd -i \$img ::/boot/mynos/i386
    mcopy -i \$img mynos-core/kernel/kernel.elf ::/boot/mynos/i386/kernel.elf
    mcopy -i \$img ${ocamlrun32:-none} ::/boot/mynos/i386/ocamlrun
    mcopy -i \$img services/registry/registry services/fs/memrofs/memrofsd \
      system/ramdisk.dsk ::/boot/mynos/i386/
  fi
  printf 'MyNOS %s for a PC (x86-64, UEFI or a BIOS; i386 for a BIOS PC of 32 bits). This partition is the MyNOS disk too, /mnt/disk0 (etc is /etc, home /home, var /var, local /usr/local).\r\n' '$version' > $w/README.TXT
  mcopy -i \$img $w/README.TXT ::/README.TXT
  if [ -n '$round' ]; then
    mcopy -i \$img $w/round/autostart ::/etc/autostart
    mmd -i \$img ::/home/user/round ::/home/user/viewer ::/etc/drivers
    mcopy -i \$img tests/hwround/hwround.byte ::/home/user/round/vncd.byte
    mcopy -i \$img tests/viewer/viewer.byte ::/home/user/viewer/vncd.byte
    mcopy -i \$img tests/hwround/long2.html ::/home/user/
    # (the camera's check: camwatch, the x86-64's, if built)
    [ -f $t/tests/camera/camwatch ] && mcopy -i \$img $t/tests/camera/camwatch ::/home/user/camwatch
    # (for a Linux on the same machine, from the stick's root: the UVD's
    # registers there, read only; tests/hwround/uvd-linux-dump.sh)
    mcopy -i \$img tests/hwround/uvd-linux-dump.sh ::/uvd-linux-dump.sh
    if [ -n '$uvdclips' ]; then
      mmd -i \$img ::/home/user/uvd
      mcopy -i \$img $uvdclips/*.mp4 ::/home/user/uvd/
      for s in $uvdclips/*.sum; do [ -f \$s ] && mcopy -i \$img \$s ::/home/user/uvd/; done
      [ -f $t/services/media/obj/mediatool ] && mcopy -i \$img $t/services/media/obj/mediatool ::/home/user/uvd/mediatool
      [ -n '$i386' ] && [ -f services/media/obj/mediatool ] && mcopy -i \$img services/media/obj/mediatool ::/home/user/uvd/mediatool-i386
    fi
    for s in ${ROUND_SWITCHES:-}; do      # (round...: the round's own; the others the drivers')
      case \$s in round*) to=home/user ;; *) to=etc/drivers ;; esac
      mcopy -i \$img $w/round/\$s ::/\$to/\$s
    done
  fi
  if [ -n '$pkgs_ready' ]; then
    mcopy -s -o -i \$img $w/pkgs/pkg $w/pkgs/bin ::/local/
  fi
  if [ -n '$iwlfw$ralfw$brcmfw' ]; then
    mmd -i \$img ::/local/firmware ::/local/firmware/wifi
  fi
  if [ -n '$iwlfw' ]; then
    mcopy -i \$img $w/iwlwifi-7265D-29.ucode $w/LICENCE.iwlwifi.txt ::/local/firmware/wifi/
  fi
  for n in $ralfw; do mcopy -i \$img $w/\$n ::/local/firmware/wifi/; done
  if [ -n '$ralfw' ]; then
    mcopy -i \$img $w/LICENCE.ralink-firmware.txt ::/local/firmware/wifi/
  fi
  for n in $brcmfw; do mcopy -i \$img $w/\$n ::/local/firmware/wifi/; done
  if [ -n '$brcmfw' ]; then
    mcopy -i \$img $w/LICENCE.broadcom_bcm43xx.txt ::/local/firmware/wifi/
  fi
  if [ -n '$radfw' ]; then
    [ -n '$iwlfw$ralfw$brcmfw' ] || mmd -i \$img ::/local/firmware
    mmd -i \$img ::/local/firmware/radeon
    for n in $radfw; do mcopy -i \$img $w/\$n ::/local/firmware/radeon/; done
    mcopy -i \$img $w/LICENSE.radeon.txt ::/local/firmware/radeon/
  fi
"
if [ -n "${EXT2:-}" ]; then
    mv "$out" "$out.fat"
    tools/ext2-disk.py card "$out.fat" "$out" || { rm -f "$out.fat"; exit 1; }
    rm -f "$out.fat"
fi
rm -rf "$w"
echo "make-usb-pc.sh: $out (${size} MB): dd if=$out of=/dev/sdX bs=4M conv=fsync"
