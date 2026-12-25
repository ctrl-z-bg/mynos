#!/bin/sh
# CLAP for MyNOS's Euterpe (doc/decisions/daw.md, Plugins): claphost, the
# process each plugin runs in, built with MyNOS's dynamic toolchain
# (mynos-dynamic.mk: loader.md's dlopen). The headers are CLAP 1.2.11's
# (MIT), in include/clap. The test plugins (mynos-test.clap) are built
# too, not packaged.
#
# Usage: ports/clap/build.sh [ARCH]     (x86_64, the default; aarch64)
# Needs that architecture's MyNOS built first (its loader). What goes on
# MyNOS: build/clap-ARCH/stage/usr/local/pkg/euterpe-clap/bin/claphost.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64)  tree=build/x86_64/tree;  image=dev-x86_64;  strip=strip ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64; strip=aarch64-linux-gnu-strip ;;
    *) echo "build.sh: x86_64 or aarch64 (Euterpe is 64-bit only), not $arch" >&2; exit 2 ;;
esac
[ -f $tree/loader/out/libc.mynos.2.so ] ||
    { echo "build.sh: no $tree/loader/out/libc.mynos.2.so: build MyNOS for $arch first" >&2; exit 1; }
w=build/clap-$arch
rm -rf $w; mkdir -p $w/stage/usr/local/pkg/euterpe-clap/bin
cp -r ports/clap/. $tree/ports/clap/
tools/in-container.sh $image sh -c "cd $tree/ports/clap && make clean >/dev/null && make STRIP=$strip" > $w/make.log 2>&1 ||
    { tail -30 $w/make.log; exit 1; }
cp $tree/ports/clap/claphost $w/stage/usr/local/pkg/euterpe-clap/bin/claphost
cp $tree/ports/clap/mynos-test.clap $w/mynos-test.clap
ls -l $w/stage/usr/local/pkg/euterpe-clap/bin/
