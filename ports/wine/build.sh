#!/bin/sh
# Wine 11.0 for MyNOS (ports/wine, doc/decisions/wine.md, mynos-m3mx): its
# sources fetched (version and hash fixed here), built in the mynos-dosbox
# container. Two halves:
#   - the Unix half (wine, wineserver, ntdll.so and the other .so files):
#     musl's gcc, dynamic programs and libraries (loader.md), started on
#     MyNOS by ld-mynos with MyNOS's libc;
#   - the Windows half (the PE DLLs and programs): llvm-mingw, fetched too.
# No display driver yet (nulldrv), no preloader: phase 0 of wine.md.
#
# Usage: ports/wine/build.sh            (x86_64 only: wine.md, choice 1)
# Needs MyNOS for x86_64 built first (tools/build-x86_64.sh: its loader's
# libc.mynos.2.so). The work is in build/wine-x86_64, what the package
# takes in build/wine-x86_64/stage. To start again from the tarballs:
# remove build/wine-x86_64 first (podman unshare: files made in the
# container).
set -eu
cd "$(dirname "$0")/../.."
arch=x86_64
tree=build/$arch/tree
[ -f $tree/loader/out/libc.mynos.2.so ] ||
    { echo "build.sh: no $tree/loader/out/libc.mynos.2.so: build MyNOS for $arch first" >&2; exit 1; }
w=build/wine-$arch
src=build/wine-src
mkdir -p $src $w

fetch() {   # url file sha256
    [ -f "$src/$2" ] || { curl -fsSL -o "$src/$2.$$" "$1" && mv "$src/$2.$$" "$src/$2"; }
    echo "$3  $src/$2" | sha256sum -c --quiet
}
fetch https://dl.winehq.org/wine/source/11.0/wine-11.0.tar.xz wine-11.0.tar.xz \
    c07a6857933c1fc60dff5448d79f39c92481c1e9db5aa628db9d0358446e0701
# (llvm-mingw: clang, lld and mingw-w64 for Windows; runs on the build host)
fetch https://github.com/mstorsjo/llvm-mingw/releases/download/20261215/llvm-mingw-20261215-ucrt-ubuntu-22.04-x86_64.tar.xz \
    llvm-mingw-20261215.tar.xz 7f4e94c4c3a22644d55d161c15c3c0cb4aae2373a83af87e460bb8c0af7058be

if [ ! -f $w/wine/.unpacked ]; then
    mkdir $w/wine || { echo "build.sh: $w/wine is half unpacked: remove it" >&2; exit 1; }
    tar xf $src/wine-11.0.tar.xz -C $w/wine --strip-components=1
    : > $w/wine/.unpacked
fi
# .unpacked: the patch applied; another now: that one out, this one in
cmp -s ports/wine/patches/wine-mynos.patch $w/wine/.unpacked || {
    [ ! -s $w/wine/.unpacked ] || patch -s -R -p1 -d $w/wine < $w/wine/.unpacked
    : > $w/wine/.unpacked
    patch -s -p1 -d $w/wine < ports/wine/patches/wine-mynos.patch
    cp ports/wine/patches/wine-mynos.patch $w/wine/.unpacked
    rm -f $w/cross/Makefile           # configured again
}
# (inside.sh changed since the cross build was configured, its flags may
# have: that build again from the start, or the libraries stay as linked)
[ ! -f $w/cross/Makefile ] || [ ! ports/wine/inside.sh -nt $w/cross/Makefile ] || rm -rf $w/cross
[ -d $w/llvm-mingw/bin ] || { mkdir -p $w/llvm-mingw && tar xf $src/llvm-mingw-20261215.tar.xz -C $w/llvm-mingw --strip-components=1; }

tools/in-container.sh dosbox sh ports/wine/inside.sh "$arch" "$tree"
du -sh $w/stage
