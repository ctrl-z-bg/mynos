#!/bin/sh
# The X server for MyNOS (ports/xserver, doc/decisions/xserver.md,
# mynos-1vvg): X.Org's, its display part ours (src/mynos.c: a window of
# displayd's), and the libraries it needs, fetched (versions and hashes
# fixed here), built in the mynos-dosbox container (musl's gcc, static) and
# linked with libmynos at 0x40000000, as MyNOS's C programs. With it xeyes,
# a program to look at.
#
# Usage: ports/xserver/build.sh [ARCH]    (x86_64, the default; aarch64;
#                                          i386)
# Needs that architecture's MyNOS built first (libmynos and its headers).
# The work is in build/xserver-ARCH, what the package takes in its stage/.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64|aarch64) tree=build/$arch/tree ;;
    i386) tree=. ;;
    *) echo "build.sh: x86_64, aarch64 or i386, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: no $tree/mynos-lib/lib/libmynos.a: build MyNOS for $arch first" >&2; exit 1; }
w=build/xserver-$arch
src=build/xserver-src
mkdir -p $src $w

x=https://xorg.freedesktop.org/archive/individual
# folder, URL, sha256 (ports/xserver/sources)
grep -v '^#' ports/xserver/sources | sed "s|XORG|$x|" | while read -r dir url sha; do
    f=$src/${url##*/}
    [ -f "$f" ] || { curl -fsSL -o "$f.$$" "$url" && mv "$f.$$" "$f"; }
    echo "$sha  $f" | sha256sum -c --quiet
    # (.unpacked: the patch it was unpacked with; another one now: again)
    p=ports/xserver/patches/$dir-mynos.patch; [ -f $p ] || p=/dev/null
    cmp -s $p $w/$dir/.unpacked || {
        rm -rf "${w:?}/$dir.new"; mkdir $w/$dir.new
        tar xf "$f" -C $w/$dir.new --strip-components=1
        [ $p = /dev/null ] || patch -s -p1 -d $w/$dir.new < $p
        cat $p > $w/$dir.new/.unpacked
        rm -rf "${w:?}/$dir"
        mv $w/$dir.new $w/$dir
    }
done
mkdir -p $w/xserver/hw/mynos
for f in mynos.c xmynos.h windows.c wm.c meson.build; do
    cmp -s ports/xserver/src/$f $w/xserver/hw/mynos/$f || cp ports/xserver/src/$f $w/xserver/hw/mynos/
done
tools/in-container.sh dosbox sh ports/xserver/inside.sh "$arch" "$tree"
du -sh $w/stage; ls -l $w/stage/bin
