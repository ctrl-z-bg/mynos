#!/bin/sh
# The native compiler for use inside MyNOS (tools/build-toolchain-mynos.sh's
# build/toolchain-ARCH/stage/ocaml) copied onto a disk image as /disk/ocaml,
# the old one replaced: then, in MyNOS, pkg optimize NAME, or
# /disk/ocaml/bin/ocamlopt prog.ml -o prog (doc/decisions/ocaml-native.md).
# About 35 MB: a disk of 256 MB (tools/grow-disk.sh for an older one).
# MyNOS must not be running on it. (A Raspberry Pi's card gets it from
# tools/make-sd-raspi.sh.)
#
# Usage: ARCH=x86_64 tools/toolchain-to-disk.sh [DISK]
#   (default: build/x86_64/tree/system/disk.img)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
arch=${ARCH:-x86_64}
stage=$root/build/toolchain-$arch/stage/ocaml
disk=${1:-$root/build/$arch/tree/system/disk.img}
[ -d "$stage" ] || { echo "toolchain-to-disk.sh: no $stage: ARCH=$arch tools/build-toolchain-mynos.sh first" >&2; exit 1; }
[ -f "$disk" ] || { echo "toolchain-to-disk.sh: no $disk" >&2; exit 1; }
if pgrep -f "qemu-system.*$(basename "$disk")" >/dev/null 2>&1; then
    echo "toolchain-to-disk.sh: a QEMU seems to use $disk: stop MyNOS first" >&2; exit 1
fi
mt() {
    if command -v mcopy >/dev/null; then "$@"
    else "$root/tools/in-container.sh" dev "$@"; fi
}
need=$(du -sk "$stage" | cut -f1)
mt mdeltree -i "$disk" ::/ocaml >/dev/null 2>&1 || true
if ! mt mcopy -s -o -i "$disk" "$stage" ::/ocaml; then
    echo "toolchain-to-disk.sh: it did not fit ($need KB): a larger disk (tools/grow-disk.sh)" >&2
    exit 1
fi
echo "toolchain-to-disk.sh: /disk/ocaml on $disk ($need KB)"
