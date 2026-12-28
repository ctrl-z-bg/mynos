#!/bin/sh
# ports/wine/build.sh's part in the mynos-dosbox container: Wine's tools for
# the build host first (widl, winegcc, wrc...), then Wine for MyNOS with
# them: the Unix half with musl-cross-make's gcc, the PE half with
# llvm-mingw.
# Usage: inside.sh ARCH TREE (TREE: where that architecture's MyNOS was
# built, relative to /mynos)
set -eu
arch=$1
tree=/mynos/$2
t=$arch-linux-musl
w=/mynos/build/wine-$arch
stage=$w/stage
log=$w/log
jobs=${JOBS:-$(nproc)}
mkdir -p $log

run() {     # NAME COMMAND...: its output in log/NAME.log, the end shown if it fails
    n=$1; shift
    if ("$@") >$log/$n.log 2>&1; then echo "inside.sh: $n"
    else echo "inside.sh: $n failed"; tail -40 $log/$n.log; exit 1; fi
}
tools() {
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq && apt-get install -y -qq --no-install-recommends flex bison gcc make xz-utils \
        libfreetype-dev pkg-config
}
run tools tools

# ---- the build host's tools ----
# (with FreeType: sfnt2fon makes Wine's bitmap fonts from its TrueType ones
# once Wine for MyNOS has FreeType, mynos-m3mx.23; tools made without it
# are made again)
[ -f $w/tools/.freetype ] || rm -rf $w/tools
mkdir -p $w/tools
host_tools() {
    cd $w/tools &&
    { [ -f Makefile ] || ../wine/configure --enable-win64 --without-x --without-mingw \
        --disable-tests --without-unwind; } &&
    make -j$jobs __tooldeps__ && : > .freetype
}
[ -x $w/tools/tools/winegcc/winegcc ] || run host-tools host_tools

# ---- Wine for MyNOS ----
# (the vendor "mynos" in the host's name: the patch's case, no preloader,
# position-independent programs; MyNOS's libc named as their interpreter,
# whatever it is: ld-mynos takes /lib's. The Unix libraries' own folder as
# their RPATH: each needs ntdll.so by name, which wine loaded by its path;
# glibc finds it by its SONAME, musl only by a search, which then sees the
# same file and takes the one loaded: without it ws2_32.so did not load,
# mynos-m3mx.16. Absolute, as the prefix is: $ORIGIN would have to pass
# configure's shell, make and the link's shell. Then X's client libraries'
# folder, the package xlibs's, and /usr/local/lib, pkgsrc's: libX11 and
# libXext needed by winex11.so, the others and FreeType loaded by name
# (dlopen), which MyNOS's loader looks for along the program's RPATH, as it
# takes no LD_LIBRARY_PATH: mynos-m3mx.23)
xd=/mynos/build/xlibs-$arch/deps
ft=$w/ft
export PATH=$w/llvm-mingw/bin:$PATH
mkdir -p $w/cross
cross() {
    cd $w/cross &&
    { [ -f Makefile ] || ../wine/configure --host=$arch-mynos-linux-musl --with-wine-tools=$w/tools \
        --enable-archs=$arch --prefix=/usr/local/pkg/wine --disable-tests --disable-win16 \
        CC=$t-gcc AR=$t-ar RANLIB=$t-ranlib STRIP=$t-strip \
        CFLAGS="-O2 -fPIC" \
        LDFLAGS="-Wl,--hash-style=gnu -Wl,-z,max-page-size=4096 -Wl,--dynamic-linker=/lib/libc.mynos.2.so -Wl,-rpath,/usr/local/pkg/wine/lib/wine/$arch-unix:/usr/local/pkg/xlibs/lib:/usr/local/lib -Wl,-rpath-link,$xd/lib:$ft/lib" \
        --with-x --x-includes=$xd/include --x-libraries=$xd/lib \
        FREETYPE_CFLAGS="-I$ft/include/freetype2" FREETYPE_LIBS="-L$ft/lib -lfreetype" \
        --without-alsa --without-capi --without-coreaudio --without-cups --without-dbus --without-ffmpeg \
        --without-fontconfig --without-gettext --without-gphoto --without-gnutls \
        --without-gssapi --without-gstreamer --without-inotify --without-krb5 --without-netapi \
        --without-opencl --without-opengl --without-oss --without-pcap --without-pcsclite --without-pulse \
        --without-sane --without-sdl --without-udev --without-unwind --without-usb --without-v4l2 \
        --without-vulkan --without-wayland; } &&
    make -j$jobs
}
run cross cross
rm -rf $stage
install_it() { cd $w/cross && make install DESTDIR=$stage; }
run install install_it
p=$stage/usr/local/pkg/wine
# what running programs does not need: the headers and import libraries
# (for building with winegcc), the manual pages, the desktop's files; the
# links of bin (MyNOS's disks have none: the package's BINARIES name the
# loader, lib/wine/ARCH-unix/wine)
rm -rf $p/include $p/share/man $p/share/applications
find $p/lib -name '*.a' -delete
find $p/bin -type l -delete
# stripped: the Unix half with musl's strip, the PE half with llvm's
find $p -name '*.so' -exec $t-strip --strip-unneeded {} +
$t-strip --strip-unneeded $p/lib/wine/$arch-unix/wine $p/bin/wineserver
find $p/lib/wine/$arch-windows -type f \( -name '*.dll' -o -name '*.exe' -o -name '*.drv' -o -name '*.sys' \
    -o -name '*.ocx' -o -name '*.cpl' -o -name '*.acm' -o -name '*.ax' -o -name '*.tlb' -o -name '*.ds' \) \
    -exec llvm-strip --strip-debug {} + 2>/dev/null || true
cp $w/wine/COPYING.LIB $w/wine/LICENSE $stage/ 2>/dev/null || true
echo "inside.sh: $(du -sh $p | cut -f1) in $p"
