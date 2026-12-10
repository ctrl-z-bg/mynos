#!/bin/sh
# tests/vt/run.sh [SEED [N]]: the Terminal's emulator (gui/vt.ml) against
# pyte, on the host (tests/vt/compare.py). vtdump is built in the
# dev-x86_64 container, static; pyte in a virtual environment of Python's
# (PYTHON: one that has it, e.g. a venv's python).
set -eu
cd "$(dirname "$0")/../.."
mkdir -p tmp/vtb
cp gui/vt.ml tests/vt/vtdump.ml tmp/vtb/
tools/in-container.sh dev-x86_64 sh -c 'cd tmp/vtb && ocamlc -output-complete-exe -ccopt -static vt.ml vtdump.ml -o vtdump 2>/dev/null'
${PYTHON:-python3} tests/vt/compare.py tmp/vtb/vtdump "${1:-1}" "${2:-500}" | grep -v "^pyte failed"
