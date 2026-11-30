#!/bin/sh
# SDL 1.2.15 for MyNOS, shared by the ports that use it (ports/dosbox,
# ports/scummvm; mynos-n34g.2): SDL's sources, fetched (version and hash
# fixed here), patched to know MyNOS's two drivers, given them
# (SDL_mynosvideo.c: a displayd window, display/1, its keys and mouse;
# SDL_mynosaudio.c: a soundd stream, sound/1), built in the
# mynos-dosbox container (musl's compilers) as a static library, linked
# with libmynos by the programs that use it.
#
# Usage: ports/sdl/build.sh [ARCH]      (x86_64, the default; aarch64;
#                                       i386)
# Needs that architecture's MyNOS built first (tools/build-x86_64.sh,
# tools/build-aarch64.sh, tools/build-all.sh for the i386: libmynos and
# its headers). Makes
#   build/sdl-ARCH/inst: lib/libSDL.a, include/SDL, bin/sdl-config (a
#     port's configure takes it: --with-sdl-prefix, SDL_CONFIG)
#   build/sdl-ARCH/stage/sdltest: a window, its colours, its keys logged
# Again only if the drivers changed; FRESH=1 starts from the tarball.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64|aarch64) tree=build/$arch/tree ;;
    i386) tree=. ;;
    *) echo "ports/sdl/build.sh: x86_64, aarch64 or i386, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "ports/sdl/build.sh: no $tree/mynos-lib/lib/libmynos.a: build MyNOS for $arch first" >&2; exit 1; }
w=build/sdl-$arch
sdl=SDL-1.2.15
sdl_url=https://www.libsdl.org/release/$sdl.tar.gz
sdl_sha=d6d316a793e5e348155f0dd93b979798933fb98aa1edebcc108829d6474aad00

mkdir -p build/sdl-src $w
[ -n "${FRESH:-}" ] && rm -rf $w/$sdl $w/inst $w/obj $w/stage
[ -f build/sdl-src/$sdl.tar.gz ] ||
    { curl -fsSL -o build/sdl-src/$sdl.tar.gz.part "$sdl_url" &&
      mv build/sdl-src/$sdl.tar.gz.part build/sdl-src/$sdl.tar.gz; }
echo "$sdl_sha  build/sdl-src/$sdl.tar.gz" | sha256sum -c --quiet

if [ ! -d $w/$sdl ]; then
    tar xzf build/sdl-src/$sdl.tar.gz -C $w
    for p in ports/sdl/patches/*.patch; do patch -s -p1 -d $w/$sdl < "$p"; done
fi
# MyNOS's drivers, new or changed since the tree was made
copy() { mkdir -p "$(dirname "$2")"; cmp -s "$1" "$2" || cp "$1" "$2"; }
copy ports/sdl/SDL_mynosvideo.c $w/$sdl/src/video/mynos/SDL_mynosvideo.c
copy ports/sdl/SDL_mynosaudio.c $w/$sdl/src/audio/mynos/SDL_mynosaudio.c

podman image exists mynos-dosbox || tools/containers/build-image.sh dosbox
tools/in-container.sh dosbox sh ports/sdl/inside.sh "$arch" "$tree"
