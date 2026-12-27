#!/bin/sh
# Guitarix's LV2 plugins for MyNOS's Euterpe (doc/decisions/daw.md, LV2
# plugins): the effects guitarix installs for DAWs (its amps, cabinet,
# pedals, delays, reverbs, modulation...), their DSP only (each plugin's
# UI is a library of its own, X11's: not built). GPL (guitarix's
# COPYING). Built with musl's g++ (the mynos-dosbox container's cross
# compilers): Faust-generated C++, guitarix's bundled zita-convolver and
# zita-resampler, fftw3 (single precision, static, position-independent)
# under the convolver, Eigen's headers for the JCM800 preamps; libstdc++
# and libgcc_s shipped beside the bundles.
#
# Usage: ports/guitarix-lv2/build.sh [ARCH]     (x86_64, the default; aarch64; i386)
# What goes on MyNOS: build/guitarix-lv2-ARCH/stage/lv2 (a bundle a
# plugin, NAME.lv2), in /usr/local/pkg/guitarix-lv2/lv2 where Euterpe
# finds them.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64)  simd=--enable-sse2 ;;
    aarch64) simd=--enable-neon ;;
    i386)    simd=--enable-sse2 ;;          # (SSE2: a Pentium 4 or later; mynos-dchy.34)
    *) echo "build.sh: x86_64, aarch64 or i386, not $arch" >&2; exit 2 ;;
esac
commit=c18479644306d148985196336f1c291bcfaac632      # guitarix, 2026-12-04
gsha=296b78bd8ddbdb11e3c5306d5f479637bd9f0c03ed332896b140d99a12e6a458
fftw=fftw-3.3.11
fsha=5630c24cdeb33b131612f7eb4b1a9934234754f9f388ff8617458d0be6f239a1
eigen=eigen-3.4.0                                    # (the JCM800 preamps: header only, MPL 2.0)
esha=8586084f71f9bde545ee7fa6d00288b264a2b7ac3607b974e54d13e7162c1c72
src=build/guitarix-lv2-src
mkdir -p $src
gtgz=$src/guitarix-$(echo $commit | cut -c1-8).tar.gz
ftgz=$src/$fftw.tar.gz
[ -f $gtgz ] || { curl -fsSL -o $gtgz.part "https://github.com/brummer10/guitarix/archive/$commit.tar.gz" && mv $gtgz.part $gtgz; }
[ -f $ftgz ] || { curl -fsSL -o $ftgz.part "https://www.fftw.org/$fftw.tar.gz" && mv $ftgz.part $ftgz; }
echo "$gsha  $gtgz" | sha256sum -c --quiet
echo "$fsha  $ftgz" | sha256sum -c --quiet
etgz=$src/$eigen.tar.gz
[ -f $etgz ] || { curl -fsSL -o $etgz.part "https://gitlab.com/libeigen/eigen/-/archive/3.4.0/$eigen.tar.gz" && mv $etgz.part $etgz; }
echo "$esha  $etgz" | sha256sum -c --quiet
w=build/guitarix-lv2-$arch
rm -rf $w; mkdir -p $w/stage/lv2
g=guitarix-$commit
tar xzf $gtgz -C $w "$g/trunk/src/LV2" "$g/trunk/src/zita-convolver" "$g/trunk/src/zita-resampler-1.1.0" "$g/trunk/COPYING"
mv $w/$g $w/guitarix
tar xzf $ftgz -C $w
tar xzf $etgz -C $w $eigen/Eigen $eigen/unsupported $eigen/COPYING.MPL2 && mv $w/$eigen $w/eigen
# the LV2 headers: ports/lv2's (its sources file: the commit, the hash)
set -- $(grep '^lv2 ' ports/lv2/sources)
ltgz=build/lv2-src/lv2-$(echo $3 | cut -c1-8).tar.gz
mkdir -p build/lv2-src
[ -f $ltgz ] || { curl -fsSL -o $ltgz.part "https://github.com/$2/archive/$3.tar.gz" && mv $ltgz.part $ltgz; }
echo "$4  $ltgz" | sha256sum -c --quiet
tar xzf $ltgz -C $w && mv $w/lv2-$3 $w/lv2
# (guitarix includes them by their old paths: lv2/lv2plug.in/ns/ext/NAME/NAME.h,
# lv2/lv2plug.in/ns/lv2core/lv2.h; an installed LV2 links those, its sources do not)
for d in $w/lv2/include/lv2/*/; do
    n=$(basename $d)
    if [ $n = core ]; then t=$w/lv2compat/lv2/lv2plug.in/ns/lv2core; else t=$w/lv2compat/lv2/lv2plug.in/ns/ext/$n; fi
    mkdir -p $t && cp -r $d. $t/
    # (ui and units were under ns/extensions/)
    case $n in ui|units) mkdir -p $w/lv2compat/lv2/lv2plug.in/ns/extensions/$n && cp -r $d. $w/lv2compat/lv2/lv2plug.in/ns/extensions/$n/ ;; esac
done
: > $w/guitarix/trunk/config.h          # (gx_convolver.h asks for waf's; nothing in it is needed)
cp ports/guitarix-lv2/plugins.sh $w/
tools/in-container.sh dosbox sh -c "cd $w && sh plugins.sh $arch '$simd'" > $w/build.log 2>&1 ||
    { tail -30 $w/build.log; exit 1; }
grep -E '^(ok|FAIL)' $w/build.log | sed -n '1,200p' | awk '{print $1}' | sort | uniq -c
grep '^FAIL' $w/build.log || true
du -sh $w/stage/lv2
