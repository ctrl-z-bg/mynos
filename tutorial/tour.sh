#!/bin/sh
# A guided tour of the tutorial's step N with gdb: QEMU starts the step's
# kernel stopped (-s -S), gdb follows tutorial/tours/stepN.gdb, which
# stops at the step's key points and shows the machine there. With
# STAY=1, gdb stays open after the tour, at its last stop.
#
# Usage: tutorial/tour.sh N   (tutorial/build-step.sh N first)
set -eu
n=${1:?usage: tutorial/tour.sh N}
cd "$(dirname "$0")/.."
k=tutorial/out/step$n/mynos-core/kernel/kernel.elf
[ -f "$k" ] || tutorial/build-step.sh "$n" > /dev/null
# out of 47000-47999, which the test suite wants free (tools/run-tests.sh)
port=$((46000 + $$ % 900))
qemu-system-i386 -kernel "$k" -m 32 -display none -no-reboot \
    -serial null -serial null -monitor none -gdb tcp::$port -S &
qemu=$!
trap 'kill $qemu 2>/dev/null || true' EXIT
tour() {
    gdb -q "$@" -nx -ex "set confirm off" -ex "set pagination off" \
        -ex "file $k" -ex "target remote :$port" -x "tutorial/tours/step$n.gdb"
}
if [ "${STAY:-0}" = 1 ]; then tour
else
    # QEMU's "info pic" also lists the I/O APIC, which MyNOS does not use
    tour -batch 2>&1 | grep --line-buffered -v '^ioapic0\|^  pin \|^  IRR \|^  Remote IRR '
fi
