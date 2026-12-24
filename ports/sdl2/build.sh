#!/bin/sh
# SDL 2's interface for MyNOS (ports/sdl2, doc/decisions/sdl3.md): sdl2-compat,
# SDL 2 written over SDL 3, on ports/sdl3's SDL 3. sdl2-compat finds SDL 3
# with dlopen; here SDL 3 is in the program itself, as every MyNOS program
# is static: a copy of libSDL3.a whose names SDL_x are SDL3R_x (so that they
# are not SDL 2's), and a patch giving sdl2-compat those in place of dlsym's.
# Built in the mynos-dosbox container as SDL 3 was.
#
# Usage: ports/sdl2/build.sh [ARCH]      (x86_64, the default; aarch64;
#                                        i386)
# Needs ports/sdl3/build.sh ARCH first (it is run if its library is not
# there). Makes
#   build/sdl2-ARCH/inst: lib/libSDL2.a and libSDL3-for-sdl2.a (SDL 3
#     renamed), lib/libSDL2_test.a, include/SDL2, bin/sdl2-config and
#     lib/pkgconfig/sdl2.pc (what a port's build asks), lib/cmake/SDL2
#   build/sdl2-ARCH/stage: sdl2test (a window, its events logged, a tone)
#     and some of sdl2-compat's SDL 2 test programs
# Again only if something changed; FRESH=1 starts from the tarball.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64|aarch64) tree=build/$arch/tree ;;
    i386) tree=. ;;
    *) echo "ports/sdl2/build.sh: x86_64, aarch64 or i386, not $arch" >&2; exit 2 ;;
esac
[ -f build/sdl3-$arch/inst/lib/libSDL3.a ] || ports/sdl3/build.sh "$arch"
w=build/sdl2-$arch
s2c=sdl2-compat-2.32.76
s2c_url=https://github.com/libsdl-org/sdl2-compat/releases/download/release-2.32.76/$s2c.tar.gz
s2c_sha=36494b2094f0db24abdc8881c00ac584dc2e2b610d32cb2ffcd6aeac61eea936

mkdir -p build/sdl2-src $w
[ -n "${FRESH:-}" ] && rm -rf $w/$s2c $w/inst $w/obj $w/stage
[ -f build/sdl2-src/$s2c.tar.gz ] ||
    { curl -fsSL -o build/sdl2-src/$s2c.tar.gz.part "$s2c_url" &&
      mv build/sdl2-src/$s2c.tar.gz.part build/sdl2-src/$s2c.tar.gz; }
echo "$s2c_sha  build/sdl2-src/$s2c.tar.gz" | sha256sum -c --quiet

if [ ! -d $w/$s2c ]; then
    tar xzf build/sdl2-src/$s2c.tar.gz -C $w
    for p in ports/sdl2/patches/*.patch; do patch -s -p1 -d $w/$s2c < "$p"; done
fi

podman image exists mynos-dosbox || tools/containers/build-image.sh dosbox
tools/in-container.sh dosbox sh ports/sdl2/inside.sh "$arch" "$tree"
