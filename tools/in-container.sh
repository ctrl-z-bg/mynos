#!/bin/sh
# Run a command inside a MyNOS build-environment container, with the
# repository mounted at /mynos. Rootless podman maps the container's root to
# your user, so files created by the build stay owned by you.
#
# Usage: tools/in-container.sh <image> [command...]   (the image: dev;
#        CONTAINER_STDIN=1: a pipe on stdin passed in)
#   tools/in-container.sh dev make -C mynos-core
#   tools/in-container.sh dev               # interactive shell
set -eu

name=${1:?usage: $0 dev [command...]}
shift
root=$(cd "$(dirname "$0")/.." && pwd)

tty=
[ -t 0 ] && tty=-it
# CONTAINER_STDIN=1: stdin passed in though not a terminal (a program
# driving the command through a pipe: tests/zeta/players)
[ -z "$tty" ] && [ -n "${CONTAINER_STDIN:-}" ] && tty=-i

[ $# -eq 0 ] && set -- bash

# already inside the test container (tools/containers/test), which has
# the tools the suite asks the dev container for (mtools): run them here
if [ -n "${MYNOS_TEST_CONTAINER:-}" ]; then
    cd "$root" && exec "$@"
fi

# a machine without podman that only runs the tests (an AArch64 host that
# runs the AArch64 lanes under KVM: the build tree copied there): the
# tools the suite asks the dev container for (mtools) are its own
if ! command -v podman >/dev/null 2>&1 && [ "$name" = dev ] && [ $# -gt 0 ]; then
    cd "$root" && exec "$@"
fi

# the image's architecture: dev-x86_64 is amd64, the others i386
case $name in *x86_64*|*aarch64*|test|dosbox|mesa) platform=linux/amd64 ;; *) platform=linux/386 ;; esac

# (KERNEL_OPT, the kernel's optimization, -O2 by default: KERNEL_OPT=-O0
# builds it as before mynos-gyzz.20, if ever needed)
exec podman run --rm $tty --platform $platform \
    ${KERNEL_OPT:+-e KERNEL_OPT="$KERNEL_OPT"} \
    -v "$root:/mynos:Z" -w /mynos \
    "mynos-$name" "$@"
