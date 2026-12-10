#!/bin/sh
# Step 0: check the tutorial's environment. The programs on the host, the
# dev container (built if missing), then the whole v1.x kernel: built in
# the container and booted in QEMU, where the tutorial's steps will
# arrive. It needs no step of the tutorial.
#
# Usage: tutorial/check-env.sh
#   WAIT  seconds the kernel runs in QEMU (default 5)
set -eu
cd "$(dirname "$0")/.."
fail=0
for p in podman qemu-system-i386 gdb patch git; do
    if command -v $p >/dev/null; then echo "ok    $p"
    else echo "FAIL  $p: not installed"; fail=1; fi
done
[ $fail = 0 ] || exit 1

if ! podman image exists mynos-dev; then
    echo "--- the dev container is missing: building it (once, a few minutes)"
    tools/containers/build-image.sh dev
fi
echo "ok    the dev container: $(tools/in-container.sh dev gcc --version | head -1)"

echo "--- the whole kernel, built in the container"
# its version, from git (the kernel's banner), as tools/build-all.sh does
v=$(tools/version.sh)
[ "$(cat VERSION 2>/dev/null)" = "$v" ] || echo "$v" > VERSION
tools/in-container.sh dev make -s -C mynos-core/kernel
echo "ok    mynos-core/kernel/kernel.elf"

echo "--- the whole kernel, booted in QEMU for ${WAIT:-5} seconds; its log port:"
mkdir -p tutorial/out
log=tutorial/out/step0.log
rm -f "$log"
timeout "${WAIT:-5}" qemu-system-i386 -kernel mynos-core/kernel/kernel.elf \
    -m 32 -display none -no-reboot -serial null -serial "file:$log" \
    2> "$log.err" || true
tr -d '\r' < "$log"
if grep -q 'Welcome to MyNOS' "$log"; then
    echo "ok    the environment is ready: go on with step 1 (tutorial/01-boot.md)"
else
    grep -v 'terminating on signal' "$log.err" || true
    echo "FAIL  the kernel did not say Welcome"; exit 1
fi
