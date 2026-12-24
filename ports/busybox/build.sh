#!/bin/sh
# BusyBox 1.38.0 for MyNOS, its sources as released. GPL version 2: the
# sources are fetched from busybox.net and their hash checked, never kept
# in this repository. Built with MyNOS's own compilers (the dev
# containers' musl-gcc), linked as MyNOS's programs, with libmynos.
#
# Usage: ports/busybox/build.sh [ARCH]     (x86_64, the default; i386; aarch64)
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
    *) echo "build.sh: i386, x86_64 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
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
mkdir -p $w
# (MyNOS's side, ports/target.sh: the compiler and its flags. BusyBox's:
# out of its sources' tree, O=; the configuration, defconfig, then ours over
# it, then oldconfig's answers for what ours does not say)
tools/in-container.sh $image sh -euc "
  T=/mynos/$tree; S=/mynos/$src/busybox-$v; W=/mynos/$w; K=\$W/.kh
  . /mynos/ports/target.sh
  # (bzip2, which BusyBox's build asks for always, to pack its usage
  # texts and its configuration: Python's, the container has no other)
  mkdir -p \$W/.tools
  printf '%s\\n' '#!/bin/sh' 'exec python3 -c \"import bz2, sys; sys.stdout.buffer.write(bz2.compress(sys.stdin.buffer.read()))\"' > \$W/.tools/bzip2
  chmod +x \$W/.tools/bzip2; PATH=\$W/.tools:\$PATH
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
