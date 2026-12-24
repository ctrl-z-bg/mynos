#!/bin/sh
# Build MyNOX's image (systems/mynox, mynos-7wqy.2): BusyBox
# (ports/busybox/build.sh: fetched once, its hash checked; linked again
# with the tree's libmynos), then
# the RAM disk, in the tree of tools/build-x86_64.sh (which must have run:
# the kernel, init and the services are MyNOS's).
#
# Usage: tools/build-mynox.sh          (x86-64 only, for now)
# Then:  tools/run-mynox.sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
arch=x86_64
tree=build/$arch/tree
[ -f $tree/system/ramdisk.dsk ] || { echo "build-mynox.sh: tools/build-x86_64.sh first" >&2; exit 1; }
# (linked again each time: with the libmynos just built; its sources are
# fetched once)
ports/busybox/build.sh $arch > /dev/null
# (BusyBox into the tree, where its container sees it)
mkdir -p $tree/build/busybox-$arch
cp build/busybox-$arch/busybox build/busybox-$arch/busybox.links $tree/build/busybox-$arch/
tools/build-x86_64.sh "make -s -C systems/mynox BUSYBOX=/mynos/build/busybox-$arch"
echo "build-mynox.sh: $tree/systems/mynox/ramdisk.dsk"
