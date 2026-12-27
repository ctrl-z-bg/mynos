#!/bin/sh
# apply.sh DIR: OCaml 5.5.2's sources in DIR (as released, unpacked) made
# the i386 strand's: the backend and the runtime's assembly added, the
# patches applied (README.md). DIR is changed; this folder is not.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
dir=${1:?usage: apply.sh DIR (OCaml 5.5.2 sources)}
[ -f "$dir/VERSION" ] && grep -q '^5\.5\.2' "$dir/VERSION" ||
    { echo "apply.sh: $dir: not OCaml 5.5.2's sources" >&2; exit 1; }
[ ! -e "$dir/asmcomp/i386" ] || { echo "apply.sh: $dir: applied already" >&2; exit 1; }
cp -r "$here/asmcomp-i386" "$dir/asmcomp/i386"
cp "$here/runtime-i386.S" "$dir/runtime/i386.S"
cp "$here/testsuite-tools/asmgen_i386.S" "$dir/testsuite/tools/asmgen_i386.S"
for p in "$here"/patches/*.patch; do patch -s -p1 -d "$dir" < "$p"; done
