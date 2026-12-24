#!/bin/sh
# BusyBox 1.38.0 for MyNOS, its sources as released. GPL version 2: the
# sources are fetched from busybox.net and their hash checked, never kept
# in this repository. Built with MyNOS's own compilers (the dev
# containers' musl-gcc), linked as MyNOS's programs, with libmynos.
#
# Usage: ports/busybox/build.sh [ARCH]     (x86_64, the default; i386; aarch64;
#        linux: the same BusyBox for Linux, x86-64, musl, static, to compare
#        with MyNOX: tools/configure-time.sh)
# Needs that architecture's libmynos built first. In build/busybox-ARCH:
#   busybox          the program, static; busybox.links, its applets
#   .config          the configuration it was built with (ports/busybox/config
#                    over BusyBox's defconfig)
# ports/busybox/test.sh runs BusyBox's own testsuite in MyNOS.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    i386)    tree=.;                  image=dev ;;
    x86_64)  tree=build/x86_64/tree;  image=dev-x86_64 ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64 ;;
    linux)   tree=;                   image=dev-x86_64 ;;
    *) echo "build.sh: i386, x86_64, aarch64 or linux, not $arch" >&2; exit 2 ;;
esac
[ $arch = linux ] || [ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: build MyNOS (at least libmynos) for $arch first" >&2; exit 1; }
v=1.38.0
src=build/busybox-src
w=build/busybox-$arch
mkdir -p $src
[ -f $src/busybox-$v.tar.bz2 ] || {
    curl -fsSL -o $src/busybox-$v.tar.bz2.part https://busybox.net/downloads/busybox-$v.tar.bz2
    mv $src/busybox-$v.tar.bz2.part $src/busybox-$v.tar.bz2; }
echo "34f9ea6ff8636f2c9241153b9114eefa9e65674a45318ae1ef95bb5f31c53bb2  $src/busybox-$v.tar.bz2" | sha256sum -c --quiet
[ -d $src/busybox-$v ] || tar -xjf $src/busybox-$v.tar.bz2 -C $src
# (bzip2's, for the build alone: BSD-like licence)
bv=1.0.8
[ -f $src/bzip2-$bv.tar.gz ] || {
    curl -fsSL -o $src/bzip2-$bv.tar.gz.part https://sourceware.org/pub/bzip2/bzip2-$bv.tar.gz
    mv $src/bzip2-$bv.tar.gz.part $src/bzip2-$bv.tar.gz; }
echo "ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269  $src/bzip2-$bv.tar.gz" | sha256sum -c --quiet
[ -d $src/bzip2-$bv ] || tar -xzf $src/bzip2-$bv.tar.gz -C $src
mkdir -p $w
# (MyNOS's side, ports/target.sh: the compiler and its flags. BusyBox's:
# out of its sources' tree, O=; the configuration, defconfig, then ours over
# it, then oldconfig's answers for what ours does not say)
tools/in-container.sh $image sh -euc "
  T=/mynos/$tree; S=/mynos/$src/busybox-$v; W=/mynos/$w; K=\$W/.kh
  if [ $arch = linux ]; then
    # (Linux's: musl's compiler as it is, its headers, static)
    mkdir -p \$K; for d in linux asm-generic mtd; do ln -sfn /usr/include/\$d \$K/\$d; done
    ln -sfn /usr/include/x86_64-linux-gnu/asm \$K/asm
    TARGET_CC=musl-gcc TARGET_CPPFLAGS=\"-idirafter \$K\" TARGET_LDFLAGS=-static TARGET_LIBS= TARGET_STRIP=strip
  else
    . /mynos/ports/target.sh
  fi
  # (bzip2, which BusyBox's build asks for always, to pack its usage
  # texts and its configuration, and the containers have not: built here,
  # for the container, from its sources)
  mkdir -p \$W/.tools
  B=/mynos/$src/bzip2-$bv
  [ -x \$W/.tools/bzip2 ] || (cd \$B && cc -O2 -o \$W/.tools/bzip2 bzip2.c blocksort.c huffman.c crctable.c randtable.c compress.c decompress.c bzlib.c)
  PATH=\$W/.tools:\$PATH
  # (BusyBox's own tools, built for the container: in the i386's, with
  # large files, else a disk of large inode numbers stops them, EOVERFLOW)
  H=-D_FILE_OFFSET_BITS=64
  cd \$S
  make -s O=\$W HOSTCFLAGS=\$H defconfig > /dev/null
  cd \$W
  sh /mynos/ports/busybox/configure.sh .config /mynos/ports/busybox/config
  yes '' | make -s HOSTCFLAGS=\$H oldconfig > /dev/null
  # (linked again each time: its Makefile does not know libmynos changed)
  rm -f busybox busybox_unstripped
  make -j6 HOSTCFLAGS=\$H CC=\"\$TARGET_CC\" STRIP=\$TARGET_STRIP EXTRA_CFLAGS=\"\$TARGET_CPPFLAGS\" \
    EXTRA_LDFLAGS=\"\$TARGET_LDFLAGS\" CONFIG_EXTRA_LDLIBS=\"\${TARGET_LIBS#-l}\" busybox busybox.links" > $w.log 2>&1 ||
    { grep -a 'error\|Error' $w.log | head -40; exit 1; }
ls -l $w/busybox
