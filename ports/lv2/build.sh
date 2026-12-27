#!/bin/sh
# LV2 for MyNOS's Euterpe (doc/decisions/daw.md, LV2 plugins): lv2host,
# the process each LV2 plugin runs in, with lilv and its libraries
# (ports/lv2/sources: commits and hashes fixed) inside it, built with
# MyNOS's dynamic toolchain.
#
# Usage: ports/lv2/build.sh [ARCH]     (x86_64, the default; aarch64; i386)
# Needs that architecture's MyNOS built first (its loader). What goes on
# MyNOS: lv2host, built in the tree (ports/lv2/lv2host, which Euterpe's
# native package takes: packages/euterpe/spec, NATIVE_EXTRA); a copy in
# build/lv2-ARCH.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64)  tree=build/x86_64/tree;  image=dev-x86_64;  strip=strip ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64; strip=aarch64-linux-gnu-strip ;;
    i386)    tree=.;                  image=dev;          strip=strip ;;     # (the euterpe-hosts package)
    *) echo "build.sh: x86_64, aarch64 or i386, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/loader/out/libc.mynos.2.so ] ||
    { echo "build.sh: no $tree/loader/out/libc.mynos.2.so: build MyNOS for $arch first" >&2; exit 1; }
src=build/lv2-src
mkdir -p $src
rm -rf $tree/ports/lv2/ext; mkdir -p $tree/ports/lv2/ext
[ $tree = . ] || cp -r ports/lv2/. $tree/ports/lv2/
grep -v '^#' ports/lv2/sources | while read -r name repo commit sha; do
    [ -n "$name" ] || continue
    tgz=$src/$name-$(echo $commit | cut -c1-8).tar.gz
    [ -f $tgz ] || { curl -fsSL -o $tgz.part "https://github.com/$repo/archive/$commit.tar.gz" && mv $tgz.part $tgz; }
    echo "$sha  $tgz" | sha256sum -c --quiet
    tar xzf $tgz -C $tree/ports/lv2/ext
    mv $tree/ports/lv2/ext/$name-$commit $tree/ports/lv2/ext/$name
done
w=build/lv2-$arch
rm -rf $w; mkdir -p $w
tools/in-container.sh $image sh -c "cd $tree/ports/lv2 && make clean >/dev/null && make -j8 STRIP=$strip" > $w/make.log 2>&1 ||
    { grep -E 'error|Error' $w/make.log | head -20; tail -5 $w/make.log; exit 1; }
cp $tree/ports/lv2/lv2host $w/lv2host
ls -l $w/lv2host
