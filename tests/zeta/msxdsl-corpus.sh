#!/bin/sh
# msxdsl's programs as a corpus for zasm (on the host: msxdsl and sjasmplus
# are not in the dev container): every example built with --asm into
# tests/zeta/_corpus, NAME.asm beside sjasmplus's NAME.rom and NAME.sym.
# Then: tests/zeta/run.sh tests/zeta/_corpus
#   MSXDSL=../msx/msxdsl tests/zeta/msxdsl-corpus.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
msxdsl=${MSXDSL:-$here/../../../msx/msxdsl}
out=$here/_corpus
mkdir -p "$out"
cd "$msxdsl"
n=0
for f in examples/smoke/0*.py examples/tutorial/*.py examples/showcase/*.py examples/games/*.py \
         examples/games/*/*.py; do
  case $f in */tools/*|*/tunes.py|*/build_*.py) continue;; esac
  b=$(echo "${f%.py}" | tr / _)
  if .venv/bin/msxdsl build --asm "$f" -o "$out/$b.rom" >/dev/null 2>&1; then n=$((n + 1)); fi
done
echo "msxdsl-corpus: $n programs in $out"
