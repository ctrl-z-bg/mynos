#!/bin/sh
# GCC 14.2 (C and C++) and GNU binutils 2.44 that run in MyNOS, to compile in
# MyNOX (mynos-7wqy.49, README.md): shared programs (cc1 is 39 MB), which make
# shared programs of MyNOS's. Built in the mynos-dosbox container
# (tools/containers/build-image.sh dosbox), after the architecture's tree
# (tools/build-x86_64.sh, build-all.sh, build-aarch64.sh). GPL v3; the sources
# are fetched by musl-cross-make with its hashes, none kept here.
#
# Usage: ports/gcc/build.sh [ARCH]     (x86_64, the default; i386; aarch64:
#                                       only x86_64 tried, MyNOX's)
# Output: build/gcc-ARCH/root/usr/local/gcc. About 4 minutes on 32 processors
# (JOBS=N: so many at once).
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
arch=${1:-x86_64}
case $arch in
    x86_64|aarch64) tree=$root/build/$arch/tree ;;
    i386) tree=$root ;;
    *) echo "build.sh: x86_64, i386 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f "$tree/loader/out/libc.mynos.2.so" ] || { echo "build.sh: no $tree/loader/out: build MyNOS for $arch first" >&2; exit 1; }
mkdir -p "$root/build/gcc-$arch"
exec podman run --rm -v "$root:/mynos:ro,z" -v "$root/build/gcc-$arch:/w:z" -e MYNOS_ARCH=$arch -e JOBS="${JOBS:-}" \
    ${IMAGE:-mynos-dosbox} bash /mynos/ports/gcc/inside.sh
