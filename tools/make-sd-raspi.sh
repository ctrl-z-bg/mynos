#!/bin/sh
# An SD card image of MyNOS for a Raspberry Pi 3, Zero 2 W, 4, 400, 5 or 500
# (btq.7.4, btq.8, doc/decisions/aarch64.md, choice 11): one kernel8.img,
# which finds out which Pi it is on. One FAT32 partition (an MBR: the
# Pi's boot ROM wants one), which is also MyNOS's disk, /mnt/disk0 (sdhcid, fatfs):
#   - the Pi's firmware: bootcode.bin, start.elf, fixup.dat (the Pi 3's
#     and Zero 2 W's), start4.elf, fixup4.dat (the Pi 4's and 400's, whose
#     boot loader is in their EEPROM; a Pi 5's and 500's firmware is
#     all there), the device trees of the Pi 3 B, 3 B+, Zero 2 W, 4 B,
#     400, 5 B (its C1 and D0 chips) and 500 (mynos-lm9z), the disable-bt overlay
#     (the PL011 on GPIO 14 and 15, Bluetooth off), from
#     github.com/raspberrypi/firmware at FW_TAG, checked against the
#     sums below, kept in build/raspi-firmware/FW_TAG;
#   - config.txt: 64 bits, kernel8.img, the modules' archive (mynos.mod,
#     tools/mkmodules.py: the modules run-demo.sh gives) at 64 MB, where
#     the kernel looks, the UART on;
#   - kernel8.img (tools/build-aarch64.sh), README.TXT;
#   - the folders of MyNOS's disk (tools/disk-folders.sh: etc, home,
#     var, local; mynos-ewyy.2);
#   - local/firmware/wifi/ (/usr/local/firmware/wifi): the Pi 400's Wi-Fi chip's (CYW43456) firmware, its CLM and
#     its board's NVRAM, for wifid (btq.9), the Pi 4 B's, 5's and
#     500's (CYW43455: the files their raspberrypi,* names link to, the
#     "standard" firmware), and the Zero 2 W's (CYW43436, the same three;
#     CYW43436s, no CLM: mynos-b66o.4), from github.com/RPi-Distro/
#     firmware-nonfree at WIFI_COMMIT, checked against the sums below,
#     kept in build/raspi-firmware/wifi-WIFI_COMMIT. Synaptics's licence
#     (that repository's debian/copyright, "Synaptics"): reproduced and
#     distributed in object code only, for use with its chips: on this
#     card, for the Pi's own chip; never in MyNOS's repository.
# FIRSTUSER=NAME: the first user's name (small letters, digits); without it the
#   card asks for it, and for a password, on its screen at the first start
#   ("user": never asks). A card already in use is not asked.
# Never the developer's system/disk.img (it holds llm.env): the card's
# MyNOS folders start empty but for these files.
#
# EXT2=1: a card of two partitions (doc/decisions/ext2-system-disk.md): the
#   Pi's files on a small FAT one, BOOT (/boot in MyNOS); MyNOS's own disk
#   ext2, MYNOS: names, modes and links as Unix has them, and no file lost
#   in a power cut. Linux reads and writes it; Windows and macOS do not: there
#   wifi.env goes on BOOT, and MyNOS takes it in at the first start. Needs
#   e2fsprogs. A card already in use, made into one of these:
#   tools/ext2-disk.py card.
#
# Usage: [SIZE_MB=N] [EXT2=1] [VERBOSE=1] [TOOLCHAIN=0] [PKGS="name..."] tools/make-sd-raspi.sh [OUT]
# PKGS: packages installed on the card already, as pkg install would (an
#   OUT directory too: each replaced by this build's)
#   (/usr/local/pkg/NAME with its "installed" record, its programs in /usr/local/bin),
#   from the tree's build (tmp/packages: tools/build-aarch64.sh), those
#   not published yet too (Ariadne); bytecode packages with programs,
#   commands and services (/usr/local/pkg/services/NAME.rc, as pkg writes
#   it: PKGS=nettools, then "on sshd" in /etc/services, gives a card sshd
#   from its first boot); not native ones, nor those that provide a
#   service or have scripts or settings (pkg install them on the Pi).
# OCaml's native compiler for MyNOS goes in /usr/local/ocaml (about 35 MB:
# pkg optimize, the Packages window's Optimize), built or brought up to
# date first by tools/build-toolchain-mynos.sh (15 minutes and two
# downloads the first time, seconds after); TOOLCHAIN=0 leaves it out.
#   (VERBOSE: the kernel's and the services' messages stay on the screen
#   after boot, for a board without its serial port wired)
#   (default tmp/mynos-raspi.img, 2048 MB: a card of 2 GB or more)
#   then, e.g.: dd if=tmp/mynos-raspi.img of=/dev/sdX bs=4M conv=fsync
# Or OUT a directory: a card made so once, its partition mounted (the
# desktop mounts it at /run/media/$USER/MYNOS): only what changed is
# copied there (kernel8.img, mynos.mod, config.txt; the firmware if
# missing), in seconds, and MyNOS's other files are kept. Of an EXT2=1
# card OUT is BOOT; its other partition, MYNOS, mounted beside it, gets the
# rest (without it, only BOOT's files are brought up to date).
# The console: the screen (HDMI), and the UART (GPIO 14 TX, 15 RX,
# 115200 8N1, 3.3 V). The keyboard: the UART's terminal; on a Pi 4 or 400
# also a USB keyboard and mouse (usbd, behind the kernel's PCIe: btq.8.1-3,
# .8.5), the 400's own keyboard too. A Pi 3's USB (DWC2) is not driven.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tree=$root/build/aarch64/tree
[ -z "${EXT2:-}" ] || "$root/tools/ext2-disk.py" check        # (now, not after all the work)
out=${1:-$root/tmp/mynos-raspi.img}
FW_TAG=1.20260915
fw=$root/build/raspi-firmware/$FW_TAG
WIFI_COMMIT=b1833f18a816cf8fd73ca86e27f9eecea11bf991
wifi=$root/build/raspi-firmware/wifi-$WIFI_COMMIT
wifi_files="brcmfmac43456-sdio.bin brcmfmac43456-sdio.txt brcmfmac43456-sdio.clm_blob
brcmfmac43455-sdio.bin brcmfmac43455-sdio.txt brcmfmac43455-sdio.clm_blob
brcmfmac43436-sdio.bin brcmfmac43436-sdio.txt brcmfmac43436-sdio.clm_blob
brcmfmac43436s-sdio.bin brcmfmac43436s-sdio.txt"
# a file's place in that repository (debian/added-firmware/)
wifi_src() {
    case $1 in
    brcmfmac43455-sdio.bin) echo cypress/cyfmac43455-sdio-standard.bin ;;
    brcmfmac43455-sdio.clm_blob) echo cypress/cyfmac43455-sdio.clm_blob ;;
    *) echo "brcm/$1" ;;
    esac
}
files="bootcode.bin start.elf fixup.dat bcm2710-rpi-3-b.dtb bcm2710-rpi-3-b-plus.dtb
bcm2710-rpi-zero-2-w.dtb start4.elf fixup4.dat bcm2711-rpi-4-b.dtb bcm2711-rpi-400.dtb
bcm2712-rpi-5-b.dtb bcm2712d0-rpi-5-b.dtb bcm2712-rpi-500.dtb overlays/disable-bt.dtbo"

toolchain=$root/build/toolchain-aarch64/stage/ocaml
[ "${TOOLCHAIN:-1}" = 0 ] && toolchain=
if [ -n "$toolchain" ]; then
    "$root/tools/build-toolchain-mynos.sh" >&2 ||
        { echo "make-sd-raspi.sh: the native compiler did not build (TOOLCHAIN=0: a card without it)" >&2; exit 1; }
fi
for f in build/aarch64/kernel8.img system/ramdisk.dsk services/registry/registry \
         services/fs/memrofs/memrofsd; do
    [ -f "$tree/$f" ] || { echo "make-sd-raspi.sh: no $tree/$f: tools/build-aarch64.sh first" >&2; exit 1; }
done

# the firmware, downloaded once, checked every time
mkdir -p "$fw/overlays"
for f in $files; do
    [ -s "$fw/$f" ] && continue
    echo "make-sd-raspi.sh: downloading $f ($FW_TAG)" >&2
    curl -fsSL -o "$fw/$f.part" "https://raw.githubusercontent.com/raspberrypi/firmware/$FW_TAG/boot/$f"
    mv "$fw/$f.part" "$fw/$f"
done
(cd "$fw" && sha256sum -c --quiet) <<'SUMS'
4245ec23b58158dc3e55f3e065eb4ecc0c0705d76c8db506e9f824941feee32e  bootcode.bin
32f990801e7765bae6fe5cb940ba5eeff02dd0dac8dc5474db5b3fd345281790  start.elf
7853f2b51e4489f8b3ce6f9c52fd0afdda38c7383961524e0883d34afcb4827b  fixup.dat
cd922193672e391b6194d6d94e34ffab6fc154205375fcfb362cad191f7f8aae  bcm2710-rpi-3-b.dtb
d41256bdc25b09dbba0bcdb27592560561d39752ebb09c64e82a449e3271807d  bcm2710-rpi-3-b-plus.dtb
ce3ca3176658cddfad2ef6414d858bad61ce5242382eb0755248ea0edfcb0783  bcm2710-rpi-zero-2-w.dtb
560ead37044d849325755d3684ac1f74654b3ce6450604a42df6dd832cda9ede  start4.elf
d181d5055daebac22513d6904fa9ce21d1e99b852cc391af095ade6f0b45c400  fixup4.dat
75761b73c284e26623e4d1624bff13e67bce2ae620880efd81d6571a3739fcfb  bcm2711-rpi-4-b.dtb
d750046f964db97ded3bffccafcc30f96336da7cf9f2e8b6575aef45c73ee3d2  bcm2711-rpi-400.dtb
a5165cb562035f479ea9f5a81cedf7b6596ea32a0598608c4dc3b77ada909c60  bcm2712-rpi-5-b.dtb
4082ebf6aa3203728e6d58449a8162550d06f76b994f590605aaa8638128c6a1  bcm2712d0-rpi-5-b.dtb
5ee6eb2741d8a96aeddb868b979dacce2819bb47b7d49e2b27b3e65b8827d4a0  bcm2712-rpi-500.dtb
ea69d22dedc607fee75eec57d8a4cc0f0eab93cd75393e61a64c49fbac912d02  overlays/disable-bt.dtbo
SUMS
mkdir -p "$wifi"
for f in $wifi_files; do
    [ -s "$wifi/$f" ] && continue
    echo "make-sd-raspi.sh: downloading $f (RPi-Distro firmware-nonfree)" >&2
    curl -fsSL -o "$wifi/$f.part" \
        "https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/$WIFI_COMMIT/debian/added-firmware/$(wifi_src "$f")"
    mv "$wifi/$f.part" "$wifi/$f"
done
(cd "$wifi" && sha256sum -c --quiet) <<'SUMS'
dc4429f13b59f8c271e940c28b2a197455a8e02270fcc7a2f9036aa1e4c739fb  brcmfmac43456-sdio.bin
44e0bb322dc1f39a4b0a89f30ffdd28bc93f7d7aaf534d06d229fe56f6198194  brcmfmac43456-sdio.txt
2dbd7d22fc9af0eb560ceab45b19646d211bc7b34a1dd00c6bfac5dd6ba25e8a  brcmfmac43456-sdio.clm_blob
eaff8d2b6d2501bb5c477ba343900c7487af915898eac13bc91b33b1285dadce  brcmfmac43455-sdio.bin
ca709be81a78bdb6932936374f39943acbd7af07fae6151011127599a3ce9e3d  brcmfmac43455-sdio.txt
9823842cae9fb9a5dd1e5fb31f595516ec7deee341354bef30bb3026eee29cc1  brcmfmac43455-sdio.clm_blob
1e939eda94c125d164091b4dbd559f26101bc5640cc3af382feb9a8aaec5945e  brcmfmac43436-sdio.bin
4cda90facd8844cff60d80b34b24ecbae76adb9a62508a109461b8bf42b478d1  brcmfmac43436-sdio.txt
fce7cbb62ffa6a5a65ca97b13f6fbf28d06c02d986c2072d65bf72164755fc34  brcmfmac43436-sdio.clm_blob
68b9bcc9855d91733cd44c21de4cb507c91b0d32d838c0696def5eb96c99e2de  brcmfmac43436s-sdio.bin
37a8b85a5a9742761101b764a07bc4d0c8b09f2e180eaea3b503a834277ad595  brcmfmac43436s-sdio.txt
SUMS

# (the work in the repository's tmp/: the build container sees it)
mkdir -p "$root/tmp"
w=$(mktemp -d "$root/tmp/sd-XXXXXX")
trap 'rm -rf "$w"' EXIT
# the modules' archive, as run-qemu.sh makes it for run-demo.sh's modules
(cd "$tree" && python3 tools/mkmodules.py ${VERBOSE:+-c verbose} "$w/mynos.mod" "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk)
cat > "$w/config.txt" <<'CFG'
# MyNOS on a Raspberry Pi 3, Zero 2 W, 4, 400, 5 or 500 (tools/make-sd-raspi.sh)
arm_64bit=1
kernel=kernel8.img
# the modules' archive where the kernel looks for it: 64 MB
initramfs mynos.mod 0x04000000
# the PL011 on GPIO 14 and 15 (Bluetooth off): MyNOS's console
enable_uart=1
dtoverlay=disable-bt
gpu_mem=64
disable_overscan=1
hdmi_force_hotplug=1
[pi5]
# the PCIe to the RP1 (its USB: the keyboard) left up by the firmware for
# MyNOS (mynos-lm9z.3)
pciex4_reset=0
# its own screen 32 bits a pixel (its default 16, RGB565's banding):
# MyNOS cannot change it once booted, and draws on it as the firmware
# leaves it; ARGB, MyNOS's pixels opaque, the alpha also ignored
# (mynos-lm9z.15)
framebuffer_depth=32
framebuffer_ignore_alpha=1
[all]
CFG
printf 'This is the MyNOS disk of a Raspberry Pi: a FAT32 partition, mounted at /mnt/disk0 (etc is /etc, home /home, var /var, local /usr/local).\nThe Pi boots from its files: leave them.\n' > "$w/README.TXT"

# a card already made, mounted: its files brought up to date
# PKGS: their files made ready in $w/pkgs (pkg/NAME/..., bin/...)
pkgs_ready=
if [ -n "${PKGS:-}" ]; then
    rm -rf "$w/pkgs"; mkdir -p "$w/pkgs"
    python3 - "$tree/tmp/packages" "$w/pkgs" $PKGS <<'PY' || exit 1
import json, os, sys, tarfile
src, out, names = sys.argv[1], sys.argv[2], sys.argv[3:]
index = {e["name"]: e for e in json.load(open(os.path.join(src, "index.json")))["packages"]}
for n in names:
    e = index.get(n)
    if not e:
        sys.exit("make-sd-raspi.sh: PKGS: %s is not in %s/index.json" % (n, src))
    d = os.path.join(out, "pkg", n)
    os.makedirs(d)
    with tarfile.open(os.path.join(src, e["archive"])) as t:
        t.extractall(d, filter="data")
    m = json.load(open(os.path.join(d, "package.json")))
    if m.get("native") or m.get("provides") or m.get("scripts") or m.get("config"):
        sys.exit("make-sd-raspi.sh: PKGS: %s is native, or provides a service, or has scripts "
                 "or settings: pkg install it on the Pi" % n)
    for dep in m.get("depends", []):
        if dep not in names:
            sys.exit("make-sd-raspi.sh: PKGS: %s needs %s: name it too" % (n, dep))
    os.makedirs(os.path.join(out, "bin"), exist_ok=True)
    progs = [p["program"] for p in m.get("programs", [])]
    for p in progs:
        with open(os.path.join(d, p), "rb") as f, open(os.path.join(out, "bin", p), "wb") as g:
            g.write(f.read())
    line = "/usr/local/bin/" + progs[0] if progs else None
    for c in m.get("commands", []):
        if line:
            open(os.path.join(out, "bin", c), "w").write("#!%s\n" % line)
    # its services, for init, as pkg writes them (pkg.ml, write_services):
    # /usr/local/pkg/services/NAME.rc, the manual ones off at boot unless
    # /etc/services turns them on (service on NAME)
    def command(l):
        w = l.split()
        if not w or w[0].startswith("/") or ".." in w[0].split("/") or not os.path.isfile(os.path.join(d, w[0])):
            sys.exit("make-sd-raspi.sh: PKGS: %s: a service not in the package: %s" % (n, l))
        return " ".join(["/usr/local/pkg/%s/%s" % (n, w[0])] + w[1:])
    rc = ["start %s\n" % command(l) for l in m.get("services", [])]
    for l in m.get("manual_services", []):
        w = l.split(None, 1)
        if len(w) < 2:
            sys.exit("make-sd-raspi.sh: PKGS: %s: manual_services: NAME PROGRAM ARGS: %s" % (n, l))
        rc.append("manual -n %s %s\n" % (w[0], command(w[1])))
    if rc:
        os.makedirs(os.path.join(out, "pkg", "services"), exist_ok=True)
        open(os.path.join(out, "pkg", "services", n + ".rc"), "w").write("".join(rc))
    how = "its bytecode" if progs else "data"
    open(os.path.join(d, "installed"), "w").write("%s\n%s\n%s\n" % (e["version"], how, e["blake2b-256"]))
    print("make-sd-raspi.sh: %s %s installed on the card" % (n, e["version"]), file=sys.stderr)
PY
    pkgs_ready=yes
fi
# a MyNOS disk's folders (tools/disk-folders.sh's: mynos-ewyy.2)
disk_folders="etc etc/secrets home home/user var var/log var/trace var/cache local local/bin local/pkg"
if [ -d "$out" ]; then
    [ -f "$out/start4.elf" ] || [ -f "$out/kernel8.img" ] ||
        { echo "make-sd-raspi.sh: $out is not a MyNOS card's partition" >&2; exit 1; }
    # (an EXT2=1 card: no etc beside the kernel; MyNOS's disk is the other one)
    disk=$out
    if [ ! -d "$out/etc" ]; then
        disk=$(dirname "$out")/MYNOS
        if [ ! -d "$disk/etc" ]; then
            disk=; echo "make-sd-raspi.sh: $out is a card's BOOT and its MYNOS is not mounted beside it: only BOOT's files" >&2
        fi
    fi
    mkdir -p "$out/overlays"
    for f in $files; do [ -f "$out/$f" ] || cp "$fw/$f" "$out/$f"; done
    if [ -n "$disk" ]; then
        for d in $disk_folders local/firmware/wifi; do mkdir -p "$disk/$d"; done
        for f in $wifi_files; do
            cmp -s "$wifi/$f" "$disk/local/firmware/wifi/$f" || cp "$wifi/$f" "$disk/local/firmware/wifi/$f"
        done
    fi
    cp "$tree/build/aarch64/kernel8.img" "$out/kernel8.img"
    cp "$w/mynos.mod" "$w/config.txt" "$w/README.TXT" "$out/"
    # (PKGS: each package replaced by this build's, as pkg install would)
    if [ -n "$pkgs_ready" ] && [ -n "$disk" ]; then
        for n in $PKGS; do rm -rf "$disk/local/pkg/$n"; done
        cp -r "$w/pkgs/pkg/." "$disk/local/pkg/"
        cp "$w/pkgs/bin/"* "$disk/local/bin/"
    fi
    if [ -n "$toolchain" ] && [ -n "$disk" ]; then        # only the files that changed
        mkdir -p "$disk/local/ocaml"
        rsync -r --checksum --no-perms --no-owner --no-group "$toolchain/" "$disk/local/ocaml/"
    fi
    sync
    echo "make-sd-raspi.sh: $out updated: $(cat "$tree/VERSION")${VERBOSE:+, verbose}; unmount it before taking the card out"
    exit 0
fi

# the card: SIZE_MB (default 2048: written whole to a card, the rest of
# a larger card stays unused), an MBR with one partition (FAT32 LBA,
# 0x0C) from 1 MB to the end, formatted in place (mkfs.fat --offset; the
# image is sparse: nothing of its 2 GB copied); mtools reach it at 1 MB
size_mb=${SIZE_MB:-2048}
mt() { "$root/tools/mtools.sh" "$@" </dev/null; }
mkdir -p "$(dirname "$out")"
rm -f "$out"
python3 - "$out" "$size_mb" <<'PY'
import struct, sys
out, size_mb = sys.argv[1], int(sys.argv[2])
start, count = 2048, size_mb * 2048 - 2048
mbr = bytearray(512)
mbr[446:462] = struct.pack('<B3sB3sII', 0x00, b'\xfe\xff\xff', 0x0C, b'\xfe\xff\xff', start, count)
mbr[510:512] = b'\x55\xaa'
with open(out, 'wb') as f:
    f.write(mbr)
    f.truncate(size_mb * 1024 * 1024)
PY
mt mkfs.fat -F 32 -n MYNOS --offset 2048 "$out" $(((size_mb - 1) * 1024)) >/dev/null
img="$out@@1M"
mt mmd -i "$img" ::/overlays
# (tools/disk-folders.sh's, and the firmware's)
for d in $disk_folders local/firmware local/firmware/wifi; do mt mmd -i "$img" "::/$d"; done
for f in $wifi_files; do mt mcopy -i "$img" "$wifi/$f" "::/local/firmware/wifi/$f"; done
echo "${FIRSTUSER:-ask}" > "$w/firstuser"; mt mcopy -i "$img" "$w/firstuser" ::/etc/firstuser
for f in $files; do mt mcopy -i "$img" "$fw/$f" "::/$f"; done
mt mcopy -i "$img" "$tree/build/aarch64/kernel8.img" ::/kernel8.img
mt mcopy -i "$img" "$w/mynos.mod" "$w/config.txt" "$w/README.TXT" ::/
[ -z "$toolchain" ] || mt mcopy -s -i "$img" "$toolchain" ::/local/ocaml
[ -z "$pkgs_ready" ] || mt mcopy -s -o -i "$img" "$w/pkgs/pkg" "$w/pkgs/bin" ::/local/
if [ -n "${EXT2:-}" ]; then
    mv "$out" "$out.fat"
    "$root/tools/ext2-disk.py" card "$out.fat" "$out" || { rm -f "$out.fat"; exit 1; }
    rm -f "$out.fat"
fi
echo "make-sd-raspi.sh: $out ($(du -h --apparent-size "$out" | cut -f1)): firmware $FW_TAG, $(cat "$tree/VERSION")"
