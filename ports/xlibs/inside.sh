#!/bin/sh
# ports/xlibs/build.sh's part in the mynos-dosbox container: the libraries,
# shared, with musl-cross-make's gcc for ARCH.
# Usage: inside.sh ARCH
set -eu
arch=$1
tri=$arch; [ $arch = i386 ] && tri=i686            # (the musl cross compiler's name: i686 for the i386)
family=$arch; [ $arch = i386 ] && family=x86       # (meson's name for 32-bit x86)
t=$tri-linux-musl
w=/mynos/build/xlibs-$arch
deps=$w/deps
stage=$w/stage
log=$w/log
jobs=${JOBS:-$(nproc)}
mkdir -p $deps/lib/pkgconfig $deps/bin $log $stage/lib
run() {
    n=$1; shift
    if ("$@") >$log/$n.log 2>&1; then echo "inside.sh: $n"
    else echo "inside.sh: $n failed"; tail -40 $log/$n.log; : > $w/failed; return 1; fi
}
level() { wait; [ ! -f $w/failed ] || exit 1; }
rm -f $w/failed
tools() {
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq && apt-get install -y -qq --no-install-recommends meson ninja-build pkg-config xz-utils python3-packaging
}
run tools tools || exit 1
export PKG_CONFIG_LIBDIR=$deps/lib/pkgconfig:$deps/share/pkgconfig PKG_CONFIG_PATH=
export CC=$t-gcc CXX=$t-g++ AR=$t-ar RANLIB=$t-ranlib STRIP=$t-strip
export CFLAGS="-O2 -fPIC" CPPFLAGS="-I$deps/include" LDFLAGS="-L$deps/lib -Wl,-rpath,\$ORIGIN -Wl,--hash-style=gnu -Wl,-z,max-page-size=4096"
export xorg_cv_malloc0_returns_null=no xorg_cv_cc_flag__Werror=no
cat > $deps/cross.ini <<X
[binaries]
c='$t-gcc'
cpp='$t-g++'
ar='$t-ar'
strip='$t-strip'
pkg-config='pkg-config'
[built-in options]
c_args=['-O2','-fPIC','-I$deps/include']
c_link_args=['-L$deps/lib','-Wl,-rpath,\$ORIGIN','-Wl,--hash-style=gnu','-Wl,-z,max-page-size=4096']
[properties]
needs_exe_wrapper=true
[host_machine]
system='linux'
cpu_family='$family'
cpu='$tri'
endian='little'
X
lib() { d=$1; shift; [ -f $w/$d/.built ] || run $d auto $d "$@"; }
auto() {
    cd $w/$1 && shift &&
    ./configure --host=$t --prefix=$deps --enable-shared --disable-static --disable-docs \
        --disable-specs --disable-devel-docs --without-xmlto --without-fop "$@" &&
    make -j$jobs && make install && : > .built
}
mesonlib() { d=$1; shift; [ -f $w/$d/.built ] || run $d with_meson $d "$@"; }
with_meson() {
    cd $w/$1 && shift && rm -rf _b &&
    env -u CFLAGS -u LDFLAGS -u CPPFLAGS meson setup _b --cross-file $deps/cross.ini --prefix=$deps --libdir=lib \
        --default-library=shared --buildtype=release "$@" && ninja -j$jobs -C _b install && : > .built
}
zlib() { cd $w/zlib && CHOST=$t ./configure --shared --prefix=$deps && make -j$jobs install && : > .built; }
lib xorgproto & lib xcb-proto & lib xtrans & { [ -f $w/zlib/.built ] || run zlib zlib; } &
level
lib libXau & mesonlib pixman -Dtests=disabled -Ddemos=disabled -Dgtk=disabled -Dlibpng=disabled &
lib libpng --disable-tools --without-binconfigs &
level
lib libxcb --disable-selinux --without-doxygen --disable-devel-docs &
level
lib libX11 --disable-loadable-i18n --disable-loadable-xcursor --without-perl --disable-xf86bigfont
level
lib libXext & lib libXrender &
level
# (no FreeType: cairo 1.18.6's Xlib part asks fontconfig's names when it has
# FreeType; without either, its text is in its own font, "twin")
mesonlib cairo -Dxlib=enabled -Dxcb=enabled -Dfreetype=disabled -Dfontconfig=disabled -Dpng=enabled -Dzlib=enabled \
    -Dglib=disabled -Dtests=disabled -Dspectre=disabled -Dsymbol-lookup=disabled -Dgtk_doc=false -Dlzo=disabled \
    -Dquartz=disabled -Ddwrite=disabled
level
# the stage: each library's real file under its soname (no links on MyNOS's disks), stripped
rm -rf $stage/lib; mkdir -p $stage/lib
for so in $deps/lib/*.so; do
    name=$($t-readelf -d "$so" | sed -n 's/.*(SONAME).*\[\(.*\)\]/\1/p')
    [ -n "$name" ] || continue
    cp -L "$so" $stage/lib/$name && $t-strip --strip-unneeded $stage/lib/$name
done
# (not wanted on MyNOS: cairo's script interpreter, and a FreeType from an
# earlier build's deps)
rm -f $stage/lib/libcairo-script-interpreter.so.* $stage/lib/libfreetype.so.*
echo "inside.sh: stage $(ls $stage/lib | wc -l) libraries, $(du -sh $stage/lib | cut -f1)"
