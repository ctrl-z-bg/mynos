#!/bin/sh
# tests/clipboard/run.sh: cliptest on the host, in the dev container
# (tools/in-container.sh dev tests/clipboard/run.sh), after the libraries
# are built: many more rounds than inside MyNOS. MyNOS's own primitives are
# stubs that fail (the service is not asked here). A limit on the size of
# files stands for a full disk.
set -eu
cd "$(dirname "$0")"
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
lib=$(ocamlc -where)
nm "$lib/libcamlrun.a" "$lib/libunixbyt.a" 2>/dev/null | awk '$2 == "T" { print $3 }' | sort -u > "$w/have"
sort -u ../../mynos-runtime/primitives | comm -23 - "$w/have" > "$w/missing"
{
    echo '#include <caml/mlvalues.h>'
    echo '#include <caml/fail.h>'
    while read -r p; do echo "value $p(value v) { caml_failwith(\"not on the host\"); return Val_unit; }"; done < "$w/missing"
} > "$w/stubs.c"
cp ../../services/clipboard/store.ml ../../gui/fileops.ml cliptest.ml "$w"
lib_ml=$(cd ../../mynos-lib/ocaml && pwd)
cd "$w"
ocamlc -custom -I "$lib_ml" -I +unix mynos.cma unix.cma stubs.c store.ml fileops.ml cliptest.ml -o cliptest 2>&1 | grep -v '^$' || true
mkdir d
./cliptest "$w/d"
head -c 300000 /dev/urandom > big.bin
( trap '' XFSZ; ulimit -f 200; ./cliptest "$w/d" full "$w/big.bin" )
