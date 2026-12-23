#!/bin/sh
# the compiler under musl-gcc, for this container's architecture: dynamic
# programs do not use musl-gcc's own start files and libc
case $(echo | ${MYNOS_CC:-musl-gcc} -dM -E - | grep -oE '__(i386|x86_64|aarch64)__ ' | head -1) in
    __aarch64__*) echo "aarch64-linux-gnu-gcc -fsigned-char" ;;
    __i386__*)    echo "gcc -m32" ;;
    *)            echo gcc ;;
esac
