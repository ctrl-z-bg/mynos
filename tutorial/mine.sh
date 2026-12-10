#!/bin/sh
# Start one of your own files in tutorial/mine/: the steps' builds use it
# in place of the kernel's (tutorial/build-step.sh).
#
# Usage: tutorial/mine.sh FILE      a copy of the kernel's FILE, to change
#        tutorial/mine.sh -n FILE   FILE to write from nothing: only the
#                                   kernel's #include lines, and in a comment
#                                   what the kernel's FILE defines
# FILE as in mynos-core/kernel: video.c, mem/dynalloc.c, start.asm.
#
# A function you have not written yet is a stub, like those of later
# steps: when the kernel reaches it, it stops and names it.
set -eu
new=0
[ "${1:-}" != -n ] || { new=1; shift; }
f=${1:?usage: tutorial/mine.sh [-n] FILE}
cd "$(dirname "$0")/.."
src=mynos-core/kernel/$f
dst=tutorial/mine/$f
[ -f "$src" ] || { echo "no $src" >&2; exit 1; }
[ ! -e "$dst" ] || { echo "$dst exists: remove it first" >&2; exit 1; }
mkdir -p "$(dirname "$dst")"

if [ $new = 0 ]; then
    cp "$src" "$dst"
    echo "$dst: a copy of $src"
    exit 0
fi

obj=mynos-core/kernel/${f%.*}.o
{
    case $f in
        *.asm) c=';;' ;;
        *) c=' *' ; echo '/*' ;;
    esac
    echo "$c $f, yours. What $src defines for the other files:"
    if [ -f "$obj" ]; then
        nm --defined-only "$obj" | awk '$2 ~ /[A-Z]/ {print $2, $3}' |
        while read -r kind name; do
            case $kind in
                T) what=$(grep -m1 -E "^[A-Za-z_].*[ *]$name[[:space:]]*\(" "$src" |
                          sed 's/[[:space:]]*{.*$//; s/[[:space:]]*$//') ;;
                *) what=$(grep -m1 -E "^[A-Za-z_].*[ *]$name[[:space:]]*(\[|=|;)" "$src" |
                          sed 's/[[:space:]]*=.*//; s/;.*//') ;;
            esac
            echo "$c   ${what:-$name}"
        done
    else
        echo "$c   (build the kernel once to see the list: tutorial/check-env.sh)"
    fi
    case $f in *.asm) ;; *) echo ' */' ;; esac
    echo
    grep -E '^[[:space:]]*(#[[:space:]]*include|%include)' "$src" || true
} > "$dst"
echo "$dst: to write; what it must define is in its first comment"
