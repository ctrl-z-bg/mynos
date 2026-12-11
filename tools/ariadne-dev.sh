#!/bin/sh
# Ariadne's quick loop (BROWSER-TODO.md, M0): build only ariadne for
# x86-64, put it on the disk as /usr/local/bin/ariadne.byte (where pkg install
# ariadne puts the package's: Ariadne is a package, packages/ariadne), and
# boot MyNOS: no new RAM disk, no full build.
# Needs one full build first (tools/build-x86_64.sh). New files must be
# known to git (git add), since the build copies what git tracks.
# Usage: tools/ariadne-dev.sh [tools/run-demo.sh's arguments]
#   tools/ariadne-dev.sh                       QEMU's window; then, in MyNOS,
#                                              gui, and ariadne in a Terminal
#   SERIAL=1 tools/ariadne-dev.sh -- -display none
#                                              this terminal: ariadne --dump URL
# The published package instead: pkg install ariadne (it replaces this copy)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
"$root/tools/build-x86_64.sh" 'make -C ariadne &&
    { mmd -i system/disk.img ::/local/bin 2>/dev/null || true; } &&
    mcopy -o -i system/disk.img ariadne/ariadne.byte ::/local/bin/ariadne.byte &&
    echo "ariadne-dev.sh: /usr/local/bin/ariadne.byte updated (pkg install ariadne: the published package instead)"'
ARCH=x86_64 exec "$root/tools/run-demo.sh" "$@"
