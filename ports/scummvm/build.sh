#!/bin/sh
# ScummVM 2026.4.0 for MyNOS (ports/scummvm, doc/decisions/scummvm.md,
# mynos-n34g): its sources, zlib's, libogg's, libvorbis's and SDL
# 1.2.15's, fetched (versions and hashes fixed here); SDL given MyNOS's
# drivers, the DOSBox port's (ports/dosbox/sdl and its patch, used where
# they are until a ports/sdl shared by both, mynos-n34g.2); all built in
# the mynos-dosbox container (musl's g++, static) and linked with
# libmynos at 0x40000000, as MyNOS's C programs.
#
# Usage: ports/scummvm/build.sh [ARCH]    (x86_64, the default; aarch64)
# Needs that architecture's MyNOS built first (tools/build-x86_64.sh,
# tools/build-aarch64.sh: libmynos and its headers). The work is in
# build/scummvm-ARCH; the program and its data in build/scummvm-ARCH/stage.
# FRESH=1 starts again from the tarballs.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64|aarch64) tree=build/$arch/tree ;;
    *) echo "build.sh: x86_64 or aarch64, not $arch (the i386's 4 MB are too few)" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: no $tree/mynos-lib/lib/libmynos.a: build MyNOS for $arch first" >&2; exit 1; }
w=build/scummvm-$arch
src=build/scummvm-src

sv=scummvm-2026.4.0
sv_url=https://downloads.scummvm.org/frs/scummvm/2026.4.0/$sv.tar.xz
sv_sha=cd660b34104da7f85ed0a11b7c6c2320c629bb87ee297935711ebc1e09731f12
sdl=SDL-1.2.15
sdl_url=https://www.libsdl.org/release/$sdl.tar.gz
sdl_sha=d6d316a793e5e348155f0dd93b979798933fb98aa1edebcc108829d6474aad00
zl=zlib-1.3.1
zl_url=https://zlib.net/fossils/$zl.tar.gz
zl_sha=9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23
ogg=libogg-1.3.5
ogg_url=https://downloads.xiph.org/releases/ogg/$ogg.tar.xz
ogg_sha=c4d91be36fc8e54deae7575241e03f4211eb102afb3fc0775fbbc1b740016705
vb=libvorbis-1.3.7
vb_url=https://downloads.xiph.org/releases/vorbis/$vb.tar.xz
vb_sha=b33cc4934322bcbf6efcbacf49e3ca01aadbea4114ec9589d1b1e9d20f72954b

mkdir -p $src $w
[ -n "${FRESH:-}" ] && rm -rf $w/$sv $w/$sdl $w/$zl $w/$ogg $w/$vb $w/stage $w/sdl-inst $w/deps

fetch() {   # url file sha256
    [ -f "$src/$2" ] ||
        { curl -fsSL -o "$src/$2.part" "$1" && mv "$src/$2.part" "$src/$2"; }
    echo "$3  $src/$2" | sha256sum -c --quiet
}
fetch $sv_url $sv.tar.xz $sv_sha
fetch $sdl_url $sdl.tar.gz $sdl_sha
fetch $zl_url $zl.tar.gz $zl_sha
fetch $ogg_url $ogg.tar.xz $ogg_sha
fetch $vb_url $vb.tar.xz $vb_sha

unpack() {  # directory archive
    [ -d $w/$1 ] || tar xf $src/$2 -C $w
}
if [ ! -d $w/$sdl ]; then
    unpack $sdl $sdl.tar.gz
    for p in ports/dosbox/patches/sdl-*.patch; do patch -s -p1 -d $w/$sdl < "$p"; done
fi
unpack $zl $zl.tar.gz
unpack $ogg $ogg.tar.xz
unpack $vb $vb.tar.xz
if [ ! -d $w/$sv ]; then
    unpack $sv $sv.tar.xz
    for p in ports/scummvm/patches/scummvm-*.patch; do
        [ -f "$p" ] && patch -s -p1 -d $w/$sv < "$p"
    done
fi
# MyNOS's SDL drivers, new or changed since the tree was made
copy() { mkdir -p "$(dirname "$2")"; cmp -s "$1" "$2" || cp "$1" "$2"; }
copy ports/dosbox/sdl/SDL_mynosvideo.c $w/$sdl/src/video/mynos/SDL_mynosvideo.c
copy ports/dosbox/sdl/SDL_mynosaudio.c $w/$sdl/src/audio/mynos/SDL_mynosaudio.c

podman image exists mynos-dosbox || tools/containers/build-image.sh dosbox
tools/in-container.sh dosbox sh ports/scummvm/inside.sh "$arch" "$tree"
ls -l $w/stage/scummvm
