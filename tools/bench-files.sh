#!/bin/sh
# What tmpfs's requests on names cost, few files in /tmp and many (tests/bench/files.c,
# mynos-wkfo): a boot of its own, one processor.
#
# Usage: [ARCH=x86_64|aarch64] [KVM=1] tools/bench-files.sh     after a build
set -eu
root=$(cd "$(dirname "$0")/.." && pwd); cd "$root"
case ${ARCH:-i386} in
    x86_64|aarch64)
        st=strip; [ "$ARCH" = aarch64 ] && st=aarch64-linux-gnu-strip
        "tools/build-$ARCH.sh" "make -C mynos-lib && make -C services/tmpfs && make -C tests/bench files.dsk STRIP=$st" >/dev/null
        cd "build/$ARCH/tree" ;;
    *) tools/in-container.sh dev sh -c "make -C mynos-lib && make -C services/tmpfs && make -C tests/bench files.dsk" >/dev/null ;;
esac
log=$(mktemp)
trap 'rm -f "$log"' EXIT
MEM=256 timeout 300 tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd tests/bench/files.dsk \
    -- -display none -serial null -serial "file:$log" >/dev/null 2>&1 &
q=$!
while kill -0 $q 2>/dev/null && ! grep -aq '^files: over\|PANIC' "$log"; do sleep 0.3; done
kill $q 2>/dev/null || true
wait $q 2>/dev/null || true
grep -a '^files:\|PANIC\|killed' "$log"
