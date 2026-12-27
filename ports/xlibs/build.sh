#!/bin/sh
# X's client libraries for MyNOS's own programs (doc/decisions/xserver.md,
# phase 3, mynos-1vvg.4): shared, for what plugin windows need (Euterpe's
# claphost and lv2host, plugins' UIs: mynos-coe7): libxcb, libXau, libX11,
# libXext, libXrender, and cairo with pixman, libpng and zlib under it (no
# FreeType nor fontconfig: cairo's own font). Not a Linux's whole set (the
# owner's). Built in the mynos-dosbox container with musl-cross-make's gcc
# for ARCH, as C++ plugins are: each library's libc.so is the libc running
# (musl's loader takes it for libc.mynos.2.so); they find one another
# beside themselves ($ORIGIN).
#
# Usage: ports/xlibs/build.sh [ARCH]     (x86_64, the default; aarch64; i386)
# What goes on MyNOS: build/xlibs-ARCH/stage/lib, each library under its
# soname (libX11.so.6...: no links on MyNOS's disks), installed in
# /usr/local/pkg/xlibs/lib; build/xlibs-ARCH/deps: their headers and
# pkg-config files, for building programs and plugins against them.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in x86_64|aarch64|i386) ;; *) echo "build.sh: x86_64, aarch64 or i386, not $arch" >&2; exit 2 ;; esac
XLIBS="xorgproto xcb-proto xtrans zlib libXau libxcb libX11 libXext libXrender pixman"
w=build/xlibs-$arch
src=build/xlibs-src
mkdir -p $src $w
x=https://xorg.freedesktop.org/archive/individual
{ for d in $XLIBS; do grep "^$d " ports/xserver/sources; done; grep -v '^#' ports/xlibs/sources; } |
sed "s|XORG|$x|" | while read -r dir url sha; do
    f=$src/${url##*/}
    [ -f "$f" ] || { curl -fsSL -o "$f.$$" "$url" && mv "$f.$$" "$f"; }
    echo "$sha  $f" | sha256sum -c --quiet
    [ -f $w/$dir/.unpacked ] || {
        rm -rf "${w:?}/$dir.new"; mkdir $w/$dir.new
        tar xf "$f" -C $w/$dir.new --strip-components=1
        [ ! -f ports/xlibs/patches/$dir-mynos.patch ] ||
            patch -s -p1 -d $w/$dir.new < ports/xlibs/patches/$dir-mynos.patch
        : > $w/$dir.new/.unpacked
        mv $w/$dir.new $w/$dir
    }
done
tools/in-container.sh dosbox sh /mynos/ports/xlibs/inside.sh $arch
ls -l $w/stage/lib
