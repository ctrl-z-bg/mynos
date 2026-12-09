#!/bin/sh
# mg, the portable version of OpenBSD's Mg (github.com/ibara/mg): a small
# Emacs-like editor, for MyNOS (mynos-5irg's smaller sibling). Public
# domain, with BSD and ISC parts. Its own small curses and terminal
# database (--with-builtin-curses): the C library alone, libmynos's.
# Built with MyNOS's own compilers (the dev containers' musl-gcc), linked
# as MyNOS's programs (mynos.mk's flags).
#
# Usage: ports/mg/build.sh [ARCH]     (i386, the default; x86_64; aarch64)
# Needs that architecture's MyNOS built first. The program: build/mg-ARCH/mg.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-i386}
case $arch in
    i386)    tree=.;                  image=dev ;;
    x86_64)  tree=build/x86_64/tree;  image=dev-x86_64 ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64 ;;
    *) echo "build.sh: i386, x86_64 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: no $tree/mynos-lib/lib/libmynos.a: build MyNOS for $arch first" >&2; exit 1; }
v=mg-7.3
url=https://github.com/ibara/mg/releases/download/$v/$v.tar.gz
sha=1fd52feed9a96b93ef16c28ec4ff6cb25af85542ec949867bffaddee203d1e95
src=build/mg-src
w=build/mg-$arch
mkdir -p $src
[ -f $src/$v.tar.gz ] ||
    { curl -fsSL -o $src/$v.tar.gz.part "$url" && mv $src/$v.tar.gz.part $src/$v.tar.gz; }
echo "$sha  $src/$v.tar.gz" | sha256sum -c --quiet
rm -rf $w; mkdir -p $w
tar xf $src/$v.tar.gz -C $w
for p in ports/mg/patches/*.patch; do
    [ -f "$p" ] && patch -s -p1 -d $w/$v < "$p"
done
# mynos.mk's flags, and libmynos before musl's C library
ldflags="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls"
[ $arch = aarch64 ] || ldflags="$ldflags -Wl,-u,memcpy -Wl,-u,memmove"
tools/in-container.sh $image sh -c "cd $w/$v &&
  LDFLAGS='$ldflags -L/mynos/$tree/mynos-lib/lib' ./configure --cc=musl-gcc --cflags='-O2 -include /mynos/ports/mg/include/mynos-prelude.h -I/mynos/ports/mg/include -I/mynos/$tree/mynos-lib/include' \
     --enable-static --with-builtin-curses --prefix=/disk/pkg/mg > ../configure.log 2>&1 &&
  sed -i 's#-o \${PROG} \${OBJS} *-lutil#-o \${PROG} \${OBJS} -lmynos -lutil#' Makefile && grep -q -- '-lmynos' Makefile &&
  make -j4 > ../make.log 2>&1" || { tail -30 $w/configure.log $w/make.log 2>/dev/null; exit 1; }
cp $w/$v/mg $w/mg
ls -l $w/mg
