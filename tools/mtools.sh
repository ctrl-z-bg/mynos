#!/bin/sh
# A program of mtools or mkfs.fat: this machine's, else the dev
# container's. The container sees this tree as its own folder (/mynos, where
# it starts), so the paths under the tree are given from there; a file
# outside the tree it cannot see: an error, not a disk half written.
#
# Usage: tools/mtools.sh mcopy|mmd|mkfs.fat... ARGUMENTS
#   MTOOLS=container   the container's all the same (to try this script)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
if [ "${MTOOLS:-}" != container ] &&
   command -v mcopy >/dev/null && command -v mkfs.fat >/dev/null; then
    exec "$@"
fi
n=$#
while [ $n -gt 0 ]; do
    a=$1; shift; n=$((n - 1))
    case $a in
        "$root"/*) a=${a#"$root"/} ;;
        /*) if [ -e "${a%@@*}" ]; then
                echo "mtools.sh: $a is outside $root, which is all the container sees" >&2; exit 1
            fi ;;
    esac
    set -- "$@" "$a"
done
cd "$root"
exec tools/in-container.sh dev "$@" </dev/null
