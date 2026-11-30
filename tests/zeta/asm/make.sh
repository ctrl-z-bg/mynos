#!/bin/sh
# The expected outputs of tests/zeta/asm/*.asm, made by sjasmplus 1.20 on
# the host (it is not in the dev container): NAME.bin and NAME.sym.
set -eu
cd "$(dirname "$0")"
for s in *.asm; do
  b=${s%.asm}
  sjasmplus --nologo --msg=war --raw="$b.bin" --sym="$b.sym" "$s" >/dev/null
done
ls -l *.bin *.sym
