#!/bin/sh
# ports/scummvm/build.sh's part in the mynos-dosbox container: zlib,
# libogg and libvorbis, then ScummVM on ports/sdl2's SDL 2 (sdl2-compat on
# SDL 3, MyNOS's drivers; built first), all with musl-cross-make's compilers for ARCH,
# linked with libmynos.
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
w=/mynos/build/scummvm-$arch
inst=/mynos/build/sdl2-$arch/inst         # ports/sdl2's
deps=$w/deps
sv=$w/scummvm-2026.4.0
stage=$w/stage
export CC=$t-gcc CXX=$t-g++ AR=$t-ar RANLIB=$t-ranlib STRIP=$t-strip
# as MyNOS's programs (mynos.mk): static, at 0x40000000, libmynos's
# stdio in place of musl's
# (readlink: musl's realpath asks for it after libmynos has been searched,
# and would get musl's, a call MyNOS has not)
ldflags="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls -Wl,-u,readlink"
mkdir -p $stage $deps
jobs=$(nproc)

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
# Its data (the engines' files) is read from /home/user/scummvm/data, which
# try.sh fills; saved games and scummvm.ini go under $HOME (sh: /home/user).
engines=scumm,scumm_7_8,sky,queen,lure,drascula,dreamweb,cge,cge2
# (configured on another SDL, ports/sdl's 1.2 before 2026-12-24, or with
# OpenGL output: again)
[ -f $sv/config.mk ] && ! grep -q "opengl-mode=none" $sv/config.mk && rm -f $sv/.mynos-configured
[ -f $sv/config.mk ] && ! grep -q "$inst" $sv/config.mk && rm -f $sv/.mynos-configured
if [ ! -f $sv/config.mk ] || [ ! -f $sv/.mynos-configured ]; then
  (cd $sv && LDFLAGS="$ldflags" CXXFLAGS="-O2" ./configure --host=$t --backend=sdl \
     --enable-static --with-sdl-prefix=$inst \
     --prefix=/home/user/scummvm --datadir=/home/user/scummvm/data \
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
     --disable-readline --opengl-mode=none --disable-opengl-game --disable-tinygl --disable-lua \
     --disable-translation --disable-eventrecorder --disable-updates \
     >/tmp/scummvm-configure.log 2>&1) || { tail -40 /tmp/scummvm-configure.log; exit 1; }
  touch $sv/.mynos-configured
  sed -n '/^Engines (builtin)/,/^$/p' /tmp/scummvm-configure.log
  grep -E '^(Backend|Building|Checking).*(sdl|SDL|zlib|vorbis|Ogg|static)' /tmp/scummvm-configure.log | head
fi
# linked again every time: SDL's libraries and libmynos may have changed, which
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
