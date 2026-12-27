#!/bin/sh
# VST3 for MyNOS's Euterpe (doc/decisions/daw.md, Plugins; mynos-lggz):
# vst3host, the process each VST3 plugin runs in, and the SDK's example
# plugins built for MyNOS (mda-vst3: some thirty of mda's classic effects
# and instruments; adelay), all on the VST3 SDK 3.8.1 (MIT since 3.8).
# C++, built with musl's g++ in the mynos-dosbox container, as C++ plugins
# are; vst3host links MyNOS's libc (libc.mynos.2.so, libmynos in it) and
# libstdc++/libgcc_s beside it ($ORIGIN), which the plugins then share.
#
# Usage: ports/vst3/build.sh [ARCH]     (x86_64, the default; aarch64; i386)
# Needs that architecture's MyNOS built first (its loader). What goes on
# MyNOS: vst3host with libstdc++.so.6 and libgcc_s.so.1, copied into the
# tree's ports/vst3/out (Euterpe's native package takes them from there:
# NATIVE_EXTRA); build/vst3-ARCH/mda/mda-vst3.vst3 (the mda-vst3 package,
# ports/vst3/package); build/vst3-ARCH/test/adelay.vst3 (tests).
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in x86_64|aarch64|i386) ;; *) echo "build.sh: x86_64, aarch64 or i386, not $arch" >&2; exit 2 ;; esac
tree=build/$arch/tree; [ $arch = i386 ] && tree=.       # (the i386's: the checkout; the euterpe-hosts package)
[ -f $tree/loader/out/libc.mynos.2.so ] ||
    { echo "build.sh: no $tree/loader/out/libc.mynos.2.so: build MyNOS for $arch first" >&2; exit 1; }
src=build/vst3-src/vst3sdk
want() { grep "^$1 " ports/vst3/sources | cut -d' ' -f2; }
if [ ! -f $src/.checked ]; then
    rm -rf $src; mkdir -p build/vst3-src
    git clone -q --depth 1 --branch v3.8.1_build_84 https://github.com/steinbergmedia/vst3sdk $src
    (cd $src && git submodule update -q --init --depth 1 base pluginterfaces public.sdk)
    [ "$(git -C $src rev-parse HEAD)" = "$(want vst3sdk)" ] || { echo "build.sh: vst3sdk not at its commit" >&2; exit 1; }
    for d in base pluginterfaces public.sdk; do
        [ "$(git -C $src/$d rev-parse HEAD)" = "$(want $d)" ] || { echo "build.sh: $d not at its commit" >&2; exit 1; }
    done
    : > $src/.checked
fi
rm -rf build/vst3-$arch/mda build/vst3-$arch/test build/vst3-$arch/plugins; mkdir -p build/vst3-$arch
tools/in-container.sh dosbox sh /mynos/ports/vst3/inside.sh $arch > build/vst3-$arch/build.log 2>&1 ||
    { tail -30 build/vst3-$arch/build.log; exit 1; }
grep -E "^(ok|FAIL)" build/vst3-$arch/build.log
! grep -q "^FAIL" build/vst3-$arch/build.log || exit 1
mkdir -p $tree/ports/vst3/out
cp build/vst3-$arch/vst3host build/vst3-$arch/libstdc++.so.6 build/vst3-$arch/libgcc_s.so.1 $tree/ports/vst3/out/
ls -l $tree/ports/vst3/out
