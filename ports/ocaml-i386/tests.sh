#!/bin/sh
# tests.sh: the compiler's testsuite in the i386 container (parallel); log in ../tests.log
cd "$(dirname "$0")/.."
podman run --rm --arch=386 -v "$PWD/work:/w:Z" -w /w localhost/claude-oc386 sh -c "
  make -j12 ocamltest ocamltest.opt >/dev/null 2>&1
  make -C testsuite parallel J=14 2>&1" > tests.log 2>&1
tail -25 tests.log
