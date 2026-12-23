#!/bin/sh
# QEmacs (Quick Emacs) for MyNOS (mynos-gk8b): an Emacs in the Terminal
# window, Emacs's keys, syntax highlighting for some 55 languages (OCaml,
# C...) and Zeta's (ports/qemacs/files/zeta.c). MIT licence. Built with
# MyNOS's own compilers (the dev containers' musl-gcc), linked as MyNOS's
# programs; the terminal version only (no X11, HTML, PNG, plugins).
# patches/: two upstream bugs (TERM unset, descriptors past 256), README.
#
# Usage: ports/qemacs/build.sh [ARCH]     (x86_64, the default; i386; aarch64)
# Needs that architecture's MyNOS built first. What goes on MyNOS:
# build/qemacs-ARCH/stage/usr/local/pkg/qemacs (bin/qe, share/qe).
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    i386)    tree=.;                  image=dev ;;
    x86_64)  tree=build/x86_64/tree;  image=dev-x86_64 ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64 ;;
    *) echo "build.sh: i386, x86_64 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: no $tree/mynos-lib/lib/libmynos.a: build MyNOS for $arch first" >&2; exit 1; }
commit=9108e9dd9854c935a2f8c1cfec8b8487a5d62265      # 2026-12-09, 6.5.2
url=https://github.com/qemacs/qemacs/archive/$commit.tar.gz
sha=4c95c73b1adf66872537ba6a03e1c7c10ae013000fa0a822d8acd4c6d8d17935
src=build/qemacs-src
tgz=$src/qemacs-$(echo $commit | cut -c1-8).tar.gz
w=build/qemacs-$arch
mkdir -p $src
[ -f $tgz ] || { curl -fsSL -o $tgz.part "$url" && mv $tgz.part $tgz; }
echo "$sha  $tgz" | sha256sum -c --quiet
rm -rf $w; mkdir -p $w
tar xzf $tgz -C $w
mv $w/qemacs-$commit $w/qemacs
for p in ports/qemacs/patches/*.patch; do
    [ -f "$p" ] && patch -s -p1 -d $w/qemacs < "$p"
done
# MyNOS's own mode: Zeta (ports/qemacs/files/zeta.c), compiled in
cp ports/qemacs/files/zeta.c $w/qemacs/lang/zeta.c
sed -i 's|lang/hare.o      \$(EXTRA_MODES)|lang/hare.o      lang/zeta.o $(EXTRA_MODES)|' $w/qemacs/Makefile
grep -q 'lang/zeta.o' $w/qemacs/Makefile || { echo "build.sh: lang/zeta.o not in the Makefile" >&2; exit 1; }
# mynos.mk's flags; libmynos before musl's C library, at the link only
ldflags="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls"
[ $arch = aarch64 ] || ldflags="$ldflags -Wl,-u,memcpy -Wl,-u,memmove"
tools/in-container.sh $image sh -c "cd $w/qemacs &&
  ./configure --prefix=/usr/local/pkg/qemacs --cc=musl-gcc --host-cc=gcc \
     --disable-x11 --disable-html --disable-png --disable-plugins --disable-ffmpeg \
     --disable-tiny > ../configure.log 2>&1 &&
  make -j4 qe LDFLAGS='$ldflags -L/mynos/$tree/mynos-lib/lib' EXTRALIBS='-lmynos -lm' > ../make.log 2>&1" ||
    { tail -30 $w/configure.log $w/make.log 2>/dev/null; exit 1; }
mkdir -p $w/stage/usr/local/pkg/qemacs/bin
cp $w/qemacs/qe $w/stage/usr/local/pkg/qemacs/bin/qe
ls -l $w/stage/usr/local/pkg/qemacs/bin/
