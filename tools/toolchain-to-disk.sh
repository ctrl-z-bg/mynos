#!/bin/sh
# The native compiler for use inside MyNOS (tools/build-toolchain-mynos.sh's
# build/toolchain-ARCH/stage/ocaml) copied onto a disk image as /usr/local/ocaml,
# the old one replaced: then, in MyNOS, pkg optimize NAME, or
# /usr/local/ocaml/bin/ocamlopt prog.ml -o prog (doc/decisions/ocaml-native.md).
# About 35 MB: a disk smaller than 256 MB is made 256 first
# (tools/grow-disk.sh, its files kept). MyNOS must not be running on it.
# The disk keeps the copied compiler's sum (/usr/local/ocaml/.sum): the same
# compiler is not copied again. tools/build-x86_64.sh and
# build-aarch64.sh run it after a whole build (BUILD=1: a disk in use
# is left as it is, said, not an error). (A Raspberry Pi's card gets it
# from tools/make-sd-raspi.sh.)
#
# Usage: ARCH=x86_64 tools/toolchain-to-disk.sh [DISK]
#   (default: build/ARCH/tree/system/disk.img)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
arch=${ARCH:-x86_64}
stage=$root/build/toolchain-$arch/stage/ocaml
disk=${1:-$root/build/$arch/tree/system/disk.img}
[ -d "$stage" ] || { echo "toolchain-to-disk.sh: no $stage: ARCH=$arch tools/build-toolchain-mynos.sh first" >&2; exit 1; }
[ -f "$disk" ] || { echo "toolchain-to-disk.sh: no $disk" >&2; exit 1; }
mt() {
    if command -v mcopy >/dev/null; then "$@"
    else "$root/tools/in-container.sh" dev "$@"; fi
}
# the compiler's sum: its files' names and contents
sum=$(cd "$stage" && find . -type f | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -c1-64)
if [ "$(mt mtype -i "$disk" ::/local/ocaml/.sum 2>/dev/null)" = "$sum" ]; then
    echo "toolchain-to-disk.sh: /usr/local/ocaml on $disk is this compiler already"
    exit 0
fi
if pgrep -f "qemu-system.*$(basename "$disk")" >/dev/null 2>&1; then
    if [ "${BUILD:-0}" = 1 ]; then
        echo "toolchain-to-disk.sh: a QEMU seems to use $disk: /usr/local/ocaml not brought up to date (tools/toolchain-to-disk.sh once MyNOS is stopped)" >&2
        exit 0
    fi
    echo "toolchain-to-disk.sh: a QEMU seems to use $disk: stop MyNOS first" >&2; exit 1
fi
if [ $(( $(stat -c %s "$disk") / 1048576 )) -lt 256 ]; then
    "$root/tools/grow-disk.sh" "$disk" 256
fi
need=$(du -sk "$stage" | cut -f1)
# (a disk made before mynos-ewyy.2 has no local/: made, so that the
# compiler goes where /usr/local is; the rest of such a disk is the old
# layout's, to make again: tools/disk-folders.sh, system/Makefile)
mt mmd -i "$disk" ::/local >/dev/null 2>&1 || true
mt mdeltree -i "$disk" ::/local/ocaml >/dev/null 2>&1 || true
if ! mt mcopy -s -o -i "$disk" "$stage" ::/local/ocaml; then
    echo "toolchain-to-disk.sh: it did not fit ($need KB): a larger disk (tools/grow-disk.sh)" >&2
    exit 1
fi
printf %s "$sum" > "$disk.sum"
mt mcopy -o -i "$disk" "$disk.sum" ::/local/ocaml/.sum
rm -f "$disk.sum"
echo "toolchain-to-disk.sh: /usr/local/ocaml on $disk ($need KB)"
