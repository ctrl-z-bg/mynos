#!/bin/sh
# A guided tour of the tutorial's step N with gdb: QEMU starts the step's
# kernel stopped (-s -S), gdb follows tutorial/tours/stepN.gdb, which
# stops at the step's key points and shows the machine there. With
# STAY=1, gdb stays open after the tour, at its last stop.
#
# With BUG, a bug hunt's kernel (tutorial/bugs/BUG.md) instead, and gdb
# waits for your commands from the first instruction, with no tour.
#
# Usage: tutorial/tour.sh N [BUG]   (tutorial/build-step.sh N first)
set -eu
n=${1:?usage: tutorial/tour.sh N [BUG]}
bug=${2:-}
cd "$(dirname "$0")/.."
out=tutorial/out/step$n${bug:+-$bug}
k=$out/mynos-core/kernel/kernel.elf
[ -f "$k" ] || tutorial/build-step.sh "$n" $bug > /dev/null
# out of 47000-47999, which the test suite wants free (tools/run-tests.sh)
port=$((46000 + $$ % 900))
mods=$(awk -v d="$out/programs" '{$1 = d "/" $1; printf "%s%s", s, $0; s = ","}' "$out/modules")
set --; [ -z "$mods" ] || set -- -initrd "$mods"
qemu-system-i386 -kernel "$k" -m 32 -display none -no-reboot \
    -serial null -serial null -monitor none -gdb tcp::$port -S "$@" &
qemu=$!
trap 'kill $qemu 2>/dev/null || true' EXIT
tour() {
    gdb -q "$@" -nx -ex "set confirm off" -ex "set pagination off" \
        -ex "file $k" -ex "target remote :$port" ${script:+-x "$script"}
}
script=tutorial/tours/step$n.gdb
if [ -n "$bug" ]; then script=; tour
elif [ "${STAY:-0}" = 1 ]; then tour
else
    # QEMU's "info pic" also lists the I/O APIC, which MyNOS does not use
    tour -batch 2>&1 | grep --line-buffered -v '^ioapic0\|^  pin \|^  IRR \|^  Remote IRR '
fi
