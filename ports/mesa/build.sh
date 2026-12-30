#!/bin/sh
# Mesa's OpenGL ES and EGL for MyNOS's programs (ports/mesa,
# doc/decisions/gpu.md "render/1", mynos-rawl.8): its driver for the Pis'
# V3D, unmodified, static, over gpud (mynos_drm.c, in the place of
# libdrm); then tests/render's programs, linked with it (link.sh).
#
# Usage: ports/mesa/build.sh     (AArch64 only: the V3D's machines)
# Needs MyNOS for AArch64 built first (tools/build-aarch64.sh). The work,
# about 1 GB, is in build/mesa-aarch64; the programs in its out/.
# JOBS: ninja's (8). FRESH=1 starts again from the tarballs.
set -eu
cd "$(dirname "$0")/../.."
tree=build/aarch64/tree
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: no $tree/mynos-lib/lib/libmynos.a: build MyNOS for aarch64 first" >&2; exit 1; }
w=build/mesa-aarch64
src=build/mesa-src
me=mesa-26.3.3
me_url=https://archive.mesa3d.org/$me.tar.xz
me_sha=36d5dd6f96244ceb3ab27e93cd20da63c8c57800151d032955d4d7adc81df025
dr=libdrm-2.4.133
dr_url=https://dri.freedesktop.org/libdrm/$dr.tar.xz
dr_sha=fc68f9d0ba2ea63c9432a299e14fea09fad7a8a66e8039fcd7802ca59f77b4f5

mkdir -p $src $w/out
[ -n "${FRESH:-}" ] && rm -rf $w/$me $w/$dr $w/inst $w/b-drm $w/b-gl
fetch() {   # url file sha256
    [ -f "$src/$2" ] ||
        { curl -fsSL -o "$src/$2.part" "$1" && mv "$src/$2.part" "$src/$2"; }
    echo "$3  $src/$2" | sha256sum -c --quiet
}
fetch $me_url $me.tar.xz $me_sha
fetch $dr_url $dr.tar.xz $dr_sha
[ -d $w/$me ] || tar xf $src/$me.tar.xz -C $w
[ -d $w/$dr ] || tar xf $src/$dr.tar.xz -C $w
podman image exists mynos-mesa || tools/containers/build-image.sh mesa
tools/in-container.sh mesa sh ports/mesa/inside.sh $me $dr "${JOBS:-8}"
ls -l $w/out
