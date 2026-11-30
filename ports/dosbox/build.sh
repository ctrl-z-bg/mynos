#!/bin/sh
# DOSBox 0.74-3 for MyNOS (ports/dosbox, doc/decisions/dosbox.md,
# mynos-qih6): its sources, fetched (version and hash fixed here), built
# in the mynos-dosbox container (musl's g++, static) on SDL 1.2 for MyNOS
# (ports/sdl, built first) and linked with libmynos at 0x40000000, as
# MyNOS's C programs.
#
# Usage: ports/dosbox/build.sh [ARCH]     (x86_64, the default; aarch64;
#                                         i386: since 2026-11-30 a program
#                                         is not held to 4 MB there)
# Needs that architecture's MyNOS built first (tools/build-x86_64.sh,
# tools/build-aarch64.sh, tools/build-all.sh: libmynos and its headers).
# The work is in build/dosbox-ARCH; the program in build/dosbox-ARCH/stage.
# FRESH=1 starts again from the tarballs (SDL's too).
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
w=build/dosbox-$arch
db=dosbox-0.74-3
db_url=https://sourceforge.net/projects/dosbox/files/dosbox/0.74-3/$db.tar.gz/download
db_sha=c0d13dd7ed2ed363b68de615475781e891cd582e8162b5c3669137502222260a

mkdir -p build/dosbox-src $w
[ -n "${FRESH:-}" ] && rm -rf $w/$db $w/stage

fetch() {   # url file sha256
    [ -f "build/dosbox-src/$2" ] ||
        { curl -fsSL -o "build/dosbox-src/$2.part" "$1" && mv "build/dosbox-src/$2.part" "build/dosbox-src/$2"; }
    echo "$3  build/dosbox-src/$2" | sha256sum -c --quiet
}
fetch $db_url $db.tar.gz $db_sha

# SDL for MyNOS (build/sdl-ARCH/inst), if not already made, or changed
ports/sdl/build.sh $arch
if [ ! -d $w/$db ]; then
    tar xzf build/dosbox-src/$db.tar.gz -C $w
    for p in ports/dosbox/patches/dosbox-*.patch; do
        [ -f "$p" ] && patch -s -p1 -d $w/$db < "$p"
    done
fi

podman image exists mynos-dosbox || tools/containers/build-image.sh dosbox
tools/in-container.sh dosbox sh ports/dosbox/inside.sh "$arch" "$tree"
ls -l $w/stage/
