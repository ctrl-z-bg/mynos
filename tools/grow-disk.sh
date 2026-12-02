#!/bin/sh
# A disk of MyNOS made larger, its files kept: a new FAT32 image of MB
# megabytes (a sparse file), everything of the old one copied into it
# with mtools (folders, hidden files: .sh_history, .keymap...), the old
# one kept beside it as DISK.old. MyNOS must not be running on it.
#
# Usage: tools/grow-disk.sh [DISK [MB]]     (system/disk.img, 256)
#   ARCH=x86_64 tools/grow-disk.sh          the x86-64 tree's disk
#   ARCH=aarch64 tools/grow-disk.sh         the AArch64 tree's
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
case ${ARCH:-i386} in
    x86_64|aarch64) default=$root/build/$ARCH/tree/system/disk.img ;;
    *) default=$root/system/disk.img ;;
esac
disk=${1:-$default}
mb=${2:-256}
[ -f "$disk" ] || { echo "grow-disk.sh: no $disk" >&2; exit 1; }
have=$(( $(stat -c %s "$disk") / 1048576 ))
[ "$mb" -gt "$have" ] || { echo "grow-disk.sh: $disk is $have MB already" >&2; exit 0; }
if pgrep -f "qemu-system.*$(basename "$disk")" >/dev/null 2>&1; then
    echo "grow-disk.sh: a QEMU seems to use $disk: stop MyNOS first" >&2; exit 1
fi
# mtools and mkfs.fat: the host's, else the dev container's (whose /tmp
# and this tree it sees at the same paths)
mt() {
    if command -v mcopy >/dev/null && command -v mkfs.fat >/dev/null; then "$@"
    else "$root/tools/in-container.sh" dev "$@"; fi
}
work=$(mktemp -d "${TMPDIR:-/tmp}/grow-disk.XXXXXX")
trap 'rm -rf "$work"' EXIT
new=$disk.new
rm -f "$new"
mt mkfs.fat -C -F 32 -n MYNOS "$new" $((mb * 1024)) >/dev/null
mkdir "$work/files"
# everything of the old disk, out ...
mt mcopy -s -n -m -i "$disk" "::/*" "$work/files/" 2>/dev/null || true
# ... and into the new one (the hidden files too)
n=0
for f in "$work/files"/* "$work/files"/.[!.]* "$work/files"/..?*; do
    [ -e "$f" ] || continue
    mt mcopy -s -n -m -i "$new" "$f" ::/
    n=$((n + 1))
done
mv "$disk" "$disk.old"
mv "$new" "$disk"
echo "grow-disk.sh: $disk is $mb MB now, $n entries copied; the old one is $disk.old"
