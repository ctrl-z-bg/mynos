#!/bin/sh
# What a file mapped through pagerd costs (tests/bench/maps.c, mynos-otuj.3):
# a boot of its own, its figures on the output.
#
# Usage: [ARCH=x86_64|aarch64] [KVM=1] tools/bench-maps.sh
# KVM: the host's processor, the times that mean something; without, QEMU's
# translation, to compare one run with another only. Nothing else should
# run on the machine.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd); cd "$root"
case ${ARCH:-i386} in
    x86_64|aarch64)
        st=strip; [ "$ARCH" = aarch64 ] && st=aarch64-linux-gnu-strip
        "tools/build-$ARCH.sh" "make -C tests/bench maps.dsk STRIP=$st" >/dev/null
        cd "build/$ARCH/tree" ;;
    *) tools/in-container.sh dev make -C tests/bench maps.dsk >/dev/null ;;
esac
log=$(mktemp) img=$(mktemp)
trap 'rm -f "$log" "$img"' EXIT
cp tests/fat/fat16.img "$img"
DISK=$img MEM=256 timeout 100 tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd tests/bench/maps.dsk \
    -- -display none -serial null -serial "file:$log" >/dev/null 2>&1 &
q=$!
while kill -0 $q 2>/dev/null && ! grep -aq '^maps: over\|PANIC' "$log"; do sleep 0.5; done
kill $q 2>/dev/null || true
wait $q 2>/dev/null || true
grep -a '^maps:\|PANIC\|killed' "$log"
