#!/bin/sh
# MyNOS BASIC on the host (Linux, in the dev container): the interpreter
# built as bytecode with Num's C stubs linked in (ocamlc -custom), and
# the examples of doc/decisions/basic.md run as tests. Fast, without
# MyNOS: the suite's lane runs the same tests inside MyNOS.
#
# Usage: tools/in-container.sh dev tests/basic/host.sh [FILE.md...]
set -eu
cd "$(dirname "$0")/../.."
root=$(pwd)
out=$root/tmp/basic-host
mkdir -p "$out/num"
# Num, once
if [ ! -f "$out/num/nums.cma" ]; then
    cp third_party/num/*.ml third_party/num/*.mli third_party/num/*.c third_party/num/*.h "$out/num/"
    (cd "$out/num" &&
     for m in int_misc nat big_int arith_flags ratio num arith_status; do
         ocamlc -w -a -c $m.mli $m.ml
     done &&
     ocamlc -a -o nums.cma int_misc.cmo nat.cmo big_int.cmo arith_flags.cmo ratio.cmo num.cmo arith_status.cmo &&
     gcc -O2 -c -I "$(ocamlc -where)" nat_stubs.c bng.c)
fi
# the interpreter's modules, as the package compiles them (spec)
. packages/basic/spec
# all but the window's (they need MyNOS: checked apart, below)
window_only='../retro/ay8910.mli ../retro/ay8910.ml sound_play.ml window.ml mynos_services.ml basic_main.ml'
mods=
for f in $SOURCES; do case " $window_only " in *" $f "*) ;; *) mods="$mods $f" ;; esac; done
rm -rf "$out/src"; mkdir -p "$out/src"
for f in $SOURCES; do cp "packages/basic/$f" "$out/src/"; done
cp tests/basic/host_main.ml tests/basic/screen_test.ml "$out/src/"
cd "$out/src"
ocamlc -g -custom -I ../num -I +unix -o ../basic-test unix.cma nums.cma ../num/nat_stubs.o ../num/bng.o $mods host_main.ml
ocamlc -g -custom -I ../num -o ../screen-test nums.cma ../num/nat_stubs.o ../num/bng.o number.cmo value.cmo screen.cmo screen_test.ml
# the window's modules, type-checked against MyNOS's library when it is
# there (tmp/basic-host/mynos-lib: its .cmi, copied from a built tree)
if [ -d "$out/mynos-lib" ]; then
    # this tree's interfaces over the copied ones (Display may be newer)
    (cd "$root/mynos-lib/ocaml" &&
     for m in $(ocamldep -sort *.mli); do
         ocamlc -c -I "$out/mynos-lib" -I +unix -I +threads -o "$out/mynos-lib/${m%.mli}.cmi" "$m" 2>/dev/null || true
     done)
    ocamlc -c -I ../num -I "$out/mynos-lib" -I +threads $mods ay8910.mli ay8910.ml sound_play.ml window.ml mynos_services.ml basic_main.ml
fi
cd "$root"
"$out/screen-test"
# the games in the manual (chapter 13) are the package's: Swarm whole,
# Maze's functions as they are in maze.bas
ch=packages/basic/doc/13-arcade.md
awk '/^```basic$/ {n++; next} /^```/ {n = n == 1 ? 1.5 : n; next} n == 1' "$ch" > "$out/swarm.bas"
cmp -s "$out/swarm.bas" packages/basic/games/swarm.bas ||
    { echo "FAIL $ch: Swarm's listing is not packages/basic/games/swarm.bas"; exit 1; }
for f in $(sed -n '/^## How a spark chooses/,$ s/^FUNCTION \([A-Z]*\)(.*/\1/p' "$ch"); do
    for src in "$ch" packages/basic/games/maze.bas; do
        awk -v f="$f" '$0 ~ "^FUNCTION " f "\\(" {on = 1} on {print} on && /^END FUNCTION$/ {exit}' "$src"
    done > "$out/fn.txt"
    half=$(($(wc -l < "$out/fn.txt") / 2))
    [ "$(head -n $half "$out/fn.txt")" = "$(tail -n $half "$out/fn.txt")" ] ||
        { echo "FAIL $ch: FUNCTION $f is not maze.bas's"; exit 1; }
done
echo "games in the manual: ok"
[ $# -eq 0 ] && set -- doc/decisions/basic.md tests/basic/language.md packages/basic/doc
exec "$out/basic-test" "$@"
