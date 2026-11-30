#!/bin/sh
# One musl-cross-make toolchain (tools/containers/dosbox): TARGET's gcc,
# g++, binutils and musl into /opt/cross, then its work removed.
set -eu
t=$1
# the work in /work, a volume of the host's (tools/containers/build-image.sh:
# its temporary directory), not in the image: GCC's build takes gigabytes
w=/work/mcm-$t
rm -rf $w
cp -r /src/mcm $w
mkdir -p /work/sources
ln -s /work/sources $w/sources         # downloaded once for every target
cat > $w/config.mak <<CFG
TARGET = $t
OUTPUT = /opt/cross
GCC_VER = 14.2.0
MUSL_VER = 1.2.5
BINUTILS_VER = 2.44
COMMON_CONFIG += --disable-nls CFLAGS="-O2" CXXFLAGS="-O2"
GCC_CONFIG += --enable-languages=c,c++ --disable-multilib --disable-libsanitizer
CFG
make -C $w -j"$(nproc)" >/tmp/mcm-$t.log 2>&1 || { tail -40 /tmp/mcm-$t.log; exit 1; }
make -C $w install >>/tmp/mcm-$t.log 2>&1 || { tail -40 /tmp/mcm-$t.log; exit 1; }
rm -rf $w /tmp/mcm-$t.log /work/sources/*.tmp
# without debugging sections: the image is smaller (the compilers with the
# host's strip, the target's libraries with the target's)
find /opt/cross/bin /opt/cross/libexec -type f -perm -u+x -exec strip {} + 2>/dev/null || true
find /opt/cross/$t /opt/cross/lib/gcc/$t -name '*.a' -exec /opt/cross/bin/$t-strip --strip-debug {} + 2>/dev/null || true
/opt/cross/bin/$t-g++ --version | head -1
