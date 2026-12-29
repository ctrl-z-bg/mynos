#!/bin/sh
# The sources of the gcc package, which its licences ask for (GPL v3, 6):
#   ports/gcc/sources.sh text        its SOURCES.txt
#   ports/gcc/sources.sh archive OUT [ARCH]   OUT/source-gcc-VERSION-REVISION.tar:
#       the archives fetched by ports/gcc/build.sh ARCH, musl-cross-make
#       (its patches, its hashes), and ports/gcc with what it uses here: an
#       asset beside the package, so that it does not hang on others' servers
# (its name does not begin with gcc-: tools/pkg-publish.sh deletes a
# release's old gcc-[0-9]* when gcc is published again)
set -eu
cd "$(dirname "$0")/../.."
MCM=5e8042e63de29f8473fc3b0b831a587ba284e1a8
name=source-gcc-14.2.0-$(sed -n 's/^REVISION=//p' ports/gcc/package)
commit=$(git log -1 --format=%H -- ports/gcc ports/pkgsrc/tooldir.sh ports/target.sh 2>/dev/null || echo unknown)
sha() { sha256sum "$1" | cut -d' ' -f1; }
S=$(ls -d build/gcc-*/sources 2>/dev/null | head -1)
text() {
    gnu=https://ftp.gnu.org/gnu
    echo "The sources of this package, all in one archive beside it in the release: $name.tar"
    echo "(https://github.com/ctrl-z-bg/mynos-packages/releases/tag/native-2.1). They come from:"
    while read -r f u; do
        printf '%s %s (sha256 %s)\n' "$f" "$u/$f" "$( [ -n "$S" ] && [ -f "$S/$f" ] && sha "$S/$f" || echo '?')"
    done <<L
gcc-14.2.0.tar.xz $gnu/gcc/gcc-14.2.0
binutils-2.44.tar.gz $gnu/binutils
gmp-6.3.0.tar.xz $gnu/gmp
mpfr-4.2.2.tar.xz $gnu/mpfr
mpc-1.3.1.tar.gz $gnu/mpc
musl-1.2.5.tar.gz https://musl.libc.org/releases
L
    echo "Linux's user headers (linux/, asm/...; GPL-2.0 WITH Linux-syscall-note), in the package as they are:"
    echo "  Debian's linux-libc-dev $(cat build/gcc-*/linux-headers.version 2>/dev/null | head -1), https://packages.debian.org/trixie/linux-libc-dev"
    echo "musl-cross-make's patches to them: https://github.com/richfelker/musl-cross-make at $MCM"
    echo "the build: ports/gcc in https://github.com/ctrl-z-bg/mynos at $commit"
}
case ${1:-} in
text) text ;;
archive)
    out=${2:?usage: sources.sh archive OUT [ARCH]}; S=build/gcc-${3:-x86_64}/sources
    d=$(mktemp -d); trap 'rm -rf "$d"' EXIT; mkdir -p "$d/$name" "$out"
    cp -L "$S"/*.tar.* "$d/$name/"
    rm -f "$d/$name"/linux-headers-*         # (musl-cross-make's own, not in the package)
    (cd "build/gcc-${3:-x86_64}/mcm" && tar -cf - Makefile litecross patches hashes cowpatch.sh config.mak.dist LICENSE COPYRIGHT README.md presets) |
        (mkdir "$d/$name/musl-cross-make" && tar -C "$d/$name/musl-cross-make" -xf -)
    git archive HEAD ports/gcc ports/target.sh ports/pkgsrc/tooldir.sh tools/containers/dosbox loader mynos-lib mynos.mk | (mkdir "$d/$name/mynos" && tar -C "$d/$name/mynos" -xf -)
    text > "$d/$name/SOURCES.txt"
    tar --sort=name --owner=0 --group=0 --numeric-owner --mtime=@0 -C "$d" -cf "$out/$name.tar" "$name"
    ls -la "$out/$name.tar" ;;
*) echo "usage: sources.sh text | archive OUT [ARCH]" >&2; exit 2 ;;
esac
