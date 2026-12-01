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
mods=$(for f in $SOURCES; do case $f in basic_main.ml|machine.ml|window.ml) ;; *) echo $f ;; esac; done)
rm -rf "$out/src"; mkdir -p "$out/src"
for f in $mods; do cp "packages/basic/$f" "$out/src/"; done
cp tests/basic/doctest.ml "$out/src/"
cd "$out/src"
ocamlc -g -custom -I ../num -o ../basic-test nums.cma ../num/nat_stubs.o ../num/bng.o \
    $(for f in $mods; do echo $f; done) doctest.ml
cd "$root"
[ $# -eq 0 ] && set -- doc/decisions/basic.md
exec "$out/basic-test" "$@"
