#!/bin/sh
# V8 for MyNOS (ports/v8; mynos-85zk.6, mynos-85zk.7: jsd on V8): V8 13.6
# as node 24.19.0 carries it (deps/v8, with node's gyp files: GCC and make,
# no GN or Chromium's clang), fetched (version and hash fixed here), built
# in the mynos-dosbox container (musl-cross-make's GCC 14.2, musl 1.2.5,
# static). V8's shell, d8, twice from the same objects: for Linux
# (static: it runs on the host, to check the build against node's own
# V8) and for MyNOS (as MyNOS's programs: at 0x40000000, with libmynos),
# which runs on the kernel's address-space regions (mynos-85zk.2).
#
# Usage: ports/v8/build.sh [ARCH]      (x86_64, the default, or aarch64,
# the Raspberry Pis: cross-compiled, V8's build tools made for the host;
# MyNOS built for it first: build/ARCH/tree's libmynos)
# The work is in build/v8-ARCH; in build/v8-ARCH/stage, d8 (Linux),
# d8-mynos, and jsd-v8 (jsd on V8, for MyNOS; jsd-v8.full unstripped). FRESH=1 starts again from the tarball. JOBS: make's jobs (4).
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64) tree=build/x86_64/tree ;;
    aarch64) tree=build/aarch64/tree ;;
    *) echo "build.sh: x86_64 or aarch64, not $arch" >&2; exit 2 ;;
esac
w=build/v8-$arch
nd=node-v24.19.0
nd_url=https://nodejs.org/dist/v24.19.0/$nd.tar.xz
nd_sha=f6d95e10a0431ee1067fc6aabe9f762908b4716dd35324e1ddb4b1466b76659f

mkdir -p build/v8-src $w
[ -n "${FRESH:-}" ] && rm -rf $w/$nd $w/stage
[ -f build/v8-src/$nd.tar.xz ] ||
    { curl -fsSL -o build/v8-src/$nd.tar.xz.part $nd_url && mv build/v8-src/$nd.tar.xz.part build/v8-src/$nd.tar.xz; }
echo "$nd_sha  build/v8-src/$nd.tar.xz" | sha256sum -c --quiet
if [ ! -d $w/$nd ]; then
    tar xJf build/v8-src/$nd.tar.xz -C $w
    for p in ports/v8/patches/*.patch; do
        [ -f "$p" ] && patch -s -p1 -d $w/$nd < "$p"
    done
fi

podman image exists mynos-dosbox || tools/containers/build-image.sh dosbox
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: no $tree/mynos-lib/lib/libmynos.a: build MyNOS for $arch first" >&2; exit 1; }
tools/in-container.sh dosbox sh ports/v8/inside.sh "$arch" "$tree"
# jsd on V8 (services/js/jsd-v8.cc), against that V8
tools/in-container.sh dosbox sh ports/v8/jsd-inside.sh "$arch" "$tree"
ls -l $w/stage/
