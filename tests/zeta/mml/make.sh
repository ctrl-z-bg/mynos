#!/bin/sh
# tests/zeta/mml: cases.txt (a song a line, its channels separated by |)
# compiled by msxdsl's mml.compile_song, looping and not, into cases.out;
# run.sh compiles the same lines with Zeta's mml.ml and compares. Run on
# the host, with msxdsl's checkout beside mynos (../msx/msxdsl).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
msxdsl=${MSXDSL:-$here/../../../../msx/msxdsl}
python3 -I - "$msxdsl" "$here/cases.txt" >"$here/cases.out" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from msxdsl.mml import compile_song, MMLError
for line in open(sys.argv[2]):
    line = line.rstrip("\n")
    if not line or line.startswith("#"): continue
    ch = line.split("|")
    for loop in (True, False):
        try:
            d, t = compile_song(ch, loop=loop)
            print(" ".join(map(str, d)), t)
        except MMLError:
            print("error")
PY
