#!/bin/sh
# Zeta's tests on the host, in the dev container (bd mynos-3rsx):
#   tests/zeta/run.sh [CORPUS]
# - roundtrip: every Z80 instruction through packages/retro's disassembler
#   and zasm (tests/zeta/roundtrip.ml);
# - asm/*.asm: assembled by zasm, compared with the bytes and symbols
#   sjasmplus 1.20 made of them (asm/*.bin, asm/*.sym, made on the host by
#   tests/zeta/asm/make.sh);
# - errors/*.asm: each must fail with the message its first line names
#   ("; expect: …", "rt:" standing for the file);
# - CORPUS, optional: a directory inside the repository (the container sees
#   only that) of NAME.asm with sjasmplus's NAME.rom and NAME.sym beside
#   them: msxdsl's programs, made by tests/zeta/msxdsl-corpus.sh into
#   tests/zeta/_corpus.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
corpus=${1:-}
exec "$root/tools/in-container.sh" dev sh -euc '
cd tests/zeta
rm -rf _t && mkdir _t
cp ../../packages/zeta/asm/zasm.mli ../../packages/zeta/asm/zasm.ml ../../packages/zeta/asm/zasm_main.ml \
   ../../packages/retro/z80.mli ../../packages/retro/z80.ml \
   ../../packages/retro/z80_disasm.mli ../../packages/retro/z80_disasm.ml roundtrip.ml _t/
cd _t
ocamlc zasm.mli zasm.ml zasm_main.ml -o zasm.byte
ocamlc zasm.mli zasm.ml z80.mli z80.ml z80_disasm.mli z80_disasm.ml roundtrip.ml -o roundtrip.byte
ocamlrun roundtrip.byte | tail -40
fail=0
check() {   # NAME SOURCE BIN SYM
  if ! ocamlrun zasm.byte --raw=out.bin --sym=out.sym "$2" >out.txt 2>err.txt; then
    echo "FAIL $1: $(cat err.txt)"; fail=1; return
  fi
  if ! cmp -s out.bin "$3"; then echo "FAIL $1: bytes differ from sjasmplus ($(cmp out.bin "$3" | head -1))"; fail=1; return; fi
  if [ -n "$4" ]; then
    sort out.sym >a.sym; sort "$4" >b.sym
    if ! cmp -s a.sym b.sym; then echo "FAIL $1: symbols differ: $(diff a.sym b.sym | head -3 | tr "\n" " ")"; fail=1; return; fi
  fi
  echo "ok   $1"
}
for s in ../asm/*.asm; do
  [ -f "$s" ] || continue
  b=${s%.asm}; check "asm/$(basename "$b")" "$s" "$b.bin" "$b.sym"
done
for s in ../errors/*.asm; do
  want=$(sed -n "1s/^; expect: //p" "$s")
  if ocamlrun zasm.byte --raw=out.bin "$s" >out.txt 2>err.txt; then
    echo "FAIL errors/$(basename "$s"): no error"; fail=1
  elif grep -qF "$want" err.txt || grep -qF "$(echo "$want" | sed "s/^rt:/$(basename "$s" | sed "s|/|\\/|g"):/")" err.txt; then
    echo "ok   errors/$(basename "$s")"
  else
    echo "FAIL errors/$(basename "$s"): $(cat err.txt)"; fail=1
  fi
done
corpus="'"$corpus"'"
if [ -n "$corpus" ]; then
  n=0; total=0
  for s in /mynos/$corpus/*.asm; do
    b=${s%.asm}; total=$((total + 1))
    out=$(check "$(basename "$b")" "$s" "$b.rom" "$b.sym")
    case $out in FAIL*) echo "$out"; fail=1;; *) n=$((n + 1));; esac
  done
  echo "corpus: $n of $total programs the same as sjasmplus"
fi
exit $fail
'
