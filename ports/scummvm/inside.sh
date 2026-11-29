#!/bin/sh
# ports/scummvm/build.sh's part in the mynos-dosbox container: SDL 1.2.15
# (MyNOS's drivers, a static library, as ports/dosbox/inside.sh builds
# it), zlib, libogg and libvorbis, then ScummVM, all with musl-cross-make's
# compilers for ARCH, linked with libmynos.
# Usage: inside.sh ARCH TREE (TREE: where that architecture's MyNOS was
# built, relative to /mynos)
set -eu
arch=$1
tree=/mynos/$2
case $arch in
    x86_64)  t=x86_64-linux-musl ;;
    aarch64) t=aarch64-linux-musl ;;
esac
w=/mynos/build/scummvm-$arch
sdl=$w/SDL-1.2.15
inst=$w/sdl-inst
deps=$w/deps
sv=$w/scummvm-2026.4.0
stage=$w/stage
export CC=$t-gcc CXX=$t-g++ AR=$t-ar RANLIB=$t-ranlib STRIP=$t-strip
# as MyNOS's programs (mynos.mk): static, at 0x40000000, libmynos's
# stdio in place of musl's
ldflags="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close"
mynos_libs="-L$tree/mynos-lib/lib -lmynos"
mynos_inc="-I$tree/mynos-lib/include"
mkdir -p $stage $deps
jobs=$(nproc)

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

/* MyNOS (ports/dosbox, ports/scummvm): its drivers */
#define SDL_VIDEO_DRIVER_MYNOS 1
#define SDL_AUDIO_DRIVER_MYNOS 1
/* no CD-ROM and no joystick, but their calls there: SDL's dummy
   drivers, which find none */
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
# SDL 1.2.15 for MyNOS (ports/scummvm): static, with libmynos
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

# ---- zlib, libogg, libvorbis: static, into deps ----
if [ ! -f $deps/lib/libz.a ]; then
  (cd $w/zlib-1.3.1 && CHOST=$t CFLAGS=-O2 ./configure --static --prefix=$deps >/tmp/zlib.log 2>&1 &&
     make -j$jobs libz.a >>/tmp/zlib.log 2>&1 && make install >>/tmp/zlib.log 2>&1) ||
    { tail -20 /tmp/zlib.log; exit 1; }
  echo "inside.sh: zlib"
fi
if [ ! -f $deps/lib/libogg.a ]; then
  (cd $w/libogg-1.3.5 && ./configure --host=$t --prefix=$deps --disable-shared --enable-static \
       CFLAGS=-O2 >/tmp/ogg.log 2>&1 && make -j$jobs >>/tmp/ogg.log 2>&1 &&
     make install >>/tmp/ogg.log 2>&1) || { tail -20 /tmp/ogg.log; exit 1; }
  echo "inside.sh: libogg"
fi
if [ ! -f $deps/lib/libvorbis.a ]; then
  (cd $w/libvorbis-1.3.7 && ./configure --host=$t --prefix=$deps --disable-shared --enable-static \
       --with-ogg=$deps --disable-oggtest --disable-docs --disable-examples \
       CFLAGS=-O2 >/tmp/vorbis.log 2>&1 && make -j$jobs >>/tmp/vorbis.log 2>&1 &&
     make install >>/tmp/vorbis.log 2>&1) || { tail -20 /tmp/vorbis.log; exit 1; }
  echo "inside.sh: libvorbis"
fi

# ---- ScummVM: the SDL backend, the freeware games' engines and SCUMM ----
# Its data (the engines' files) is read from /disk/scummvm/data, which
# try.sh fills; saved games and scummvm.ini go under $HOME (sh: /disk).
engines=scumm,scumm_7_8,sky,queen,lure,drascula,dreamweb,cge,cge2
if [ ! -f $sv/config.mk ] || [ ! -f $sv/.mynos-configured ]; then
  (cd $sv && LDFLAGS="$ldflags" CXXFLAGS="-O2" ./configure --host=$t --backend=sdl \
     --enable-static --with-sdl-prefix=$inst \
     --prefix=/disk/scummvm --datadir=/disk/scummvm/data \
     --disable-all-engines --enable-engine=$engines --disable-engine=he \
     --disable-detection-full --enable-release --disable-debug \
     --with-zlib-prefix=$deps --with-ogg-prefix=$deps --with-vorbis-prefix=$deps \
     --disable-tremor --disable-mad --disable-flac --disable-fribidi --disable-mpeg2 \
     --disable-a52 --disable-jpeg --disable-png --disable-gif --disable-theoradec \
     --disable-vpx --disable-faad --disable-freetype2 --disable-fluidsynth \
     --disable-fluidlite --disable-sonivox --disable-mt32emu --disable-timidity \
     --disable-seq-midi --disable-alsa --disable-sndio --disable-cloud --disable-libcurl \
     --disable-sdlnet --disable-enet --disable-discord --disable-tts --disable-taskbar \
     --disable-system-dialogs --disable-gtk --disable-libunity --disable-sparkle \
     --disable-readline --disable-opengl-game --disable-tinygl --disable-lua \
     --disable-translation --disable-eventrecorder --disable-updates \
     >/tmp/scummvm-configure.log 2>&1) || { tail -40 /tmp/scummvm-configure.log; exit 1; }
  touch $sv/.mynos-configured
  sed -n '/^Engines (builtin)/,/^$/p' /tmp/scummvm-configure.log
  grep -E '^(Backend|Building|Checking).*(sdl|SDL|zlib|vorbis|Ogg|static)' /tmp/scummvm-configure.log | head
fi
# linked again every time: libSDL.a and libmynos may have changed, which
# its make does not know
rm -f $sv/scummvm
make -C $sv -j$jobs >/tmp/scummvm-make.log 2>&1 ||
  { grep -B2 -A8 -e 'error' /tmp/scummvm-make.log | head -80; exit 1; }
mkdir -p $stage/scummvm/data
$STRIP -o $stage/scummvm/scummvm $sv/scummvm
# the engines' data files (dists/engine-data)
for f in drascula.dat lure.dat queen.tbl sky.cpt; do
    cp $sv/dists/engine-data/$f $stage/scummvm/data/
done
echo "inside.sh: scummvm, $(wc -c < $stage/scummvm/scummvm) bytes"
