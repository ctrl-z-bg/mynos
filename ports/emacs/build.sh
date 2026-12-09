#!/bin/sh
# GNU Emacs 31.1 for MyNOS (ports/emacs, mynos-5irg): in a terminal, its
# Lisp and its packages as they are. Its sources and ncurses' fetched
# (versions and hashes fixed here; Emacs's also signed: GNU's keyring),
# built in the mynos-dosbox container (musl-cross-make's gcc, static).
#
# Emacs runs itself while it is built (to compile its Lisp), which a cross
# build cannot do for MyNOS. musl's compilers make static Linux programs
# the container runs, so Emacs is built for Linux first, then its objects
# linked again with libmynos, as MyNOS's programs. No dump (pdumper):
# Emacs loads its Lisp at each start (its .elc files, the same everywhere).
#
# Usage: ports/emacs/build.sh [ARCH]     (x86_64, the default)
# Needs that architecture's MyNOS built first (tools/build-x86_64.sh). The
# work is in build/emacs-ARCH; what goes on MyNOS in build/emacs-ARCH/stage.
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
w=build/emacs-$arch
src=build/emacs-src

em=emacs-31.1
em_url=https://ftp.gnu.org/gnu/emacs/$em.tar.xz
em_sha=1da5790d9580c81932b5bf700633114468da7b3412d69faa767daebf974f4586
nc=ncurses-6.5
nc_url=https://ftp.gnu.org/gnu/ncurses/$nc.tar.gz
nc_sha=136d91bc269a9a5785e5f9e980bc76ab57428f604ce3e5a5a90cebc767971cc6

mkdir -p $src $w
[ -n "${FRESH:-}" ] && rm -rf $w

fetch() {   # url file sha256
    [ -f "$src/$2" ] ||
        { curl -fsSL -o "$src/$2.part" "$1" && mv "$src/$2.part" "$src/$2"; }
    echo "$3  $src/$2" | sha256sum -c --quiet
}
fetch $em_url $em.tar.xz $em_sha
fetch $nc_url $nc.tar.gz $nc_sha
[ -d $w/$nc ] || tar xf $src/$nc.tar.gz -C $w
if [ ! -d $w/$em ]; then
    tar xf $src/$em.tar.xz -C $w
    for p in ports/emacs/patches/*.patch; do
        [ -f "$p" ] && patch -s -p1 -d $w/$em < "$p"
    done
fi
podman image exists mynos-dosbox || tools/containers/build-image.sh dosbox
tools/in-container.sh dosbox sh ports/emacs/inside.sh "$arch" "$tree"
ls -l $w/stage/disk/pkg/emacs/bin/emacs.mynos
