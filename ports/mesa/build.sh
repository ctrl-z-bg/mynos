#!/bin/sh
# OpenGL for MyNOS's programs (ports/mesa, doc/decisions/gpu.md "render/1",
# mynos-rawl.13, .15): Mesa's OpenGL, OpenGL ES and EGL as
# shared libraries, over gpud (mynos_drm.c, in the place of libdrm); and
# libGL, GLX for X programs (VirtualGL, over the same Mesa; Xmynos has no
# GLX). Then glxgears (Mesa's demos', as it is) and tests/render's programs.
#
# Usage: ports/mesa/build.sh [ARCH]   (aarch64, the default: the Pis' V3D;
# x86_64: Ivy Bridge's GPU; else the processor draws)
# Needs that architecture's MyNOS built first (tools/build-ARCH.sh: its
# loader's libc) and ports/xlibs/build.sh ARCH (XLIBS: another place of its
# deps). The work, about 1 GB, is in build/mesa-ARCH; what goes on MyNOS,
# in its stage: lib, each library under its soname, for
# /usr/local/pkg/mesa/lib, and bin.
# JOBS: ninja's (8). FRESH=1 starts again from the tarballs.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-aarch64}
case $arch in x86_64|aarch64) ;; *) echo "build.sh: aarch64 or x86_64, not $arch" >&2; exit 2 ;; esac
tree=build/$arch/tree
[ -f $tree/loader/out/libc.mynos.2.so ] ||
    { echo "build.sh: no $tree/loader/out/libc.mynos.2.so: build MyNOS for $arch first" >&2; exit 1; }
w=build/mesa-$arch
src=build/mesa-src
mkdir -p $src $w
[ -n "${FRESH:-}" ] && podman unshare rm -rf "$PWD/$w" && mkdir -p $w
if [ -n "${XLIBS:-}" ]; then [ -d $w/xlibs ] || cp -r "$XLIBS" $w/xlibs
else
    [ -f build/xlibs-$arch/deps/lib/libX11.so ] || ports/xlibs/build.sh $arch
    [ -d $w/xlibs ] || cp -r build/xlibs-$arch/deps $w/xlibs
fi
grep -v '^#' ports/mesa/sources | while read -r dir url sha; do
    f=$src/${url##*/}
    [ -f "$f" ] || { curl -fsSL -o "$f.$$" "$url" && mv "$f.$$" "$f"; }
    echo "$sha  $f" | sha256sum -c --quiet
    # (.unpacked: the patch it was unpacked with; another one now: again, its
    # files' times now, so that all of it is built again)
    p=ports/mesa/patches/$dir.patch; [ -f $p ] || p=/dev/null
    cmp -s $p $w/$dir/.unpacked || {
        rm -rf "${w:?}/$dir"; mkdir $w/$dir
        tar xmf "$f" -C $w/$dir --strip-components=1
        [ $p = /dev/null ] || patch -s -p1 -d $w/$dir < $p
        cat $p > $w/$dir/.unpacked
    }
done
podman image exists mynos-mesa || tools/containers/build-image.sh mesa
tools/in-container.sh mesa sh ports/mesa/inside.sh $arch "${JOBS:-8}"
ls -l $w/stage/lib $w/stage/bin $w/tests
