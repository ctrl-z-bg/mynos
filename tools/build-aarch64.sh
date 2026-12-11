#!/bin/sh
# MyNOS for AArch64 (doc/decisions/aarch64.md), built apart from the
# others as x86-64's (tools/build-x86_64.sh): the tracked sources copied
# into build/aarch64/tree, built there by the dev-aarch64 container (a
# cross toolchain: musl-gcc makes AArch64 programs, gcc the build's own
# tools, ocamlc bytecode, which is the same everywhere).
# Usage: [TOOLCHAIN=0] tools/build-aarch64.sh [commands to run there instead]
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tree=$root/build/aarch64/tree
mkdir -p "$tree"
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
version=$("$root/tools/version.sh")
[ "$(cat "$tree/VERSION" 2>/dev/null)" = "$version" ] || echo "$version" > "$tree/VERSION"
# (a Raspberry Pi has no clock: its kernel's time starts at the last
# commit's, tools/build-kernel-aarch64.sh)
epoch=$(git -C "$root" log -1 --format=%ct 2>/dev/null || echo 0)
[ "$(cat "$tree/EPOCH" 2>/dev/null)" = "$epoch" ] || echo "$epoch" > "$tree/EPOCH"
# what to run there: the arguments, or the whole build of build-all.sh
# (its commands, but the kernel's: tools/build-kernel-aarch64.sh's), with
# the cross toolchain's strip for the programs
default=$(sed -n "/^exec \"\$root\/tools\/in-container.sh\" dev sh -euc '/,/^'\$/p" "$root/tools/build-all.sh" |
          sed '1d;$d' |
          sed 's@^make -C mynos-core/kernel$@sh tools/build-kernel-aarch64.sh@')
default="export STRIP=aarch64-linux-gnu-strip
$default"
script=${*:-$default}
# MyNOS's C code was written where char is signed (x86): the same here
podman run --rm --platform linux/amd64 -v "$tree:/mynos:Z" -w /mynos \
    ${KERNEL_OPT:+-e KERNEL_OPT="$KERNEL_OPT"} \
    -e MYNOS_CC="musl-gcc -fsigned-char" mynos-dev-aarch64 sh -euc "$script"
# a whole build: then the native compiler for pkg optimize (/usr/local/ocaml),
# as a Raspberry Pi's card has it, built (about 15 minutes the first time,
# binutils and OCaml downloaded; then only relinked) and put on the tree's
# disk, unless it is there already (tools/toolchain-to-disk.sh);
# TOOLCHAIN=0 leaves it out
if [ $# -eq 0 ] && [ "${TOOLCHAIN:-1}" != 0 ]; then
    ARCH=aarch64 "$root/tools/build-toolchain-mynos.sh"
    ARCH=aarch64 BUILD=1 "$root/tools/toolchain-to-disk.sh"
fi
