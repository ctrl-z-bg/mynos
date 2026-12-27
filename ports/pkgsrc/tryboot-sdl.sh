#!/bin/sh
# On this machine, MyNOS itself (mynos-7wqy.41): a copy of DISK with a
# repository of pkgsrc's packages in /home/user/repo (every .tgz of PKGDIR:
# ScummVM, DOSBox-X and what they need), pkg installs scummvm and dosbox-x
# from it, both print their versions; then the graphical session, a
# Terminal from its menu, scummvm, a second Terminal, dosbox-x and a few DOS
# commands typed; three screens kept in OUT (g1-g3.png).
#
# Usage: ports/pkgsrc/tryboot-sdl.sh PKGDIR [OUT]
#   ARCH    x86_64 (the default, under KVM), i386 (KVM) or aarch64 (emulated:
#           the console part only); built first (tools/build-x86_64.sh,
#           build-all.sh, build-aarch64.sh)
#   DISK    the disk copied, made 1 GB (default: ARCH's tree's system/disk.img)
#   UNPACK  1: the packages unpacked by hand into /usr/local, not installed by
#           pkg (the default on the i386, where pkg cannot install an archive
#           over 16 MB: ScummVM's is 125, mynos-7wqy.44)
# Needs socat, mtools, python3 with PIL; /dev/kvm but on the AArch64. The disk
# with the packages stays in OUT/disk.img.
set -u
here=$(cd "$(dirname "$0")/../.." && pwd)
arch=${ARCH:-x86_64}
case $arch in
  x86_64)  T=$here/build/x86_64/tree kvm=1 unpack=${UNPACK:-} gui=1 ;;
  i386)    T=$here kvm=1 unpack=${UNPACK-1} gui=1 ;;
  aarch64) T=$here/build/aarch64/tree kvm= unpack=${UNPACK:-} gui= ;;
  *) echo "tryboot-sdl.sh: ARCH x86_64, i386 or aarch64" >&2; exit 1 ;;
esac
P=$(cd "$1" && pwd); O=${2:-$here/tmp/tryboot-sdl-$arch}
rm -rf "$O"; mkdir -p "$O/repo"; O=$(cd "$O" && pwd)
cp --sparse=always "${DISK:-$T/system/disk.img}" "$O/disk.img"
"$here/tools/grow-disk.sh" "$O/disk.img" 1024 | tail -1; rm -f "$O/disk.img.old"   # (the repository, 155 MB, and what it installs, 130 MB)
if [ -n "$unpack" ]; then
  # (the packing lists' files, links as copies: FAT has none)
  mkdir -p "$O/u" "$O/local"
  for f in "$P"/*.tgz; do tar -xzf "$f" -C "$O/u" --exclude='+*' 2>/dev/null; done
  rm -rf "$O/u/man" "$O/u/share/doc" "$O/u/include"
  cp -rL "$O/u/." "$O/local/" 2>/dev/null
  mcopy -s -o -i "$O/disk.img" "$O/local/"* ::/local/
else
  (cd "$T" && tools/pkg-build-pkgsrc.sh "$O/repo" "$P"/*.tgz) | tail -1
  cp "$O/repo/index-2.1.json" "$O/repo/index.json"
  mcopy -s -i "$O/disk.img" "$O/repo" ::/home/user/repo
fi
cd "$T"
mon() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$O/mon" >/dev/null; sleep 0.12; }
boot() {   # (QEMU's vmmouse off on the PC: the monitor's mouse_move moves the PS/2 mouse)
  : > "$O/serial.txt"
  m=; [ "$arch" = aarch64 ] || m="-machine vmport=off"
  ARCH=$arch KVM=$kvm VIRTIO=1 MEM=1024 DISK=$O/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk -- \
    $m -display none -serial null -serial "file:$O/serial.txt" \
    -monitor "unix:$O/mon,server,nowait" > "$O/qemu-$1.err" 2>&1 &
  q=$!
  i=0; while [ $i -lt 900 ] && ! grep -aq "init: started" "$O/serial.txt"; do sleep 1; i=$((i+1)); done
  if [ -n "$kvm" ]; then sleep 20; else sleep 90; fi
}
say() { tools/type-keys.py "$O/mon" "$1\\n"; i=0; while [ $i -lt ${3:-300} ] && ! grep -aq "$2" "$O/serial.txt"; do sleep 1; i=$((i+1)); done; }
# 1. installed (or unpacked), run from the console
boot pkg
[ -n "$unpack" ] || say "MYNOS_PKG_URL=/home/user/repo; pkg install scummvm dosbox-x; echo try-pkg-\$?" 'try-pkg-[0-9]' 2400
say 'scummvm --version; echo try-sv-$?' 'try-sv-[0-9]' 600
say 'dosbox-x -version; echo try-dx-$?' 'try-dx-[0-9]' 600
mon quit; wait $q 2>/dev/null
tr -d '\r' < "$O/serial.txt" | grep -a "try-\|^ScummVM\|^DOSBox-X version\|Error" | grep -v "echo try-"
cp "$O/serial.txt" "$O/serial-pkg.txt"
[ -n "$gui" ] || exit 0
# 2. in the graphical session: a Terminal is the menu's first item
boot gui
term() { mon 'mouse_move -300 -300'; mon 'mouse_move -300 -300'; mon 'mouse_move 20 10'
  mon 'mouse_button 1'; mon 'mouse_button 0'; sleep 1
  mon 'mouse_move 20 29'; mon 'mouse_button 1'; mon 'mouse_button 0'; sleep 5; }
tools/type-keys.py "$O/mon" 'gui\n'; sleep 25
mon "screendump $O/g1.ppm"
term; tools/type-keys.py "$O/mon" 'scummvm\n'; sleep 25
mon "screendump $O/g2.ppm"
term; tools/type-keys.py "$O/mon" 'dosbox-x\n'; sleep 20
for k in 1 2 3; do tools/type-keys.py "$O/mon" 'dir\n'; sleep 2; done
tools/type-keys.py "$O/mon" 'ver\n'; sleep 3
mon "screendump $O/g3.ppm"
mon quit; wait $q 2>/dev/null
for f in g1 g2 g3; do python3 -c "from PIL import Image; Image.open('$O/$f.ppm').save('$O/$f.png')"; done
echo "tryboot-sdl.sh: screens in $O (g2: ScummVM's launcher, g3: DOSBox-X after dir and ver)"
