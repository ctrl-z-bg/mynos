#!/bin/sh
# ports/mynox-x/build.sh's part in the mynos-dosbox container: libXpm,
# libXaw and ncurses, then xterm, twm and xclock, static, linked with
# libmynos as ports/xserver links Xmynos and xeyes; the bitmap fonts made
# here (bdftopcf, mkfontdir: Debian's). Over ports/xserver's libraries,
# read only.
# Usage: inside.sh ARCH TREE (TREE: where that architecture's MyNOS was
# built, relative to /mynos)
set -eu
arch=$1
tree=/mynos/$2
case $arch in
    i386) t=i686-linux-musl ;;
    *) t=$arch-linux-musl ;;
esac
x=/mynos/build/xserver-$arch                 # ports/xserver's (read only)
w=/mynos/build/mynox-x-$arch
deps=$w/deps
root=$w/root
log=$w/log
jobs=${JOBS:-$(nproc)}
mkdir -p $deps/lib/pkgconfig $log
rm -rf $root; mkdir -p $root/usr/bin $root/usr/share/X11 $root/usr/share/fonts/X11/misc

run() {     # NAME COMMAND...: its output in log/NAME.log, the end shown if it fails
    n=$1; shift
    if ("$@") >$log/$n.log 2>&1; then echo "inside.sh: $n"
    else echo "inside.sh: $n failed"; tail -40 $log/$n.log; exit 1; fi
}
tools() {
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq &&
    apt-get install -y -qq --no-install-recommends pkg-config xz-utils bison flex \
        xfonts-utils ncurses-bin gettext
}
run tools tools

export PKG_CONFIG_LIBDIR=$deps/lib/pkgconfig:$x/deps/lib/pkgconfig:$x/deps/share/pkgconfig PKG_CONFIG_PATH=
export PKG_CONFIG="pkg-config --static"
export CC=$t-gcc AR=$t-ar RANLIB=$t-ranlib CFLAGS="-O2 -D__MYNOS__" xorg_cv_malloc0_returns_null=no
export CPPFLAGS="-I$tree/mynos-lib/include -I$deps/include -I$x/deps/include"
# as MyNOS's programs (mynos.mk), ports/xserver's way: static, at
# 0x40000000, libmynos before musl wherever the link names libc
mkdir -p $deps/mynos
echo "GROUP ( $tree/mynos-lib/lib/libmynos.a $($t-gcc -print-file-name=libc.a) )" > $deps/mynos/libc.a
ldflags="-L$deps/mynos -L$deps/lib -L$x/deps/lib -static -no-pie -Wl,-Ttext-segment=0x40000000 \
 -Wl,-z,noseparate-code -Wl,--build-id=none -Wl,-u,__stdio_read -Wl,-u,__stdio_write \
 -Wl,-u,__stdout_write -Wl,-u,__stdio_seek -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls \
 -Wl,--gc-sections"

lib() {     # FOLDER [configure's arguments], once
    d=$1; shift
    [ -f $w/$d/.built ] || run $d auto $d "$@"
}
auto() {
    cd $w/$1 && shift &&
    ./configure --host=$t --prefix=$deps --disable-shared --enable-static --disable-docs \
        --disable-specs "$@" &&
    make -j$jobs && make install && : > .built
}
lib libXpm --disable-open-zfile --disable-stat-zfile
lib libXaw --disable-xaw6
# ncurses for xterm's tgetent: no terminfo files, xterm's and vt100's
# entries compiled in (fallbacks)
lib ncurses --without-shared --without-debug --without-cxx --without-cxx-binding \
    --without-ada --without-progs --without-tests --without-manpages --disable-db-install \
    --with-fallbacks=xterm,xterm-256color,vt100 --with-termlib

app() {     # FOLDER PROGRAM (its path there) [configure's arguments]: the program, stripped, in usr/bin
    d=$1 p=$2; shift 2
    cd $w/$d && { [ -f Makefile ] || ./configure --host=$t --prefix=/usr \
        --datarootdir=/usr/share --sysconfdir=/etc "$@" LDFLAGS="$ldflags"; } &&
    rm -f $p && make -j$jobs && $t-strip -o $root/usr/bin/${p##*/} $p
}
run xterm app xterm xterm --disable-setuid --disable-setgid --without-utempter \
    --without-xft --disable-freetype --without-xpm --disable-luit --disable-imake \
    --disable-desktop --with-app-defaults=/usr/share/X11/app-defaults \
    --with-icondir=/usr/share/icons --with-pixmapdir=/usr/share/pixmaps \
    LIBS="$($PKG_CONFIG --libs xaw7 xmu xt x11 xpm) -ltinfow" CPPFLAGS="$CPPFLAGS -I$deps/include/ncursesw"
mkdir -p $root/usr/share/X11/app-defaults
for a in XTerm UXTerm XTerm-color; do
    [ ! -f $w/xterm/$a.ad ] || cp $w/xterm/$a.ad $root/usr/share/X11/app-defaults/$a
done
# Alt-x as Esc then x, as MyNOS's console sends it: Emacs's M-x. (xterm's
# own way, the 8th bit set, reaches a program as "ø")
printf '\n! MyNOX: Alt sends Esc first (Emacs'"'"'s Meta)\n*metaSendsEscape: true\n' >> $root/usr/share/X11/app-defaults/XTerm
run twm app twm src/twm YACC="bison -y"
mkdir -p $root/usr/share/X11/twm
# (a new window placed by twm: without the first line it asks where, a grid that
# follows the pointer until a click, and a program that opens a window waits)
{ echo RandomPlacement; cat $w/twm/src/system.twmrc; } > $root/usr/share/X11/twm/system.twmrc
run xclock app xclock xclock --without-xft --without-xkb
[ ! -f $w/xclock/app-defaults/XClock ] || cp $w/xclock/app-defaults/XClock $root/usr/share/X11/app-defaults/

# the server, xeyes and the keymaps: ports/xserver's
cp $x/stage/bin/Xmynos $x/stage/bin/xeyes $root/usr/bin/
mkdir -p $root/usr/share/X11/xkb && cp $x/stage/xkb/*.xkm $root/usr/share/X11/xkb/

# Xlib's locale files (UTF-8 and C: its input method, compose), where
# XLOCALEDIR (startx) says
fonts_and_locale() {
    mkdir -p $root/usr/share/X11/locale
    for l in C en_US.UTF-8; do
        [ ! -d $x/deps/share/X11/locale/$l ] || cp -r $x/deps/share/X11/locale/$l $root/usr/share/X11/locale/
    done
    for f in locale.alias locale.dir compose.dir; do
        [ ! -f $x/deps/share/X11/locale/$f ] || cp $x/deps/share/X11/locale/$f $root/usr/share/X11/locale/
    done
    # the misc fonts: Unicode's and Latin 1's, not the Chinese, Japanese
    # and Korean ones (large); fixed and its friends by font-alias
    m=$root/usr/share/fonts/X11/misc
    for b in $w/font-misc-misc/*.bdf; do
        case $b in *ja.bdf|*ko.bdf|*/k14.bdf) continue ;; esac
        case $b in *ISO8859*) case $b in *ISO8859-1.bdf) ;; *) continue ;; esac ;; esac
        bdftopcf -t $b | gzip -9n > $m/$(basename $b .bdf).pcf.gz
    done
    cp $w/font-alias/misc/fonts.alias $m/fonts.alias
    mkfontdir $m
}
run fonts fonts_and_locale
for c in xterm twm xclock; do cp $w/$c/COPYING $root/usr/share/X11/COPYING-$c 2>/dev/null || :; done
cp $x/stage/COPYING $root/usr/share/X11/COPYING-xserver
