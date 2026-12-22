#!/bin/sh
# Try QEMU (ports/qemu) in MyNOS: a clean disk of its own (never
# system/disk.img) with build/qemu-ARCH/stage in /home/user/qemu, and IMAGE
# (a CD's .iso) beside it, MyNOS in a QEMU window. In MyNOS, start the
# graphical session (gui), open a Terminal, and type:
#   cd qemu; ./qemu-system-x86_64 -L bios -m 256 -cdrom guest.iso
# Usage: ports/qemu/try.sh IMAGE [ARCH]   (x86_64, the default; aarch64);
# KVM=1 by default; MEM in MB (1024)
set -eu
image=$(realpath "${1:?usage: ports/qemu/try.sh IMAGE [ARCH]}")
cd "$(dirname "$0")/../.."
arch=${2:-x86_64}
w=build/qemu-$arch/vm s=build/qemu-$arch/stage
[ -x $s/bin/qemu-system-x86_64 ] || { echo "try.sh: build it first (ports/qemu/build.sh $arch)" >&2; exit 1; }
mkdir -p $w; rm -f $w/disk.img; cp "$image" $w/guest.iso
tools/in-container.sh dev sh -c "make -s -C system DISK=../$w/disk.img ../$w/disk.img && mmd -i $w/disk.img ::/home/user/qemu && mcopy -s -i $w/disk.img $s/bin/qemu-system-x86_64 $s/bin/qemu-img $s/bios $w/guest.iso ::/home/user/qemu/"
export ARCH=$arch KVM=${KVM-1} VIRTIO=1 NET=1 MEM=${MEM:-1024} DISK=$PWD/$w/disk.img
cd build/$arch/tree
exec tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk
