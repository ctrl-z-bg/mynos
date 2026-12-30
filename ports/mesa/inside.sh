#!/bin/sh
# ports/mesa/build.sh's part in the mynos-mesa container.
#   inside.sh MESA LIBDRM JOBS
set -eu
top=$PWD; w=$top/build/mesa-aarch64; t=aarch64-linux-musl; L=$top/build/aarch64/tree/mynos-lib
cat > $w/cross.txt <<X
[binaries]
c = '$t-gcc'
cpp = '$t-g++'
ar = '$t-ar'
strip = '$t-strip'
pkg-config = 'pkg-config'
[built-in options]
c_args = ['-I$L/include']
cpp_args = ['-I$L/include']
[properties]
pkg_config_libdir = '$w/inst/lib/pkgconfig'
[host_machine]
system = 'linux'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
X
quiet() { "$@" > $w/log 2>&1 || { tail -40 $w/log; exit 1; }; }
# libdrm: its headers and its place in Mesa's build only (never linked)
if [ ! -f $w/inst/lib/libdrm.a ]; then
    o=; for d in intel radeon amdgpu nouveau vmwgfx freedreno vc4 etnaviv man-pages cairo-tests valgrind; do o="$o -D$d=disabled"; done
    quiet meson setup $w/b-drm $w/$2 --cross-file $w/cross.txt -Dprefix=$w/inst -Dlibdir=lib -Ddefault_library=static -Dtests=false $o
    quiet ninja -C $w/b-drm install
fi
if [ ! -f $w/b-gl/build.ninja ]; then
    o=; for d in llvm shader-cache zstd expat xmlconfig gbm glx glvnd spirv-tools valgrind libunwind gles1; do o="$o -D$d=disabled"; done
    quiet meson setup $w/b-gl $w/$1 --cross-file $w/cross.txt -Dbuildtype=release -Ddefault_library=static -Dplatforms= \
        -Dgallium-drivers=v3d -Dvulkan-drivers= -Degl=enabled -Dgles2=enabled -Dopengl=true -Dbuild-tests=false $o
fi
quiet ninja -j $3 -C $w/b-gl
for p in rendertest triangle more window; do
    $t-gcc -O2 -Wall -Wno-maybe-uninitialized -Wno-misleading-indentation -I$w/$1/include -I$L/include -c -o $w/$p.o tests/render/$p.c
    sh ports/mesa/link.sh $w/out/$p $w/$p.o
done
