#!/bin/sh
# MyNOS for x86-64 (doc/decisions/x86-64.md), built apart from the i386
# build: the tracked sources copied into build/x86_64/tree, built there by
# the dev-x86_64 container, so that the two architectures' objects never
# mix. Usage: [TOOLCHAIN=0] tools/build-x86_64.sh [make targets, as directories...]
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tree=$root/build/x86_64/tree
mkdir -p "$tree"
# the sources: what git tracks, and the third-party files the build needs
(cd "$root" && git ls-files -z) | (cd "$root" && rsync -a --from0 --files-from=- ./ "$tree/")
# files tracked at the last copy and no longer (renamed, removed): gone
# from the tree too, else a check that reads a directory (BASIC's
# manual index) finds them. $tree/.tracked: the last copy's list. Both
# lists in one order, C's: comm on lists sorted by two locales took
# http.ml, beside http2.ml, and Makefiles for removed files, and deleted them
# (once each: a file in conflict, a merge not finished, is listed three
# times, and was taken for removed at the next build)
(cd "$root" && git ls-files) | LC_ALL=C sort -u > "$tree/.tracked.new"
if [ -f "$tree/.tracked" ]; then
    LC_ALL=C sort -u -o "$tree/.tracked" "$tree/.tracked"
    LC_ALL=C comm -23 "$tree/.tracked" "$tree/.tracked.new" |
        while IFS= read -r f; do rm -f -- "$tree/$f"; done
fi
mv "$tree/.tracked.new" "$tree/.tracked"
# the version (tools/version.sh: the tree is not a git checkout), rewritten
# only when it changes, as build-all.sh does
version=$("$root/tools/version.sh")
[ "$(cat "$tree/VERSION" 2>/dev/null)" = "$version" ] || echo "$version" > "$tree/VERSION"
# what to run there: the arguments, or the whole build of build-all.sh
# (its commands, but the kernel's: tools/build-kernel-x86_64.sh's)
if [ $# -gt 0 ]; then
    script="$*"
else
    script=$(sed -n "/^exec \"\$root\/tools\/in-container.sh\" dev sh -euc '/,/^'\$/p" "$root/tools/build-all.sh" |
             sed '1d;$d' | sed 's@^make -C mynos-core/kernel$@sh tools/build-kernel-x86_64.sh@')
fi
podman run --rm --platform linux/amd64 -v "$tree:/mynos:Z" -w /mynos \
    ${KERNEL_OPT:+-e KERNEL_OPT="$KERNEL_OPT"} \
    mynos-dev-x86_64 sh -euc "$script"
# a whole build: then the native compiler for pkg optimize (/usr/local/ocaml),
# as a Raspberry Pi's card has it, built (about 15 minutes the first time,
# binutils and OCaml downloaded; then only relinked) and put on the tree's
# disk, unless it is there already (tools/toolchain-to-disk.sh);
# TOOLCHAIN=0 leaves it out
# a whole build, where BusyBox is built (ports/busybox/build.sh x86_64):
# MyNOX's image too (systems/mynox, tools/build-mynox.sh)
if [ $# -eq 0 ] && [ -x "$root/build/busybox-x86_64/busybox" ]; then
    "$root/tools/build-mynox.sh"
fi
# a whole build, where SDL 3 is built (ports/sdl3/build.sh x86_64): its
# sdl3test into the tree, for the suite's sec_sdl3 (tests/sdl3). SDL 3
# built again (incremental) when ports/sdl3's sources differ from those the
# library was built from (ports/sdl3/sources.sh, a hash: the section must
# never try an old driver); else sdl3test only linked again when the
# tree's libmynos or sdl3test.c is newer than it (in the mynos-dosbox
# container)
if [ $# -eq 0 ] && [ -f "$root/build/sdl3-x86_64/inst/lib/libSDL3.a" ]; then
    s=build/sdl3-x86_64/stage/sdl3test
    if [ "$(cd "$root" && ports/sdl3/sources.sh)" != "$(cat "$root/build/sdl3-x86_64/inst/lib/libSDL3.sources" 2>/dev/null)" ]; then
        (cd "$root" && ports/sdl3/build.sh x86_64 > build/sdl3-x86_64.rebuild.log 2>&1) ||
            { echo "build-x86_64.sh: ports/sdl3/build.sh failed (build/sdl3-x86_64.rebuild.log)" >&2; exit 1; }
    elif [ ! -x "$root/$s" ] || [ "$tree/mynos-lib/lib/libmynos.a" -nt "$root/$s" ] ||
       [ "$root/ports/sdl3/sdl3test.c" -nt "$root/$s" ]; then
        (cd "$root" && tools/in-container.sh dosbox sh -euc "f=build/sdl3-x86_64/inst/bin/sdl3-flags
            x86_64-linux-musl-gcc -O2 -Wall ports/sdl3/sdl3test.c -o $s \$(\$f --cflags) \$(\$f --libs)
            x86_64-linux-musl-strip $s")
    fi
    mkdir -p "$tree/build/sdl3-x86_64/stage"
    cp "$root/$s" "$tree/$s"
fi
if [ $# -eq 0 ] && [ "${TOOLCHAIN:-1}" != 0 ]; then
    ARCH=x86_64 "$root/tools/build-toolchain-mynos.sh"
    ARCH=x86_64 BUILD=1 "$root/tools/toolchain-to-disk.sh"
fi
