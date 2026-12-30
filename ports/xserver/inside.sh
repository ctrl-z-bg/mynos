#!/bin/sh
# ports/xserver/build.sh's part in the mynos-dosbox container: the
# libraries, the X server and xeyes, with musl-cross-make's gcc for ARCH,
# static, linked with libmynos; and the keymaps, compiled here with
# Debian's xkbcomp, so that MyNOS needs neither it nor its data.
# Usage: inside.sh ARCH TREE (TREE: where that architecture's MyNOS was
# built, relative to /mynos)
set -eu
arch=$1
tree=/mynos/$2
case $arch in
    i386) t=i686-linux-musl; cpu=x86 ;;
    *) t=$arch-linux-musl; cpu=$arch ;;
esac
w=/mynos/build/xserver-$arch
deps=$w/deps
stage=$w/stage
log=$w/log
jobs=${JOBS:-$(nproc)}
mkdir -p $deps/lib/pkgconfig $log $stage/bin $stage/xkb

run() {     # NAME COMMAND...: its output in log/NAME.log, the end shown if it fails
    n=$1; shift
    if ("$@") >$log/$n.log 2>&1; then echo "inside.sh: $n"
    else echo "inside.sh: $n failed"; tail -40 $log/$n.log; : > $w/failed; return 1; fi
}
level() { wait; [ ! -f $w/failed ] || exit 1; }     # (those before it are done)
rm -f $w/failed
tools() {
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq &&
    apt-get install -y -qq --no-install-recommends meson ninja-build pkg-config xz-utils \
        python3-packaging x11-xkb-utils xkb-data
}
run tools tools || exit 1

export PKG_CONFIG_LIBDIR=$deps/lib/pkgconfig:$deps/share/pkgconfig PKG_CONFIG_PATH= PKG_CONFIG="pkg-config --static"
export CC=$t-gcc AR=$t-ar RANLIB=$t-ranlib CFLAGS="-O2 -D__MYNOS__" xorg_cv_malloc0_returns_null=no
export xorg_cv_cc_flag__Werror=no

# as MyNOS's programs (mynos.mk): static, at 0x40000000, libmynos's stdio
# in place of musl's
# (libc: libmynos first, then musl, wherever the link names it)
mkdir -p $deps/mynos
echo "GROUP ( $tree/mynos-lib/lib/libmynos.a $($t-gcc -print-file-name=libc.a) )" > $deps/mynos/libc.a
ldflags="-L$deps/mynos -static -no-pie -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls -Wl,--gc-sections"
cat > $deps/cross.ini <<X
[binaries]
c='$t-gcc'
ar='$t-ar'
strip='$t-strip'
pkg-config=['pkg-config','--static']
[built-in options]
c_args=['-D__MYNOS__','-I$tree/mynos-lib/include','-I$deps/include']
c_link_args=['-static','-L$deps/lib']
[properties]
needs_exe_wrapper=true
[host_machine]
system='linux'
cpu_family='$cpu'
cpu='$cpu'
endian='little'
X

# an autotools library, once
lib() {     # FOLDER [configure's arguments]
    d=$1; shift
    [ -f $w/$d/.built ] || run $d auto $d "$@"
}
auto() {
    cd $w/$1 && shift &&
    ./configure --host=$t --prefix=$deps --disable-shared --enable-static --disable-docs \
        --disable-specs --disable-devel-docs --without-xmlto --without-fop "$@" &&
    make -j$jobs && make install && : > .built
}
zlib() { cd $w/zlib && CFLAGS=-O2 ./configure --static --prefix=$deps && make -j$jobs install && : > .built; }
mesonlib() { # FOLDER [meson's arguments], once
    d=$1; shift
    [ -f $w/$d/.built ] || run $d with_meson $d "$@"
}
with_meson() {
    cd $w/$1 && shift && rm -rf _b &&
    env -u CFLAGS meson setup _b --cross-file $deps/cross.ini --prefix=$deps --libdir=lib --default-library=static \
        --buildtype=release "$@" && ninja -j$jobs -C _b install && : > .built
}
lib xorgproto & lib xcb-proto & lib xtrans & [ -f $w/zlib/.built ] || run zlib zlib &
lib libmd & mesonlib pixman -Dtests=disabled -Ddemos=disabled &
level
lib libXau & lib libfontenc & lib libICE &
level
lib libxcb --disable-selinux --without-doxygen & lib libXfont2 --disable-freetype --disable-fc & lib libSM --without-libuuid &
level
lib libX11 --disable-loadable-i18n --disable-loadable-xcursor --without-perl --disable-xf86bigfont
level
mesonlib libxkbfile & lib libXext & lib libXrender & lib libXfixes & lib libXt &
level
lib libXi & lib libXmu &
level

# ---- the server ----
server() {
    cd $w/xserver
    # (a tree set up before MIT-SHM was on: mynos-7wqy.60)
    grep -q "^#define MITSHM" _b/include/dix-config.h 2>/dev/null || rm -rf _b
    [ -f _b/build.ninja ] || env -u CFLAGS meson setup _b --cross-file $deps/cross.ini \
        --prefix=/usr/local/pkg/xserver --default-library=static --buildtype=release \
        -Dc_link_args="-L$deps/lib $ldflags" \
        -Dxmynos=true -Dxvfb=false -Dxorg=false -Dxephyr=false -Dxnest=false -Dxwin=false -Dxquartz=false \
        -Dglamor=false -Dglx=false -Ddri1=false -Ddri2=false -Ddri3=false -Ddrm=false -Dudev=false -Dudev_kms=false \
        -Dhal=false -Dsystemd_notify=false -Dsystemd_logind=false -Dpciaccess=false -Dvgahw=false -Dint10=false \
        -Dxdmcp=false -Dxdm-auth-1=false -Dinput_thread=false -Dmitshm=true -Ddga=false -Dlinux_apm=false \
        -Dlinux_acpi=false -Dagp=false -Dxselinux=false -Dxf86-input-inputtest=false -Dsha1=libmd \
        -Dipv6=false -Dlisten_tcp=false -Ddocs=false -Ddevel-docs=false \
        -Dxkb_dir=/usr/local/pkg/xserver/xkb -Dlog_dir=/tmp || return 1
    rm -f _b/hw/mynos/Xmynos         # (linked again: libmynos may have changed)
    ninja -j$jobs -C _b hw/mynos/Xmynos && $t-strip -o $stage/bin/Xmynos _b/hw/mynos/Xmynos
}
run server server || exit 1

xeyes() {
    cd $w/xeyes && [ -f Makefile ] ||
        ./configure --host=$t --prefix=/usr/local/pkg/xserver --without-present \
            LDFLAGS="$ldflags" || return 1
    rm -f xeyes; make -j$jobs && $t-strip -o $stage/bin/xeyes xeyes
}
run xeyes xeyes || exit 1

# the clipboard's test program (check.sh), not in the package
xcliptest() {
    mkdir -p $w/test &&
    $t-gcc -O2 -D__MYNOS__ -I$tree/mynos-lib/include -I$deps/include /mynos/ports/xserver/tests/xcliptest.c \
        -o $w/test/xcliptest -L$deps/lib $(pkg-config --static --libs xcb) $ldflags &&
    $t-strip $w/test/xcliptest
}
run xcliptest xcliptest || exit 1

# the keyboard's layouts, by MyNOS's names (/etc/keymap)
keymaps() {
    for l in us gb it de fr es pt ch se no dk fi be; do
        setxkbmap -rules evdev -model pc105 -layout $l -print >/dev/null 2>&1 || :
        printf 'xkb_keymap { xkb_keycodes { include "evdev+aliases(%s)" }; xkb_types { include "complete" }; xkb_compat { include "complete" }; xkb_symbols { include "pc+%s+inet(evdev)" }; };\n' \
            qwerty $l | xkbcomp -w 0 -I/usr/share/X11/xkb -xkm - $stage/xkb/$l.xkm || return 1
    done
}
run keymaps keymaps || exit 1
cp $w/xserver/COPYING $stage/COPYING
