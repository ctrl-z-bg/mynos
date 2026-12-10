#!/bin/sh
# ports/dosbox/build.sh's part in the mynos-dosbox container: a C++ test
# program, then DOSBox on ports/sdl's SDL (build/sdl-ARCH/inst), with
# musl-cross-make's compilers for ARCH, linked with libmynos.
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
w=/mynos/build/dosbox-$arch
inst=/mynos/build/sdl-$arch/inst          # ports/sdl's
stage=$w/stage
export CC=$t-gcc CXX=$t-g++ AR=$t-ar RANLIB=$t-ranlib STRIP=$t-strip
# as MyNOS's programs (mynos.mk): static, at 0x40000000, libmynos's
# stdio in place of musl's
ldflags="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls"
mynos_libs="-L$tree/mynos-lib/lib -lmynos"
mynos_inc="-I$tree/mynos-lib/include"
mkdir -p $stage

# ---- the toolchain's check: C++ (iostream, exceptions, a thread) in MyNOS ----
cat > $w/hello.cpp <<'CPP'
#include <iostream>
#include <string>
#include <vector>
#include <stdexcept>
#include <thread>
int main(int argc, char **argv) {
    std::vector<std::string> v;
    for (int i = 0; i < argc; i++) v.push_back(argv[i]);
    try { throw std::runtime_error("an exception"); }
    catch (const std::exception &e) { std::cout << "hello++: caught " << e.what() << "\n"; }
    int n = 0;
    std::thread t([&n] { n = 42; });
    t.join();
    std::cout << "hello++: " << v.size() << " arguments, a thread gave " << n << std::endl;
    return 0;
}
CPP
$CXX -O2 $w/hello.cpp -o $stage/hello++ $ldflags -pthread $mynos_libs
$STRIP $stage/hello++

# ---- DOSBox: its configure (SDL through our sdl-config), its make ----
db=$w/dosbox-0.74-3
# (configured again if it was on another SDL: before ports/sdl, its own)
[ -f $db/Makefile ] && ! grep -q "$inst" $db/Makefile && rm -f $db/Makefile
if [ ! -f $db/Makefile ]; then
  # (C++98: DOSBox's tables narrow in braces, an error since C++11)
  (cd $db && ./configure --host=$t --with-sdl-prefix=$inst \
     --disable-opengl --disable-alsa-midi --disable-debug --enable-core-inline \
     CXXFLAGS="-O2 -std=gnu++98 -Wno-narrowing -w" CFLAGS="-O2 -w" \
     LDFLAGS="$ldflags" LIBS="$mynos_libs" >/tmp/dosbox-configure.log 2>&1) ||
    { tail -30 /tmp/dosbox-configure.log; exit 1; }
  grep -e 'checking for SDL' -e 'dynamic' -e 'core' /tmp/dosbox-configure.log | tail -8
fi
# no nice levels on MyNOS: no setpriority (Linux's call 141, which the
# kernel lacks: a message on the console each time DOSBox started)
if grep -q '^#define C_SET_PRIORITY 1' $db/config.h; then
  sed -i 's|^#define C_SET_PRIORITY 1|/* MyNOS: no setpriority */|' $db/config.h
fi
# linked again every time: libSDL.a and libmynos may have changed, which its
# make does not know
rm -f $db/src/dosbox
make -C $db -j"$(nproc)" >/tmp/dosbox-make.log 2>&1 ||
  { grep -B2 -A6 -e 'error' /tmp/dosbox-make.log | head -60; exit 1; }
$STRIP -o $stage/dosbox.elf $db/src/dosbox
echo "inside.sh: dosbox.elf, $(wc -c < $stage/dosbox.elf) bytes"
