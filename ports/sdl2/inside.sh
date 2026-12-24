#!/bin/sh
# ports/sdl2/build.sh's part in the mynos-dosbox container: SDL 3's library
# copied with its names renamed, sdl2-compat built over it as a static
# library, then sdl2test and some of sdl2-compat's tests, linked with both
# and libmynos.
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
w=/mynos/build/sdl2-$arch
src=$w/sdl2-compat-2.32.76
sdl3=/mynos/build/sdl3-$arch/inst
inst=$w/inst
stage=$w/stage
obj=$w/obj
jobs=${JOBS:-$(nproc)}
# as MyNOS's programs (mynos.mk), and as ports/sdl3/inside.sh
ldflags="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls"
mynos_libs="-L$tree/mynos-lib/lib -lmynos"
mynos_inc="-I$tree/mynos-lib/include"

if ! command -v cmake >/dev/null 2>&1 || ! command -v ninja >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq &&
    apt-get install -y -qq --no-install-recommends cmake ninja-build >/dev/null
fi
mkdir -p $obj $stage $inst/lib $inst/bin

# SDL 3 under other names: one object of all of it, its names SDL_x made
# SDL3R_x, what it keeps for itself (hidden) made local, so that nothing in
# it is a name of SDL 2's
r=$inst/lib/libSDL3-for-sdl2.a
if [ ! -f $r ] || [ $sdl3/lib/libSDL3.a -nt $r ]; then
    $t-ld -r --whole-archive $sdl3/lib/libSDL3.a -o $obj/sdl3.o
    $t-nm -g --defined-only $obj/sdl3.o |
        awk '$3 ~ /^SDL_/ { print $3, "SDL3R_" substr($3, 5) }' > $obj/sdl3.names
    $t-objcopy --localize-hidden --redefine-syms=$obj/sdl3.names $obj/sdl3.o $obj/sdl3r.o
    rm -f $r.part
    $t-ar rcs $r.part $obj/sdl3r.o && mv $r.part $r
    rm -f $obj/sdl3.o
fi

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
export PKG_CONFIG_LIBDIR=/nonexistent PKG_CONFIG_PATH=

# (only the static library and SDL2_test: sdl2-compat's shared one, its
# usual form, is not wanted)
if [ ! -f $obj/build.ninja ]; then
  cmake -S $src -B $obj -G Ninja -DCMAKE_TOOLCHAIN_FILE=$w/toolchain.cmake \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$inst \
    -DCMAKE_C_FLAGS="$mynos_inc -DSDL2COMPAT_STATIC_SDL3" \
    -DSDL3_INCLUDE_DIRS=$sdl3/include \
    -DSDL2COMPAT_STATIC=ON -DSDL2COMPAT_TESTS=OFF -DSDL2COMPAT_X11=OFF \
    -DSDL2COMPAT_INSTALL=OFF \
    > $w/cmake.log 2>&1 || { tail -40 $w/cmake.log; exit 1; }
fi
cmake --build $obj -j $jobs --target SDL2-static SDL2_test SDL2main > $w/build.log 2>&1 ||
    { grep -B2 -A12 -m3 "error\|FAILED" $w/build.log | head -80; exit 1; }
mkdir -p $inst/include/SDL2
cp $src/include/SDL2/*.h $inst/include/SDL2/
cp $obj/include/SDL2/*.h $inst/include/SDL2/        # (generated: they win)
cp $obj/libSDL2.a $obj/libSDL2_test.a $obj/libSDL2main.a $inst/lib/

# no name defined in both SDL 2 and SDL 3 as renamed
$t-nm -g --defined-only $inst/lib/libSDL2.a | awk 'NF == 3 { print $3 }' | sort -u > $obj/sdl2.defs
$t-nm -g --defined-only $r | awk 'NF == 3 { print $3 }' | sort -u > $obj/sdl3r.defs
both=$(comm -12 $obj/sdl2.defs $obj/sdl3r.defs)
[ -z "$both" ] || { echo "ports/sdl2: in both SDL 2 and SDL 3: $both" >&2; exit 1; }

# what a port's build asks: sdl2-config, pkg-config's sdl2, CMake's SDL2
libs="$ldflags -L$inst/lib -lSDL2 -lSDL3-for-sdl2 -lpthread -lm $mynos_libs"
cat > $inst/bin/sdl2-config <<CFG
#!/bin/sh
# SDL 2.32.76 (sdl2-compat) for MyNOS (ports/sdl2): static, SDL 3 and
# libmynos with it
for a in "\$@"; do
  case "\$a" in
    --version) echo 2.32.76 ;;
    --prefix|--exec-prefix) echo $inst ;;
    --cflags) echo "-I$inst/include/SDL2 -I$inst/include -D_REENTRANT" ;;
    --libs|--static-libs) echo "$libs" ;;
  esac
done
CFG
chmod +x $inst/bin/sdl2-config
mkdir -p $inst/lib/pkgconfig $inst/lib/cmake/SDL2
cat > $inst/lib/pkgconfig/sdl2.pc <<PC
prefix=$inst
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: sdl2
Description: SDL 2 (sdl2-compat on SDL 3) for MyNOS
Version: 2.32.76
Libs: $libs
Cflags: -I\${includedir}/SDL2 -I\${includedir} -D_REENTRANT
PC
cat > $inst/lib/cmake/SDL2/SDL2Config.cmake <<CM
# SDL 2 (sdl2-compat on SDL 3) for MyNOS, static
set(SDL2_FOUND TRUE)
set(SDL2_VERSION 2.32.76)
set(SDL2_INCLUDE_DIRS "$inst/include/SDL2;$inst/include")
set(SDL2_LIBRARIES "$libs")
if(NOT TARGET SDL2::SDL2)
  add_library(SDL2::SDL2 INTERFACE IMPORTED)
  set_target_properties(SDL2::SDL2 PROPERTIES
    INTERFACE_INCLUDE_DIRECTORIES "$inst/include/SDL2;$inst/include"
    INTERFACE_COMPILE_DEFINITIONS "_REENTRANT"
    INTERFACE_LINK_LIBRARIES "$libs")
  add_library(SDL2::SDL2-static ALIAS SDL2::SDL2)
  add_library(SDL2::SDL2main INTERFACE IMPORTED)
endif()
CM
printf 'set(PACKAGE_VERSION 2.32.76)\nset(PACKAGE_VERSION_COMPATIBLE TRUE)\n' \
    > $inst/lib/cmake/SDL2/SDL2ConfigVersion.cmake

# sdl2test, and sdl2-compat's tests that need nothing MyNOS lacks
cflags=$($inst/bin/sdl2-config --cflags)
$t-gcc -O2 -Wall /mynos/ports/sdl2/sdl2test.c -o $stage/sdl2test $cflags $libs
for p in testsprite2 testdraw2 testwm2 checkkeys loopwave testscale testrendertarget \
         testaudioinfo testmouse; do
    f=$src/test/$p.c
    [ -f $f ] || continue
    u=; grep -q testutils.h $f && u=$src/test/testutils.c
    $t-gcc -O2 -w $f $u -o $stage/$p $cflags -L$inst/lib -lSDL2_test $libs
done
cp $src/test/icon.bmp $src/test/sample.bmp $src/test/sample.wav $stage/
for f in $stage/*; do [ -x "$f" ] && $t-strip "$f"; done; true
echo "ports/sdl2: $inst/lib/libSDL2.a ($(du -k $inst/lib/libSDL2.a | cut -f1) KB), $(ls $stage | tr '\n' ' ')"
