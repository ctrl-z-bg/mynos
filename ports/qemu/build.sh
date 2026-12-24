#!/bin/sh
# QEMU 11.2.0 for MyNOS (ports/qemu, doc/decisions/qemu.md, mynos-2hbb):
# its sources and its libraries' (GLib, pixman, PCRE2, libffi, zlib,
# libslirp), fetched (versions and hashes fixed here), built in the
# mynos-dosbox container (musl's gcc, static) and linked with libmynos at
# 0x40000000, as MyNOS's C programs: qemu-system-x86_64 and qemu-img.
#
# Usage: ports/qemu/build.sh [ARCH]     (x86_64, the default; aarch64: QEMU
#                                       has no 32-bit hosts since 11.0)
# Needs that architecture's MyNOS built first (tools/build-x86_64.sh,
# tools/build-aarch64.sh: libmynos and its headers).
# The work is in build/qemu-ARCH, what the package takes in
# build/qemu-ARCH/stage. To start again from the tarballs: remove
# build/qemu-ARCH first (podman unshare: files made in the container).
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64|aarch64) tree=build/$arch/tree ;;
    *) echo "build.sh: x86_64 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: no $tree/mynos-lib/lib/libmynos.a: build MyNOS for $arch first" >&2; exit 1; }
w=build/qemu-$arch
src=build/qemu-src
mkdir -p $src $w

fetch() {   # url file sha256 [another: the same files, packed again]
    [ -f "$src/$2" ] || { curl -fsSL -o "$src/$2.$$" "$1" && mv "$src/$2.$$" "$src/$2"; }
    [ -n "${4:-}" ] && echo "$4  $src/$2" | sha256sum -c --status ||
        echo "$3  $src/$2" | sha256sum -c --quiet
}
unpack() {  # file folder [patch]
    if [ ! -f "$w/$2/.unpacked" ]; then
        mkdir "$w/$2" || { echo "build.sh: $w/$2 is half unpacked: remove it" >&2; exit 1; }
        tar xf "$src/$1" -C "$w/$2" --strip-components=1
        : > "$w/$2/.unpacked"
    fi
    # .unpacked: the patch applied; another now: that one out, this one in
    [ -z "${3:-}" ] || cmp -s "ports/qemu/patches/$3" "$w/$2/.unpacked" || {
        [ ! -s "$w/$2/.unpacked" ] || patch -s -R -p1 -d "$w/$2" < "$w/$2/.unpacked"
        : > "$w/$2/.unpacked"
        patch -s -p1 -d "$w/$2" < "ports/qemu/patches/$3"
        cp "ports/qemu/patches/$3" "$w/$2/.unpacked"
    }
}
fetch https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.gz zlib-1.3.1.tar.gz 9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23
fetch https://github.com/libffi/libffi/releases/download/v3.4.6/libffi-3.4.6.tar.gz libffi-3.4.6.tar.gz b0dea9df23c863a7a50e825440f3ebffabd65df1497108e5d437747843895a4e
fetch https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.44/pcre2-10.44.tar.gz pcre2-10.44.tar.gz 86b9cb0aa3bcb7994faa88018292bc704cdbb708e785f7c74352ff6ea7d3175b
fetch https://download.gnome.org/sources/glib/2.82/glib-2.82.5.tar.xz glib-2.82.5.tar.xz 05c2031f9bdf6b5aba7a06ca84f0b4aced28b19bf1b50c6ab25cc675277cbc3f
fetch https://cairographics.org/releases/pixman-0.44.2.tar.gz pixman-0.44.2.tar.gz 6349061ce1a338ab6952b92194d1b0377472244208d47ff25bef86fc71973466
# (GitLab packs it when asked: since 2026-12-23 with bzip2, the same files)
fetch https://gitlab.freedesktop.org/slirp/libslirp/-/archive/v4.9.1/libslirp-v4.9.1.tar.gz libslirp-4.9.1.tar.gz 3970542143b7c11e6a09a4d2b50f30a133473c41f15ed0bdcc3b7a1c450d9a5c 3caff6e2de445f4995629d4929c55419f661b2b1d14f12481e155a71c1e8f811
fetch https://download.qemu.org/qemu-11.2.0.tar.xz qemu-11.2.0.tar.xz baae6eac4a6dbeffaff194e23f0fe7f72514480071bb2d0f0e9b70c3b4aaded5
unpack zlib-1.3.1.tar.gz zlib
unpack libffi-3.4.6.tar.gz libffi
unpack pcre2-10.44.tar.gz pcre2
unpack glib-2.82.5.tar.xz glib
unpack pixman-0.44.2.tar.gz pixman
unpack libslirp-4.9.1.tar.gz libslirp libslirp-mynos.patch
unpack qemu-11.2.0.tar.xz qemu qemu-mynos.patch
# MyNOS's display, sound and USB (files of their own: a change is built again)
cmp -s ports/qemu/src/mynos.c $w/qemu/ui/mynos.c || cp ports/qemu/src/mynos.c $w/qemu/ui/
cmp -s ports/qemu/src/host-mynos.c $w/qemu/hw/usb/host-mynos.c || cp ports/qemu/src/host-mynos.c $w/qemu/hw/usb/
cmp -s ports/qemu/src/mynosaudio.c $w/qemu/audio/mynosaudio.c || cp ports/qemu/src/mynosaudio.c $w/qemu/audio/

tools/in-container.sh dosbox sh ports/qemu/inside.sh "$arch" "$tree"
du -sh $w/stage; ls -l $w/stage/bin
