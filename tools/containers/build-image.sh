#!/bin/sh
# Build a MyNOS build-environment image.
# Usage: tools/containers/build-image.sh dev
set -eu

name=${1:?usage: $0 dev}
here=$(cd "$(dirname "$0")" && pwd)

case $name in *x86_64*|*aarch64*|test|dosbox|wg|mesa) platform=linux/amd64 ;; *) platform=linux/386 ;; esac

# dosbox's image builds compilers: their work in the host's temporary
# directory (a volume), not in the image's layers
vol=
if [ "$name" = dosbox ]; then
    work=${TMPDIR:-/tmp}/mynos-dosbox-work
    mkdir -p "$work"
    vol="-v $work:/work"
fi

exec podman build --platform $platform $vol \
    -t "mynos-$name" \
    -f "$here/$name/Containerfile" \
    "$here/$name"
