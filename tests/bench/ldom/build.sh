#!/bin/sh
# ldombench (mynos-cizl): QuickJS's objects as jsd's (services/js, built
# first), Ariadne's tree, a C main; native OCaml (MYNOS_OCAMLOPT). Run in
# the build container, from the tree:
#   MYNOS_OCAMLOPT=... sh tests/bench/ldom/build.sh
set -eu
root=$(cd "$(dirname "$0")/../../.." && pwd)
cd "$root/tests/bench/ldom"
cp "$root/ariadne/dom.mli" "$root/ariadne/dom.ml" "$root/ariadne/nodes.ml" .
${MYNOS_CC:-musl-gcc} -O2 -Wall -I"$root/third_party/quickjs-ng" -I"$($MYNOS_OCAMLOPT -where)" \
    -I"$root/mynos-lib/include" -c ldombench.c -o ldombench.o
"$root/tools/ocamlopt-mynos.sh" -I +unix -I +threads unix.cmxa threads.cmxa \
    dom.mli dom.ml nodes.ml ldom.ml ldombench.o "$root"/services/js/qjs-*.o -cclib -lm -o ldombench 2>&1 |
    grep -v "^Warning\|^ *$" || true
rm -f dom.mli dom.ml nodes.ml *.cm* *.o
ls -la ldombench
