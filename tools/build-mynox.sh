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
# (MyNOX 1's tools, those built: ports/tcc, ports/make, ports/curl, ports/git, each its
# build/NAME-ARCH/root; together into the tree, where its RAM disk takes them)
rm -rf $tree/build/mynox-tools; mkdir -p $tree/build/mynox-tools
for t in tcc make curl git; do
    [ -d build/$t-$arch/root ] && cp -a build/$t-$arch/root/. $tree/build/mynox-tools/
done
# (the C library tcc links with: the tree's libmynos and its headers, as
# they are now, not as they were when tcc was built)
if [ -f $tree/build/mynox-tools/usr/lib/libmynos.a ]; then
    cp $tree/mynos-lib/lib/libmynos.a $tree/build/mynox-tools/usr/lib/
    cp -r $tree/mynos-lib/include/. $tree/build/mynox-tools/usr/include/
fi
rm -f $tree/systems/mynox/ramdisk.dsk      # (its tools may have changed)
tools/build-x86_64.sh "make -s -C systems/mynox BUSYBOX=/mynos/build/busybox-$arch"
echo "build-mynox.sh: $tree/systems/mynox/ramdisk.dsk"
