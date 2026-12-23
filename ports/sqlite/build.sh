#!/bin/sh
# SQLite 3.55.0 for MyNOS, its sources as released (no patch). Public
# domain. Built with MyNOS's own compilers (the dev containers' musl-gcc),
# linked as MyNOS's programs.
#
# Usage: ports/sqlite/build.sh [ARCH]     (i386, the default; x86_64; aarch64)
# Needs that architecture's MyNOS built first. In build/sqlite-ARCH:
#   sqlite3                  its shell, static
#   dyn/sqlite3, dyn/libsqlite3.so.0, dyn/series.so   the shell on a shared
#                            library, and an extension it loads (dlopen)
#   speedtest1, mptester, threadtest3   SQLite's own C test programs
#   killtest                 ours (test/killtest.c): writers killed
# ports/sqlite/test.sh runs them.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-i386}
case $arch in
    i386)    tree=.;                  image=dev ;;
    x86_64)  tree=build/x86_64/tree;  image=dev-x86_64 ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64 ;;
    *) echo "build.sh: i386, x86_64 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] && [ -f $tree/loader/out/libc.mynos.2.so ] ||
    { echo "build.sh: build MyNOS for $arch first" >&2; exit 1; }
n=3550000
src=build/sqlite-src
w=build/sqlite-$arch
mkdir -p $src
fetch() {   # NAME SHA256
    [ -f $src/$1.zip ] ||
        { curl -fsSL -o $src/$1.zip.part "https://sqlite.org/2026/$1.zip" && mv $src/$1.zip.part $src/$1.zip; }
    echo "$2  $src/$1.zip" | sha256sum -c --quiet
    [ -d $src/$1 ] || unzip -q $src/$1.zip -d $src
}
# (the library in one file; the whole sources, for the test programs)
fetch sqlite-amalgamation-$n c3408626159420e3096ff78825648787eb92e3e1250ecbae1ea096cfeb1fd782
fetch sqlite-src-$n 253298b330bb5c78035db3334610b7aad3f03f92f6079a667ab22d58e3c91a8f
rm -rf $w; mkdir -p $w/dyn
cp ports/sqlite/Makefile $w/Makefile
strip=strip; [ $arch = aarch64 ] && strip=aarch64-linux-gnu-strip   # (a cross compiler)
tools/in-container.sh $image make -s STRIP=$strip -j6 -C $w TOP=/mynos/$tree \
    A=/mynos/$src/sqlite-amalgamation-$n S=/mynos/$src/sqlite-src-$n P=/mynos/ports/sqlite > $w.log 2>&1 ||
    { tail -40 $w.log; exit 1; }
ls -l $w $w/dyn | grep -v '\.o$'
