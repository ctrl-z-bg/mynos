#!/bin/sh
# GNU make 4.4.1 for MyNOS (MyNOX 1, mynos-7wqy.4; doc/decisions/
# mynox-toolchain.md). GPL 3: its sources fetched from ftp.gnu.org and
# their hash checked, never kept here. Built with MyNOS's compilers (the
# dev containers' musl-gcc, libmynos), configured as a cross build.
#
# Usage: ports/make/build.sh [ARCH]     (x86_64, the default; i386; aarch64)
# Output: build/make-ARCH/root/usr/bin/make (tools/build-mynox.sh puts it on
# MyNOX's RAM disk)
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64) tree=build/x86_64/tree; image=dev-x86_64; host=x86_64-linux-musl ;;
    i386)   tree=.;                 image=dev;        host=i386-linux-musl ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64; host=aarch64-linux-musl ;;
    *) echo "build.sh: x86_64, i386 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: build MyNOS (at least libmynos) for $arch first" >&2; exit 1; }
v=4.4.1
src=build/make-src
w=build/make-$arch
mkdir -p $src
[ -f $src/make-$v.tar.gz ] || {
    curl -fsSL -o $src/make-$v.tar.gz.part https://ftp.gnu.org/gnu/make/make-$v.tar.gz
    mv $src/make-$v.tar.gz.part $src/make-$v.tar.gz; }
echo "dd16fb1d67bfab79a72f5e8390735c49e3e8e70b4945a15ab1f81ddb78658fb3  $src/make-$v.tar.gz" | sha256sum -c --quiet
rm -rf $w; mkdir -p $w/b $w/root/usr/bin
tar -xzf $src/make-$v.tar.gz -C $w/b --strip-components=1
tools/in-container.sh $image sh -euc "
  T=/mynos/$tree; W=/mynos/$w; K=\$W/.kh
  . /mynos/ports/target.sh
  cd \$W/b
  ./configure --host=$host --disable-nls --without-guile --disable-load \
    AR=\$TARGET_AR RANLIB=\$TARGET_RANLIB CC=\"\$TARGET_CC\" CPPFLAGS=\"\$TARGET_CPPFLAGS\" LDFLAGS=\"\$TARGET_LDFLAGS\" LIBS=\"\$TARGET_LIBS\" > ../configure.log 2>&1
  make -j6 > ../make.log 2>&1
  \$TARGET_STRIP make
  cp make \$W/root/usr/bin/make
" || { tail -n 20 $w/configure.log $w/make.log 2>/dev/null; exit 1; }
ls -l $w/root/usr/bin/make
