#!/bin/sh
# What a small write costs, to a file of /tmp and to a pipe (tests/bench/pipes.c,
# mynos-fv2x): a boot of its own, one processor.
#
# Usage: [ARCH=x86_64|aarch64] [KVM=1] tools/bench-pipes.sh     after a build
set -eu
root=$(cd "$(dirname "$0")/.." && pwd); cd "$root"
case ${ARCH:-i386} in
    x86_64|aarch64)
        st=strip; [ "$ARCH" = aarch64 ] && st=aarch64-linux-gnu-strip
        "tools/build-$ARCH.sh" "make -C mynos-lib && make -C services/tmpfs && make -C tests/bench pipes.dsk STRIP=$st" >/dev/null
        cd "build/$ARCH/tree" ;;
    *) tools/in-container.sh dev sh -c "make -C mynos-lib && make -C services/tmpfs && make -C tests/bench pipes.dsk" >/dev/null ;;
esac
log=$(mktemp)
trap 'rm -f "$log"' EXIT
MEM=256 timeout 100 tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd tests/bench/pipes.dsk \
    -- -display none -serial null -serial "file:$log" >/dev/null 2>&1 &
q=$!
while kill -0 $q 2>/dev/null && ! grep -aq '^pipes: over\|PANIC' "$log"; do sleep 0.3; done
kill $q 2>/dev/null || true
wait $q 2>/dev/null || true
grep -a '^pipes:\|PANIC\|killed' "$log"
