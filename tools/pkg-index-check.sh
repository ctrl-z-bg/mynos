#!/bin/sh
# A clone of the packages' repository (ctrl-z-bg/mynos-packages) changed by
# hand (entries swapped into index-2.1.json): checked before it is pushed,
# against what is published (REV: origin/main, else HEAD). A package
# published must have its native builds of the same version
# (tools/pkg-index-check.py, mynos-i21l): exit 1, and what is wrong said.
#
# Usage: tools/pkg-index-check.sh CLONE [REV]
set -eu
clone=${1:?usage: tools/pkg-index-check.sh CLONE [REV]}
rev=${2:-}
if [ -z "$rev" ]; then
    if git -C "$clone" rev-parse -q --verify origin/main >/dev/null; then rev=origin/main; else rev=HEAD; fi
fi
old=$(mktemp -d "${TMPDIR:-/tmp}/pkg-index-check.XXXXXX")
trap 'rm -rf "$old"' EXIT
for f in $(git -C "$clone" ls-tree --name-only "$rev" | grep '^index-.*\.json$' || true); do
    git -C "$clone" show "$rev:$f" > "$old/$f"
done
python3 "$(dirname "$0")/pkg-index-check.py" "$clone" "$old"
