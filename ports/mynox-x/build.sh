#!/bin/sh
# MyNOX's X session (mynos-7wqy.5, doc/decisions/mynox-x.md): xterm, twm,
# xclock and X's bitmap fonts, for the X server of ports/xserver
# (Xmynos -rooted: all of X in one window of displayd's). Built in the
# mynos-dosbox container as ports/xserver's are (musl's gcc, static,
# libmynos), over the libraries ports/xserver built (build/xserver-ARCH/
# deps: libX11, libXt, libXmu...), which this recipe does not change; its
# own (libXpm, libXaw, ncurses) in build/mynox-x-ARCH/deps. Sources
# fetched (ports/mynox-x/sources, hashes checked), never kept here.
# At run time it apt-installs into the throwaway container: pkg-config,
# xz-utils, bison, flex, xfonts-utils (bdftopcf, mkfontdir), ncurses-bin
# (tic for ncurses's compiled-in entries), gettext (libXpm's sxpm); for mynos-dosbox when it is
# built again (mynos-xfme).
#
# Usage: ports/mynox-x/build.sh [ARCH]     (x86_64, the default)
# Output: build/mynox-x-ARCH/root (usr/bin, usr/share), which
# tools/build-mynox.sh puts on MyNOX's RAM disk.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64|aarch64) tree=build/$arch/tree ;;
    i386) tree=. ;;
    *) echo "build.sh: x86_64, aarch64 or i386, not $arch" >&2; exit 2 ;;
esac
[ -x build/xserver-$arch/stage/bin/Xmynos ] || ports/xserver/build.sh $arch
w=build/mynox-x-$arch
src=build/mynox-x-src
mkdir -p $src $w
x=https://xorg.freedesktop.org/archive/individual
grep -v '^#' ports/mynox-x/sources | sed "s|XORG|$x|" | while read -r dir url sha; do
    f=$src/${url##*/}
    [ -f "$f" ] || { curl -fsSL -o "$f.$$" "$url" && mv "$f.$$" "$f"; }
    echo "$sha  $f" | sha256sum -c --quiet
    [ -f $w/$dir/.unpacked ] || {
        rm -rf "${w:?}/$dir.new"; mkdir $w/$dir.new
        tar xf "$f" -C $w/$dir.new --strip-components=1
        : > $w/$dir.new/.unpacked
        mv $w/$dir.new $w/$dir
    }
done
tools/in-container.sh dosbox sh ports/mynox-x/inside.sh "$arch" "$tree"
du -sh $w/root; ls -l $w/root/usr/bin
