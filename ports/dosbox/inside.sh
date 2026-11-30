#!/bin/sh
# ports/dosbox/build.sh's part in the mynos-dosbox container: SDL 1.2.15
# (MyNOS's drivers, a static library), a C++ test program, then DOSBox,
# all with musl-cross-make's compilers for ARCH, linked with libmynos.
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
sdl=$w/SDL-1.2.15
inst=$w/sdl-inst
stage=$w/stage
export CC=$t-gcc CXX=$t-g++ AR=$t-ar RANLIB=$t-ranlib STRIP=$t-strip
# as MyNOS's programs (mynos.mk): static, at 0x40000000, libmynos's
# stdio in place of musl's
ldflags="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close"
mynos_libs="-L$tree/mynos-lib/lib -lmynos"
mynos_inc="-I$tree/mynos-lib/include"
mkdir -p $stage

# ---- SDL: its configure for the C library's checks, its sources built here ----
if [ ! -f $inst/lib/libSDL.a ] || [ -n "$(find $sdl/src -newer $inst/lib/libSDL.a -name '*.c' | head -1)" ]; then
  if [ ! -f $sdl/include/SDL_config.h.mynos ]; then
    # (SDL's config.sub is 2012's: it does not know musl; automake's does)
    for f in config.sub config.guess; do
        g=$(ls /usr/share/automake-*/$f 2>/dev/null | head -1)
        [ -n "$g" ] && cp "$g" $sdl/build-scripts/$f
    done
    (cd $sdl && ./configure --host=$t --prefix=$inst --disable-shared --enable-static \
       --disable-video-x11 --disable-video-dga --disable-video-fbcon --disable-video-directfb \
       --disable-video-ps2gs --disable-video-ps3 --disable-video-svga --disable-video-vgl \
       --disable-video-wscons --disable-video-aalib --disable-video-caca --disable-video-qtopia \
       --disable-video-opengl --disable-input-events --disable-input-tslib --disable-ipod \
       --enable-video-dummy --disable-oss --disable-alsa --disable-esd --disable-pulseaudio \
       --disable-arts --disable-nas --disable-diskaudio --disable-mintaudio \
       --enable-dummyaudio --disable-joystick --disable-cdrom --disable-loadso \
       --enable-pthreads --disable-pth --disable-nasm --disable-altivec --disable-rpath \
       --disable-esd-shared --disable-alsa-shared --disable-pulseaudio-shared \
       >/tmp/sdl-configure.log 2>&1) || { tail -30 /tmp/sdl-configure.log; exit 1; }
    cat >> $sdl/include/SDL_config.h <<'CFG'

/* MyNOS (ports/dosbox): its drivers */
#define SDL_VIDEO_DRIVER_MYNOS 1
#define SDL_AUDIO_DRIVER_MYNOS 1
/* no CD-ROM and no joystick, but their calls there (DOSBox's SDL_Init
   asks for the CD-ROM): SDL's dummy drivers, which find none */
#undef SDL_CDROM_DISABLED
#define SDL_CDROM_DUMMY 1
#undef SDL_JOYSTICK_DISABLED
#define SDL_JOYSTICK_DUMMY 1
CFG
    touch $sdl/include/SDL_config.h.mynos
  fi
  rm -rf $w/sdl-obj && mkdir -p $w/sdl-obj $inst/lib $inst/include/SDL $inst/bin
  (cd $sdl && for f in src/*.c src/audio/*.c src/cdrom/*.c src/cpuinfo/*.c src/events/*.c \
        src/file/*.c src/joystick/*.c src/stdlib/*.c src/thread/*.c src/timer/*.c src/video/*.c \
        src/audio/mynos/*.c src/audio/dummy/*.c src/video/mynos/*.c src/video/dummy/*.c \
        src/joystick/dummy/*.c src/cdrom/dummy/*.c src/loadso/dummy/*.c \
        src/thread/pthread/*.c src/timer/unix/*.c; do
     # (GCC 14 makes errors of what 2012's C was allowed: warnings again)
     $CC -O2 -w -Wno-error=incompatible-pointer-types -Wno-error=int-conversion \
         -Wno-error=implicit-function-declaration -D_GNU_SOURCE=1 -D_REENTRANT \
         -Iinclude $mynos_inc -c "$f" \
         -o $w/sdl-obj/$(echo "$f" | tr / _ | sed 's/\.c$/.o/') || exit 1
   done)
  rm -f $inst/lib/libSDL.a
  $AR rcs $inst/lib/libSDL.a $w/sdl-obj/*.o
  cp $sdl/include/*.h $inst/include/SDL/
  cat > $inst/bin/sdl-config <<CFG
#!/bin/sh
# SDL 1.2.15 for MyNOS (ports/dosbox): static, with libmynos
case "\$1" in
  --version) echo 1.2.15 ;;
  --prefix|--exec-prefix) echo $inst ;;
  --cflags) echo "-I$inst/include/SDL -D_GNU_SOURCE=1 -D_REENTRANT" ;;
  --libs|--static-libs) echo "-L$inst/lib -lSDL -lpthread $mynos_libs" ;;
esac
CFG
  chmod +x $inst/bin/sdl-config
  echo "inside.sh: libSDL.a, $(ls $w/sdl-obj | wc -l) objects"
fi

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

# ---- an SDL check: a window, its colours, the keys logged ----
cat > $w/sdltest.c <<'C'
#include <stdio.h>
#include "SDL.h"
int main(int argc, char **argv) {
    SDL_Surface *s;
    SDL_Event e;
    int i, frames = 0, done = 0;
    setvbuf(stdout, NULL, _IONBF, 0);
    if (SDL_Init(SDL_INIT_VIDEO) < 0) { printf("sdltest: %s\n", SDL_GetError()); return 1; }
    printf("sdltest: video driver %s\n", SDL_VideoDriverName((char[32]){0}, 32));
    SDL_WM_SetCaption("SDL on MyNOS", NULL);
    s = SDL_SetVideoMode(320, 200, 8, SDL_SWSURFACE);
    if (!s) { printf("sdltest: %s\n", SDL_GetError()); return 1; }
    printf("sdltest: %dx%d, %d bits\n", s->w, s->h, s->format->BitsPerPixel);
    SDL_EnableUNICODE(1);
    while (!done && frames < (argc > 1 ? atoi(argv[1]) : 1000000)) {
        SDL_Rect r;
        for (i = 0; i < 8; i++) {
            r.x = (Sint16)(i * 40); r.y = 0; r.w = 40; r.h = 200;
            SDL_FillRect(s, &r, SDL_MapRGB(s->format, (Uint8)((i & 1) * 255 ^ frames),
                                           (Uint8)((i & 2) * 127), (Uint8)((i & 4) * 63)));
        }
        SDL_Flip(s);
        while (SDL_PollEvent(&e)) {
            if (e.type == SDL_KEYDOWN || e.type == SDL_KEYUP)
                printf("sdltest: key %s %s (%d) mod %x unicode %d\n",
                       e.type == SDL_KEYDOWN ? "down" : "up",
                       SDL_GetKeyName(e.key.keysym.sym), e.key.keysym.sym,
                       e.key.keysym.mod, e.key.keysym.unicode);
            else if (e.type == SDL_MOUSEBUTTONDOWN)
                printf("sdltest: button %d at %d,%d\n", e.button.button, e.button.x, e.button.y);
            else if (e.type == SDL_QUIT) done = 1;
            if (e.type == SDL_KEYDOWN && e.key.keysym.sym == SDLK_ESCAPE) done = 1;
        }
        SDL_Delay(20);
        frames++;
    }
    printf("sdltest: %d frames\n", frames);
    SDL_Quit();
    return 0;
}
C
$CC -O2 $w/sdltest.c -o $stage/sdltest $($inst/bin/sdl-config --cflags) $ldflags \
    $($inst/bin/sdl-config --libs)
$STRIP $stage/sdltest
echo "inside.sh: hello++ and sdltest built"

# ---- DOSBox: its configure (SDL through our sdl-config), its make ----
db=$w/dosbox-0.74-3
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
