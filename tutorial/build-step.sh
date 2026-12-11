#!/bin/sh
# Build the kernel of the tutorial's steps 1 to N, in tutorial/out/stepN
# (or tutorial/out/stepN-BUG): the files of those steps (tutorial/steps),
# the code of later steps taken out of them (between "@step TAG" and
# "@end"), and stubs for what the later steps write (compile-step.sh).
# With BUG, tutorial/bugs/BUG.patch is applied to that code first: a bug
# hunt (tutorial/bugs/BUG.md). From step 6, the kernel also starts
# programs (tutorial/modules, tutorial/programs), built in OUT/programs.
#
# Your own files: a file you write, in tutorial/mine/ at the same path as
# in mynos-core/kernel (tutorial/mine/video.c, tutorial/mine/mem/...),
# is used in place of the kernel's (tutorial/mine.sh starts one). Not in
# a bug hunt, nor with MINE=0.
#
# Usage: tutorial/build-step.sh N [BUG]
set -eu
n=${1:?usage: tutorial/build-step.sh N [BUG]}
bug=${2:-}
cd "$(dirname "$0")/.."
src=mynos-core/kernel
out=tutorial/out/step$n${bug:+-$bug}
k=$out/$src

rm -rf "$out"
mkdir -p "$k" "$out/mynos-lib"
cp -r mynos-lib/include "$out/mynos-lib/"
mine=tutorial/mine
[ -z "$bug" ] && [ "${MINE:-1}" != 0 ] || mine=/nonexistent
# the reader's file when there is one, else the kernel's
from() {
    if [ -f "$mine/$1" ]; then echo "  yours: $mine/$1" >&2; echo "$mine/$1"
    else echo "$src/$1"; fi
}
(cd $src && find . -name '*.h' | sed 's|^\./||') | while read -r h; do
    mkdir -p "$k/$(dirname "$h")"; cp "$(from "$h")" "$k/$h"
done

steps() { awk -v n="$n" '!/^#/ && NF && $1 <= n' tutorial/steps; }
tags=" $(steps | awk '{printf "%s ", $2}')"

# a file's code, without the blocks of steps after N and the markers
strip() {
    awk -v tags="$tags" '
        /@step [a-z0-9_-]+/ {
            match($0, /@step [a-z0-9_-]+/)
            keep = index(tags, " " substr($0, RSTART + 6, RLENGTH - 6) " ") > 0
            inside = 1; next }
        /@end/ { inside = 0; next }
        !inside || keep' "$1"
}

: > "$out/sources"
for pat in $(steps | awk '{for (i = 3; i <= NF; i++) if ($i != "-") print $i}'); do
    for f in $(cd $src && ls $pat); do
        mkdir -p "$k/$(dirname "$f")"
        strip "$(from "$f")" > "$k/$f"
        echo "$f" >> "$out/sources"
    done
done
[ -z "$bug" ] || patch -s -p1 -d "$out" < "tutorial/bugs/$bug.patch"

# the programs it boots (tutorial/modules): those of the last step up to N
# that has some, one "program arguments" a line
m=$(awk -v n="$n" '!/^#/ && NF && $1 <= n {m = $1} END {print m}' tutorial/modules)
awk -v m="${m:-0}" '!/^#/ && NF && $1 == m {$1 = ""; sub(/^ +/, ""); print}' \
    tutorial/modules > "$out/modules"

exec tools/in-container.sh dev sh tutorial/compile-step.sh "$out"
