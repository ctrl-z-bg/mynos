#!/bin/sh
# A program of MyNOS's with Mesa's OpenGL ES and EGL in it (static, about
# 20 MB), in the mynos-mesa container, after ports/mesa/build.sh:
#   link.sh OUT OBJECT...
set -eu
w=$PWD/build/mesa-aarch64; t=aarch64-linux-musl; L=$PWD/build/aarch64/tree/mynos-lib; here=$PWD/ports/mesa
m=$(echo $w/mesa-*/); out=$1; shift
$t-gcc -O2 -Wall -I$L/include -I$w/inst/include -I$w/inst/include/libdrm -I${m}include -c -o $w/mynos_drm.o $here/mynos_drm.c
cd $w/b-gl
lib=$(echo src/gallium/targets/dri/libgallium-*.so.p); lib=${lib%.p}
# what Mesa links its driver from (ninja's own list), and EGL's and GLES's objects
A=$(sed -n "\|^build $lib: |,/^\$/p" build.ninja | tr ' ' '\n' | grep '^src/.*\.a$\|^subprojects.*\.a$' | sort -u)
O="$(ls src/egl/libEGL.so.1.0.0.p/*.o src/mesa/glapi/es2api/libGLESv2.so.2.0.0.p/*.o) $lib.p/dri_target.c.o"
F="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none -Wl,--gc-sections"
F="$F -Wl,--wrap=mmap,--wrap=munmap,--wrap=loader_open_device"
for s in __stdio_read __stdio_write __stdio_seek __stdio_close __stdout_write __mynos_linux_calls; do F="$F -Wl,-u,$s"; done
$t-g++ $F -s -o "$out" "$@" $w/mynos_drm.o $O -Wl,--start-group $A -Wl,--end-group -L$L/lib -lmynos -lpthread -lm
