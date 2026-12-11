#!/bin/sh
# Boot the kernel of the tutorial's step N (tutorial/build-step.sh) in
# QEMU for a few seconds, show what it printed on its log port, and check
# the lines tutorial/expect gives for steps 1 to N, in that output or in
# QEMU's "info registers" after it. With MON, more of QEMU's monitor
# commands, shown (MON="info mem", several separated by ;).
#
# Usage: tutorial/check-step.sh N [BUG]
#   BUILD=0  boot the kernel already built
#   WAIT     seconds to wait (default 5)
set -eu
n=${1:?usage: tutorial/check-step.sh N [BUG]}
bug=${2:-}
cd "$(dirname "$0")/.."
out=tutorial/out/step$n${bug:+-$bug}
mkdir -p tutorial/out
[ "${BUILD:-1}" = 0 ] || tutorial/build-step.sh "$n" $bug > "$out.build" 2>&1 ||
    { cat "$out.build"; exit 1; }
[ "${BUILD:-1}" = 0 ] || grep '^  yours: ' "$out.build" || true
log=$out.log
rm -f "$log"
# the programs, as multiboot modules: "file arguments", separated by commas
mods=$(awk -v d="$out/programs" '{$1 = d "/" $1; printf "%s%s", s, $0; s = ","}' "$out/modules")
set --; [ -z "$mods" ] || set -- -initrd "$mods"
{
    sleep "${WAIT:-5}"
    [ -z "${MON:-}" ] || printf '%s\n' "$MON" | tr ';' '\n'
    sleep 1; echo "info registers"
    sleep 1; echo quit
} | qemu-system-i386 -kernel "$out/mynos-core/kernel/kernel.elf" -m 32 \
        -display none -no-reboot -serial null -serial "file:$log" \
        -monitor stdio "$@" 2>&1 | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g' |
    grep -v '^(qemu)\|^QEMU .* monitor' > "$out.monitor"
tr -d '\r' < "$log"
[ -z "$(tail -c 1 "$log")" ] || echo     # a log that ends in the middle of a line
[ -z "${MON:-}" ] || { echo "--- QEMU's monitor ($MON):"
                       awk '/^(CPU#0|EAX=)/ {exit} {print}' "$out.monitor"; }
fail=0
# a line's steps: "N" (N and later) or "N-M" (N to M)
awk -v n="$n" '!/^#/ && NF {split($1, r, "-"); if (r[1] <= n && (r[2] == "" || n <= r[2])) {
                   sub(/^[0-9-]+ /, ""); print}}' tutorial/expect |
while read -r line; do
    if cat "$log" "$out.monitor" | grep -qF "$line"; then echo "ok    $line"; else echo "FAIL  $line"; fi
done > "$out.checks"
cat "$out.checks"
! grep -q '^FAIL' "$out.checks"
