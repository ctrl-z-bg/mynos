#!/bin/sh
# ports/v8/build.sh's part in the mynos-dosbox container: node's configure
# (for its config.gypi: ICU with English's data, which V8 needs for a
# regular expression's \p{...}, Ariadne's prelude's and pages'; no
# inspector, static), then gyp's
# Makefiles for node.gyp and V8's d8.gyp, and only d8 built; then d8
# linked again for MyNOS.
# Usage: inside.sh ARCH TREE (TREE: where that architecture's MyNOS was
# built, relative to /mynos)
set -eu
arch=$1
tree=/mynos/$2
# (aarch64: cross-compiled; V8's tools that run during the build, torque
# and mksnapshot among them, made for the host, x86-64)
cross=
case $arch in
    x86_64) t=x86_64-linux-musl; cpu=x64 ;;
    aarch64) t=aarch64-linux-musl; cpu=arm64; cross=--cross-compiling ;;
esac
w=/mynos/build/v8-$arch
src=$w/node-v24.19.0
stage=$w/stage
export CC=$t-gcc CXX=$t-g++ AR=$t-ar RANLIB=$t-ranlib
h=x86_64-linux-musl
export CC_host=$h-gcc CXX_host=$h-g++ AR_host=$h-ar
mkdir -p $stage
cd $src
# (ICU's data: our selection, icu_mynos.json, in place of node's small one)
cmp -s /mynos/ports/v8/icu_mynos.json tools/icu/icu_small.json || cp /mynos/ports/v8/icu_mynos.json tools/icu/icu_small.json
if [ ! -f out/tools/v8_gypfiles/d8.target.mk ]; then
    ./configure --dest-cpu=$cpu --dest-os=linux $cross --fully-static --with-intl=small-icu \
        --without-inspector --without-npm --without-corepack \
        --without-node-snapshot --without-node-code-cache
    python3 tools/gyp_node.py -f make -Dtest_isolation_mode=noop -Dpython=python3 tools/v8_gypfiles/d8.gyp
fi
make -C out -j"${JOBS:-4}" BUILDTYPE=Release d8
cp out/Release/d8 $stage/d8
$t-strip -o $stage/d8.stripped $stage/d8

# d8 for MyNOS: make's own link command (gyp keeps it in d8.d), with
# MyNOS's program flags (mynos.mk: static, at 0x40000000, libmynos's
# stdio in place of musl's). By hand, not through make: LDFLAGS for make
# would link V8's build tools (torque, mksnapshot) for MyNOS too, and the
# build runs them here
d=out/Release/.deps$src/out/Release/d8.d
cmd=$(sed -n 's/^cmd_[^ ]* := //p' $d | head -1)
[ -n "$cmd" ] || { echo "inside.sh: no link command in $d" >&2; exit 1; }
cmd=$(printf '%s' "$cmd" | sed "s| -o $src/out/Release/d8 | -o $stage/d8-mynos |; s|-Wl,--end-group| -L$tree/mynos-lib/lib -lmynos -Wl,--end-group -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls|")
(cd out && eval "$cmd")
$t-strip $stage/d8-mynos
