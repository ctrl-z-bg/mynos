#!/bin/sh
# OCaml's native compiler for use inside MyNOS on AArch64 (btq.4.1),
# x86-64 (mynos-p47q; doc/decisions/ocaml-native.md) and the i386
# (mynos-k6st: the dev image's i386 strand): ocamlopt, GNU as and ld, the native
# standard library (with Mynos, Num, unix, threads, str), the C start
# files and libraries, laid out for the card's /usr/local/ocaml:
#   bin/ocamlopt  bin/as  bin/ld  bin/tm   lib/ (OCaml)   c/ (C)
# then, in MyNOS:  /usr/local/ocaml/bin/ocamlopt prog.ml -o prog
# (the standard library is found in /usr/local/ocaml/lib; OCAMLLIB_NATIVE moves
# it: not OCAMLLIB, which MyNOS sets to the bytecode library).
#
# Usage: tools/build-toolchain-mynos.sh      (after tools/build-aarch64.sh)
#        ARCH=x86_64 tools/build-toolchain-mynos.sh  (after build-x86_64.sh)
#        ARCH=i386 tools/build-toolchain-mynos.sh    (after build-all.sh: the
#            i386's tree is the checkout; IMAGE: the dev image's name)
# Output: build/toolchain-ARCH/stage/ocaml. tools/make-sd-raspi.sh runs
# it for AArch64 and puts it on the card (TOOLCHAIN=0: not);
# tools/toolchain-to-disk.sh puts it on a disk image (x86-64's).
#
# The sources, downloaded once and checked (sums below): GNU binutils
# 2.44 (GPL v3: on the card the README says where its source is) and
# OCaml 5.5.2. binutils is built for aarch64-linux-musl with libmynos (a
# musl-gcc wrapper: binutils' configure empties LIBS); ocamlopt in a
# cross tree whose configuration names the card's paths (as, ld, the
# start files, the libraries), then linked native for MyNOS. About 15
# minutes the first time; then as, ld and ocamlopt are only relinked
# (libmynos may have changed).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
arch=${ARCH:-aarch64}
case $arch in
    aarch64) image=mynos-dev-aarch64 ;;
    x86_64) image=mynos-dev-x86_64 ;;
    i386) image=mynos-dev ;;
    *) echo "build-toolchain-mynos.sh: no native OCaml for $arch" >&2; exit 1 ;;
esac
image=${IMAGE:-$image}
tree=$root/build/$arch/tree platform=linux/amd64
[ $arch = i386 ] && tree=$root platform=linux/386
work=$root/build/toolchain-$arch
BINUTILS=binutils-2.44
BINUTILS_SUM=ce2017e059d63e67ddb9240e9d4ec49c2893605035cd60e92ad53177f4377237
OCAML=ocaml-5.5.2
OCAML_SUM=0b2fa96469edb7dd770afba8bcab72808ebb308fe5d3b9379f42d7956523fa86

for f in mynos-lib/lib/libmynos.a mynos-runtime/libmynosrt.a mynos-lib/ocaml/mynos.cmxa \
         third_party/num/nums.cmxa; do
    [ -f "$tree/$f" ] || { echo "build-toolchain-mynos.sh: no $tree/$f: tools/build-$arch.sh first" >&2; exit 1; }
done
mkdir -p "$work/src"
get() {                                 # name url sum
    if [ ! -f "$work/src/$1" ]; then
        echo "build-toolchain-mynos.sh: downloading $1" >&2
        curl -fsSL -o "$work/src/$1.part" "$2" && mv "$work/src/$1.part" "$work/src/$1"
    fi
    echo "$3  $work/src/$1" | sha256sum -c --quiet - ||
        { echo "build-toolchain-mynos.sh: $1: wrong sum" >&2; exit 1; }
}
get $BINUTILS.tar.xz https://ftp.gnu.org/gnu/binutils/$BINUTILS.tar.xz $BINUTILS_SUM
get $OCAML.tar.gz https://caml.inria.fr/pub/distrib/ocaml-5.5/$OCAML.tar.gz $OCAML_SUM
# unpacked here (the container has no xz)
[ -d "$work/$BINUTILS" ] || tar xJf "$work/src/$BINUTILS.tar.xz" -C "$work"
[ -d "$work/$OCAML" ] || tar xzf "$work/src/$OCAML.tar.gz" -C "$work"
cp "$root/tools/toolchain-mynos/tm.ml" "$root/tools/toolchain-mynos/README.TXT" "$work/"

exec podman run --rm --platform $platform -v "$tree:/mynos:Z" -v "$work:/w:Z" \
    -v "$root/tools/toolchain-mynos:/t:ro,Z" -v "$root/tools/containers/dev/ocaml-i386:/s:ro,Z" -w /w \
    -e BINUTILS=$BINUTILS -e OCAML=$OCAML -e ARCH=$arch $image sh /t/inside.sh
