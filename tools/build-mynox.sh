#!/bin/sh
# Build MyNOX's image (systems/mynox, mynos-7wqy.2): BusyBox
# (ports/busybox/build.sh: fetched once, its hash checked; linked again
# with the tree's libmynos), then
# the RAM disk, in the architecture's tree (tools/build-x86_64.sh,
# build-aarch64.sh or build-all.sh must have run: the kernel, init and the
# services are MyNOS's).
#
# Usage: tools/build-mynox.sh [ARCH]     (x86_64, the default; i386; aarch64)
# Then:  ARCH=... tools/run-mynox.sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
arch=${1:-x86_64}
case $arch in
    x86_64)  tree=build/x86_64/tree  build=tools/build-x86_64.sh ;;
    aarch64) tree=build/aarch64/tree build=tools/build-aarch64.sh ;;
    i386)    tree=.                  build=tools/build-all.sh ;;
    *) echo "build-mynox.sh: x86_64, i386 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/system/ramdisk.dsk ] || { echo "build-mynox.sh: $build first" >&2; exit 1; }
# (linked again each time: with the libmynos just built; its sources are
# fetched once)
ports/busybox/build.sh $arch > /dev/null
# (BusyBox into the tree, where its container sees it)
if [ $tree != . ]; then
    mkdir -p $tree/build/busybox-$arch
    cp build/busybox-$arch/busybox build/busybox-$arch/busybox.links $tree/build/busybox-$arch/
fi
# (MyNOX 1's tools, those built: ports/tcc, ports/make, ports/curl, ports/git,
# and MyNOX 2's X session, ports/mynox-x, each its
# build/NAME-ARCH/root; together into the tree, where its RAM disk takes them)
# (each linked with libmynos, static: built again when the tree's libmynos
# is newer than it, so that a tool never runs a library older than the
# system's: git's https crashed in musl's time zones on super6k, linked
# with the round before's; ports/curl before ports/git, which links it;
# ports/mynox-x too, X's programs: an xterm of the week before had musl's
# setuid, refused once MyNOX had users)
# (first the X server, which ports/mynox-x copies: built again when the
# library or its own recipe is newer, not only when it is not there; then
# ports/mynox-x when the server is newer than its copy, or its own recipe is,
# mynos-7wqy.60)
x=build/xserver-$arch/stage/bin/Xmynos
if [ -d build/mynox-x-$arch/root ] && [ -f $x ] &&
   [ -n "$(find $tree/mynos-lib/lib/libmynos.a ports/xserver -type f -newer $x | head -1)" ]; then
    ports/xserver/build.sh $arch > build/xserver-$arch.rebuild.log 2>&1 ||
        { echo "build-mynox.sh: ports/xserver/build.sh failed (build/xserver-$arch.rebuild.log)" >&2; exit 1; }
    touch $x
fi
for t in tcc make curl git mynox-x; do
    if [ -d build/$t-$arch/root ] &&
       { [ $tree/mynos-lib/lib/libmynos.a -nt build/$t-$arch/root ] ||
         { [ $t = mynox-x ] && { [ $x -nt build/$t-$arch/root ] ||
             [ -n "$(find ports/mynox-x -type f -newer build/$t-$arch/root | head -1)" ]; }; }; }; then
        ports/$t/build.sh $arch > build/$t-$arch.rebuild.log 2>&1 ||
            { echo "build-mynox.sh: ports/$t/build.sh failed (build/$t-$arch.rebuild.log)" >&2; exit 1; }
        touch build/$t-$arch/root
    fi
done
rm -rf $tree/build/mynox-tools; mkdir -p $tree/build/mynox-tools
for t in tcc make curl git mynox-x; do
    [ -d build/$t-$arch/root ] && cp -a build/$t-$arch/root/. $tree/build/mynox-tools/
done
# (the C library tcc links with: the tree's libmynos and its headers, as
# they are now, not as they were when tcc was built)
if [ -f $tree/build/mynox-tools/usr/lib/libmynos.a ]; then
    cp $tree/mynos-lib/lib/libmynos.a $tree/build/mynox-tools/usr/lib/
    cp -r $tree/mynos-lib/include/. $tree/build/mynox-tools/usr/include/
fi
rm -f $tree/systems/mynox/ramdisk.dsk      # (its tools may have changed)
m="make -s -C systems/mynox BUSYBOX=/mynos/build/busybox-$arch"
case $arch in
    x86_64)  tools/build-x86_64.sh "$m" ;;
    aarch64) tools/build-aarch64.sh "export STRIP=aarch64-linux-gnu-strip; $m" ;;
    i386)    tools/in-container.sh dev sh -euc "$m" ;;
esac
echo "build-mynox.sh: $tree/systems/mynox/ramdisk.dsk"
