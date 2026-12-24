#!/bin/sh
# ports/sdl3/build.sh's part in the mynos-dosbox container: SDL 3 as a
# static library (MyNOS's drivers in it), with musl-cross-make's compiler
# for ARCH and CMake, then sdl3test and some of SDL's tests, linked with
# libmynos.
# Usage: inside.sh ARCH TREE (TREE: where that architecture's MyNOS was
# built, relative to /mynos)
set -eu
arch=$1
tree=/mynos/$2
case $arch in
    x86_64)  t=x86_64-linux-musl ;;
    aarch64) t=aarch64-linux-musl ;;
    i386)    t=i686-linux-musl ;;
esac
w=/mynos/build/sdl3-$arch
sdl=$w/SDL3-3.4.22
inst=$w/inst
stage=$w/stage
obj=$w/obj
jobs=${JOBS:-$(nproc)}
# as MyNOS's programs (mynos.mk): static, at 0x40000000, libmynos's stdio
# in place of musl's
ldflags="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls"
mynos_libs="-L$tree/mynos-lib/lib -lmynos"
mynos_inc="-I$tree/mynos-lib/include"

# (CMake and Ninja: not in the image, as QEMU's meson)
if ! command -v cmake >/dev/null 2>&1 || ! command -v ninja >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq &&
    apt-get install -y -qq --no-install-recommends cmake ninja-build >/dev/null
fi

mkdir -p $obj $stage
cat > $w/toolchain.cmake <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR ${t%%-*})
set(CMAKE_C_COMPILER $t-gcc)
set(CMAKE_AR $t-ar)
set(CMAKE_RANLIB $t-ranlib)
set(CMAKE_STRIP $t-strip)
set(CMAKE_FIND_ROOT_PATH /opt/cross/$t)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
EOF
# (no library of the build machine's: only what SDL brings and MyNOS has)
export PKG_CONFIG_LIBDIR=/nonexistent PKG_CONFIG_PATH=

if [ ! -f $obj/build.ninja ]; then
  cmake -S $sdl -B $obj -G Ninja -DCMAKE_TOOLCHAIN_FILE=$w/toolchain.cmake \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$inst \
    -DCMAKE_C_FLAGS="$mynos_inc" \
    -DCMAKE_EXE_LINKER_FLAGS="$ldflags" \
    -DCMAKE_C_STANDARD_LIBRARIES="$mynos_libs" \
    -DSDL_SHARED=OFF -DSDL_STATIC=ON -DSDL_MYNOS=ON -DSDL_UNIX_CONSOLE_BUILD=ON \
    -DSDL_TEST_LIBRARY=ON -DSDL_TESTS=ON -DSDL_TESTS_LINK_SHARED=OFF -DSDL_EXAMPLES=OFF \
    -DSDL_X11=OFF -DSDL_WAYLAND=OFF -DSDL_KMSDRM=OFF -DSDL_OFFSCREEN=OFF -DSDL_RPI=OFF \
    -DSDL_ROCKCHIP=OFF -DSDL_VIVANTE=OFF -DSDL_OPENVR=OFF \
    -DSDL_OPENGL=OFF -DSDL_OPENGLES=OFF -DSDL_VULKAN=OFF -DSDL_RENDER_VULKAN=OFF \
    -DSDL_GPU=OFF -DSDL_RENDER_GPU=OFF \
    -DSDL_ALSA=OFF -DSDL_PULSEAUDIO=OFF -DSDL_PIPEWIRE=OFF -DSDL_JACK=OFF -DSDL_SNDIO=OFF \
    -DSDL_OSS=OFF -DSDL_DISKAUDIO=OFF \
    -DSDL_CAMERA=OFF -DSDL_HIDAPI=OFF -DSDL_LIBUDEV=OFF -DSDL_DBUS=OFF -DSDL_IBUS=OFF \
    -DSDL_LIBURING=OFF -DSDL_FRIBIDI=OFF -DSDL_LIBTHAI=OFF -DSDL_DLOPEN_NOTES=OFF \
    -DSDL_DEPS_SHARED=OFF -DSDL_RPATH=OFF -DSDL_CCACHE=OFF \
    > $w/cmake.log 2>&1 || { tail -40 $w/cmake.log; exit 1; }
fi
cmake --build $obj -j $jobs > $w/build.log 2>&1 || { grep -B2 -A12 -m3 "error\|FAILED" $w/build.log | head -80; exit 1; }
cmake --install $obj > $w/install.log 2>&1 || { tail -20 $w/install.log; exit 1; }

# the link's flags for a port: SDL, libmynos and the static program's
mkdir -p $inst/bin
cat > $inst/bin/sdl3-flags <<CFG
#!/bin/sh
# SDL 3.4.22 for MyNOS (ports/sdl3): static, with libmynos
case "\$1" in
  --version) echo 3.4.22 ;;
  --prefix) echo $inst ;;
  --cflags) echo "-I$inst/include" ;;
  --libs) echo "$ldflags -L$inst/lib -lSDL3 -lpthread -lm $mynos_libs" ;;
esac
CFG
chmod +x $inst/bin/sdl3-flags

# sdl3test, and SDL's own tests that need nothing MyNOS lacks
$t-gcc -O2 -Wall /mynos/ports/sdl3/sdl3test.c -o $stage/sdl3test $($inst/bin/sdl3-flags --cflags) \
    $($inst/bin/sdl3-flags --libs)
for p in testsprite testdraw testwm testkeys testaudioinfo testplayback testrecording \
         testmouse testscale testviewport; do
    [ -f $obj/test/$p ] && cp $obj/test/$p $stage/
done
cp $sdl/test/icon.png $sdl/test/sample.wav $stage/
for f in $stage/*; do [ -x "$f" ] && $t-strip "$f"; done; true
echo "ports/sdl3: $inst/lib/libSDL3.a ($(du -k $inst/lib/libSDL3.a | cut -f1) KB), $(ls $stage | tr '\n' ' ')"
