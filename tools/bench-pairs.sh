#!/bin/sh
# N pairs of processes exchanging messages at once (tests/smp/pairs.c,
# mynos-mg23, doc/decisions/ipc-locks.md): round trips a second in all,
# and the big lock's waits, for 1, 2, 4 and 8 pairs. A boot of its own,
# its figures on the output.
#
# Usage: [ARCH=x86_64|aarch64] [KVM=1] [SMP=N] tools/bench-pairs.sh [SECONDS [WAYS...]]
# KVM: the host's processor, the figures that mean something. Nothing else
# should run on the machine. SMP: processors (run-qemu.sh's default else).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd); cd "$root"
case ${ARCH:-i386} in
    x86_64|aarch64)
        "tools/build-$ARCH.sh" "make -C tests/smp pairs" >/dev/null
        cd "build/$ARCH/tree" ;;
    *) tools/in-container.sh dev make -C tests/smp pairs >/dev/null ;;
esac
log=$(mktemp)
trap 'rm -f "$log"' EXIT
MEM=256 timeout 600 tools/run-qemu.sh "tests/smp/pairs $*" \
    -- -display none -serial null -serial "file:$log" >/dev/null 2>&1 &
q=$!
while kill -0 $q 2>/dev/null && ! grep -aq '^pairs: over\|PANIC' "$log"; do sleep 0.5; done
kill $q 2>/dev/null || true
wait $q 2>/dev/null || true
grep -a '^pairs:\|PANIC\|killed' "$log"
