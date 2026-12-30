#!/bin/sh
# SDL 3 for MyNOS (ports/sdl3, doc/decisions/sdl3.md): SDL's release, fetched
# (version and hash fixed here), patched to know MyNOS's two drivers and
# given them (SDL_mynosvideo.c: displayd windows, display/1, their keys and
# mouse; SDL_mynosaudio.c: soundd's shared ring, sound/1, and its
# microphone), built with CMake in the mynos-dosbox container (musl's
# compilers) as a static library, linked with libmynos by the programs that
# use it.
#
# Usage: ports/sdl3/build.sh [ARCH]     (x86_64, the default; aarch64;
#                                       i386)
# Needs that architecture's MyNOS built first (tools/build-x86_64.sh,
# tools/build-aarch64.sh, tools/build-all.sh for the i386: libmynos and its
# headers). Makes
#   build/sdl3-ARCH/inst: lib/libSDL3.a, include/SDL3, lib/pkgconfig/sdl3.pc
#     and lib/cmake/SDL3 (a port's build finds it there), bin/sdl3-flags (the
#     link's flags, libmynos's included)
#   build/sdl3-ARCH/stage: sdl3test (a window, its events logged, a tone)
#     and some of SDL's own test programs
# Again only if something changed; FRESH=1 starts from the tarball.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64|aarch64) tree=build/$arch/tree ;;
    i386) tree=. ;;
    *) echo "ports/sdl3/build.sh: x86_64, aarch64 or i386, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "ports/sdl3/build.sh: no $tree/mynos-lib/lib/libmynos.a: build MyNOS for $arch first" >&2; exit 1; }
w=build/sdl3-$arch
sdl=SDL3-3.4.22
sdl_url=https://github.com/libsdl-org/SDL/releases/download/release-3.4.22/$sdl.tar.gz
sdl_sha=60311d7eb782ba4db8dcf29c01c25e04071973a464a31dd96016dcdbe3ec9427

mkdir -p build/sdl3-src $w
[ -n "${FRESH:-}" ] && rm -rf $w/$sdl $w/inst $w/obj $w/stage
[ -f build/sdl3-src/$sdl.tar.gz ] ||
    { curl -fsSL -o build/sdl3-src/$sdl.tar.gz.part "$sdl_url" &&
      mv build/sdl3-src/$sdl.tar.gz.part build/sdl3-src/$sdl.tar.gz; }
echo "$sdl_sha  build/sdl3-src/$sdl.tar.gz" | sha256sum -c --quiet

# (the patches changed since the tree was made: from the tarball again, for a
# patch does not go over its older self)
patches=$(cat ports/sdl3/patches/*.patch | sha256sum | cut -d' ' -f1)
[ "$(cat $w/patches.sum 2>/dev/null)" = "$patches" ] || rm -rf $w/$sdl $w/obj
[ -d $w/$sdl ] || tar xzf build/sdl3-src/$sdl.tar.gz -C $w
# the patches not yet in the tree (a tree made before one was added too)
for p in ports/sdl3/patches/*.patch; do
    patch -s -p1 -R --dry-run -f -d $w/$sdl < "$p" >/dev/null 2>&1 || patch -s -p1 -d $w/$sdl < "$p"
done
echo "$patches" > $w/patches.sum
# MyNOS's drivers, new or changed since the tree was made
copy() { mkdir -p "$(dirname "$2")"; cmp -s "$1" "$2" || cp "$1" "$2"; }
copy ports/sdl3/SDL_mynosvideo.c $w/$sdl/src/video/mynos/SDL_mynosvideo.c
copy ports/sdl3/SDL_mynosaudio.c $w/$sdl/src/audio/mynos/SDL_mynosaudio.c

podman image exists mynos-dosbox || tools/containers/build-image.sh dosbox
tools/in-container.sh dosbox sh ports/sdl3/inside.sh "$arch" "$tree"
# (what it was built from: tools/build-x86_64.sh builds it again if that changes)
ports/sdl3/sources.sh > $w/inst/lib/libSDL3.sources
