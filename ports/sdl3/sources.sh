#!/bin/sh
# The hash of what goes into SDL 3's library (ports/sdl3: the release and
# its patches, said in build.sh; MyNOS's two drivers; inside.sh's build):
# build.sh writes it beside libSDL3.a (build/sdl3-ARCH/inst/lib/
# libSDL3.sources), tools/build-x86_64.sh builds SDL 3 again when it
# differs (dates change with every checkout and rsync: contents do not).
# Usage: ports/sdl3/sources.sh   (from the repository's top)
cat ports/sdl3/build.sh ports/sdl3/inside.sh ports/sdl3/SDL_mynosvideo.c ports/sdl3/SDL_mynosaudio.c \
    ports/sdl3/patches/*.patch | sha256sum | cut -d' ' -f1
