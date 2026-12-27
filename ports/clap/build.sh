#!/bin/sh
# CLAP for MyNOS's Euterpe (doc/decisions/daw.md, Plugins): claphost, the
# process each plugin runs in, built with MyNOS's dynamic toolchain
# (mynos-dynamic.mk: loader.md's dlopen). The headers are CLAP 1.2.11's
# (MIT), in include/clap. The test plugins (mynos-test.clap) are built
# too, not packaged.
#
# Usage: ports/clap/build.sh [ARCH]     (x86_64, the default; aarch64)
# Needs that architecture's MyNOS built first (its loader). What goes on
# MyNOS: claphost, built in the tree (ports/clap/claphost, which
# Euterpe's native package takes: packages/euterpe/spec, NATIVE_EXTRA);
# a copy in build/clap-ARCH.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64)  tree=build/x86_64/tree;  image=dev-x86_64;  strip=strip ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64; strip=aarch64-linux-gnu-strip ;;
    # (the i386's tree is the checkout itself: Euterpe compiled on install
    # there, its hosts in the euterpe-hosts package, mynos-dchy.34)
    i386)    tree=.;                  image=dev;          strip=strip ;;
    *) echo "build.sh: x86_64, aarch64 or i386, not $arch" >&2; exit 2 ;;
esac
tri=$arch; [ $arch = i386 ] && tri=i686            # (the musl cross compilers' names)
[ -f $tree/loader/out/libc.mynos.2.so ] ||
    { echo "build.sh: no $tree/loader/out/libc.mynos.2.so: build MyNOS for $arch first" >&2; exit 1; }
w=build/clap-$arch
rm -rf $w; mkdir -p $w
[ $tree = . ] || cp -r ports/clap/. $tree/ports/clap/
tools/in-container.sh $image sh -c "cd $tree/ports/clap && make clean >/dev/null && make STRIP=$strip" > $w/make.log 2>&1 ||
    { tail -30 $w/make.log; exit 1; }
cp $tree/ports/clap/claphost $w/claphost
cp $tree/ports/clap/mynos-test.clap $w/mynos-test.clap
# C++ plugins: built with musl's g++ (the mynos-dosbox container's cross
# compilers), libstdc++ and libgcc_s shared beside them ($ORIGIN); their
# libc.so is MyNOS's (musl's loader takes it for the libc running). The
# test one, not packaged: mynos-test-cpp.clap and the two libraries.
tools/in-container.sh dosbox sh -c "cd $w && $tri-linux-musl-g++ -O2 -fPIC -shared -I/mynos/ports/clap/include -Wall \
    -Wl,-rpath,'\$ORIGIN' -Wl,--hash-style=gnu -Wl,-z,max-page-size=4096 -o mynos-test-cpp.clap /mynos/ports/clap/plugins/mynos-test-cpp.cpp &&
  cp /opt/cross/$tri-linux-musl/lib/libstdc++.so.6 /opt/cross/$tri-linux-musl/lib/libgcc_s.so.1 . &&
  $tri-linux-musl-strip --strip-unneeded mynos-test-cpp.clap libstdc++.so.6 libgcc_s.so.1" >> $w/make.log 2>&1 ||
    { tail -20 $w/make.log; exit 1; }
ls -l $w/claphost
