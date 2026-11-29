#!/bin/sh
# DOSBox 0.74-3 for MyNOS (ports/dosbox, doc/decisions/dosbox.md,
# mynos-qih6): its sources and SDL 1.2.15's, fetched (versions and hashes
# fixed here), patched, SDL given MyNOS's video, event and audio drivers
# (ports/dosbox/sdl), built in the mynos-dosbox container (musl's g++,
# static) and linked with libmynos at 0x40000000, as MyNOS's C programs.
#
# Usage: ports/dosbox/build.sh [ARCH]     (x86_64, the default; aarch64;
#                                         i386)
# Needs that architecture's MyNOS built first (tools/build-x86_64.sh,
# tools/build-aarch64.sh, tools/build-all.sh: libmynos and its headers).
# The work is in build/dosbox-ARCH; the program in build/dosbox-ARCH/stage.
# FRESH=1 starts again from the tarballs.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64)  tree=build/x86_64/tree ;;
    aarch64) tree=build/aarch64/tree ;;
    i386)    tree=. ;;
    *) echo "build.sh: x86_64, aarch64 or i386, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: no $tree/mynos-lib/lib/libmynos.a: build MyNOS for $arch first" >&2; exit 1; }
w=build/dosbox-$arch
db=dosbox-0.74-3
db_url=https://sourceforge.net/projects/dosbox/files/dosbox/0.74-3/$db.tar.gz/download
db_sha=c0d13dd7ed2ed363b68de615475781e891cd582e8162b5c3669137502222260a
sdl=SDL-1.2.15
sdl_url=https://www.libsdl.org/release/$sdl.tar.gz
sdl_sha=d6d316a793e5e348155f0dd93b979798933fb98aa1edebcc108829d6474aad00

mkdir -p build/dosbox-src $w
[ -n "${FRESH:-}" ] && rm -rf $w/$db $w/$sdl $w/stage $w/sdl-inst

fetch() {   # url file sha256
    [ -f "build/dosbox-src/$2" ] ||
        { curl -fsSL -o "build/dosbox-src/$2.part" "$1" && mv "build/dosbox-src/$2.part" "build/dosbox-src/$2"; }
    echo "$3  build/dosbox-src/$2" | sha256sum -c --quiet
}
fetch $db_url $db.tar.gz $db_sha
fetch $sdl_url $sdl.tar.gz $sdl_sha

if [ ! -d $w/$sdl ]; then
    tar xzf build/dosbox-src/$sdl.tar.gz -C $w
    for p in ports/dosbox/patches/sdl-*.patch; do patch -s -p1 -d $w/$sdl < "$p"; done
fi
if [ ! -d $w/$db ]; then
    tar xzf build/dosbox-src/$db.tar.gz -C $w
    for p in ports/dosbox/patches/dosbox-*.patch; do
        [ -f "$p" ] && patch -s -p1 -d $w/$db < "$p"
    done
fi
# MyNOS's drivers, new or changed since the tree was made
copy() { mkdir -p "$(dirname "$2")"; cmp -s "$1" "$2" || cp "$1" "$2"; }
copy ports/dosbox/sdl/SDL_mynosvideo.c $w/$sdl/src/video/mynos/SDL_mynosvideo.c
copy ports/dosbox/sdl/SDL_mynosaudio.c $w/$sdl/src/audio/mynos/SDL_mynosaudio.c

podman image exists mynos-dosbox || tools/containers/build-image.sh dosbox
tools/in-container.sh dosbox sh ports/dosbox/inside.sh "$arch" "$tree"
ls -l $w/stage/
