#!/bin/sh
# apply.sh: a work tree = the released OCaml 5.5.2 (src-5.5.2, untouched) + the i386 strand
# (asmcomp/i386, runtime/i386.S: added files; patches/: changes to official files, applied to the copy only)
set -e
cd "$(dirname "$0")/.."
rm -rf work && cp -a src-5.5.2 work
cp -r strand/asmcomp-i386 work/asmcomp/i386
cp strand/runtime-i386.S work/runtime/i386.S
cp strand/testsuite-tools/asmgen_i386.S work/testsuite/tools/asmgen_i386.S
for p in strand/patches/*.patch; do patch -s -p1 -d work < "$p"; done
echo "work tree ready"
