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
# the songs kept in files (Song.from_file): files.out, a song a line, for
# the .mml files of the games, in the order of the shell's sorted glob
python3 -I - "$msxdsl" $here/../games/*/music/*.mml >"$here/files.out" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from msxdsl.mml import parse_file, compile_song
for path in sys.argv[2:]:
    chans, loop, _ = parse_file(open(path, encoding="utf-8").read())
    d, t = compile_song(chans, loop=True if loop is None else loop)
    print(" ".join(map(str, d)), t)
PY
# the ayFX banks of the games: afb.out, an effect a line (its name, its bytes)
python3 -I - "$msxdsl" $here/../games/*/*.afb >"$here/afb.out" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from msxdsl.audio import parse_afb
for path in sys.argv[2:]:
    for name, data in parse_afb(open(path, "rb").read()):
        print(name, " ".join(map(str, data)))
PY
