#!/bin/bash
# In the mynos-dosbox container (ports/gcc/build.sh): GCC and binutils that
# run in MyNOS, made with musl-cross-make's compilers of the same version and
# pkgsrc's wrappers for MyNOS (ports/pkgsrc/tooldir.sh, shared programs).
# /w: the work, build/gcc-ARCH; /mynos: MyNOS's sources.
set -eu
V=14.2.0 PFX=/usr/local/gcc
case $MYNOS_ARCH in
    x86_64)  XT=x86_64-linux-musl  P=x86_64-pc-linux-musl  T=/mynos/build/x86_64/tree  E= ;;
    i386)    XT=i686-linux-musl    P=i486-pc-linux-musl    T=/mynos                    E=--with-arch=i686 ;;
    aarch64) XT=aarch64-linux-musl P=aarch64-pc-linux-musl T=/mynos/build/aarch64/tree E= ;;
esac
export T MYNOS_ARCH
j=${JOBS:-$(nproc)}
W=/w; cd $W; mkdir -p sources
# the sources, by musl-cross-make's hashes, with its patches
if [ ! -f mcm/extracted ]; then
    rm -rf mcm; cp -r /src/mcm mcm; ln -s $W/sources mcm/sources
    printf 'TARGET = %s\nGCC_VER = %s\nMUSL_VER = 1.2.5\nBINUTILS_VER = 2.44\n' $XT $V > mcm/config.mak
    make -C mcm extract_all > extract.log 2>&1
    for l in gmp:gmp-6.3.0 mpfr:mpfr-4.2.2 mpc:mpc-1.3.1; do ln -sfn ../${l#*:} mcm/gcc-$V/${l%:*}; done
    touch mcm/extracted
fi
MYNOS_SHARED=yes sh /mynos/ports/pkgsrc/tooldir.sh $W/tools $W/cross
export PATH=$W/tools/bin:$PATH
STRIP=/opt/cross/bin/$XT-strip
common="--build=x86_64-pc-linux-gnu --host=$P --target=$P --prefix=$PFX --disable-nls --disable-werror --without-zstd"
rm -rf b-bin b-gcc stage root; mkdir b-bin b-gcc stage root
# (_LARGEFILE64_SOURCE: musl's fopen64)
(cd b-bin && CPPFLAGS=-D_LARGEFILE64_SOURCE CFLAGS="-O2 -D_LARGEFILE64_SOURCE" ../mcm/binutils-2.44/configure $common \
    --disable-shared --disable-gdb --disable-gprofng --disable-plugins --with-lib-path=/usr/local/lib:/usr/lib:/lib &&
 make -j$j MAKEINFO=true && make MAKEINFO=true DESTDIR=$W/stage install) > binutils.log 2>&1 & b=$!
# (--enable-host-pie: cc1 is a shared program's kind; only the compiler, all-gcc:
# the target's libraries are musl-cross-make's, the same version's)
(cd b-gcc && ../mcm/gcc-$V/configure $common $E --enable-languages=c,c++ --disable-multilib --disable-libsanitizer \
    --disable-lto --disable-plugin --disable-bootstrap --enable-host-pie --enable-default-pie \
    --with-native-system-header-dir=/usr/include &&
 make -j$j MAKEINFO=true all-gcc && make MAKEINFO=true DESTDIR=$W/stage install-gcc) > gcc.log 2>&1 & g=$!
wait $b || { tail -20 binutils.log; echo "inside.sh: binutils failed (binutils.log)" >&2; exit 1; }
wait $g || { tail -20 gcc.log; echo "inside.sh: gcc failed (gcc.log)" >&2; exit 1; }
cp -a stage/. root/
R=$W/root$PFX G=$W/root$PFX/lib/gcc/$P/$V X=/opt/cross L=$T/loader/out
mkdir -p $G $R/include/c++
cp -a $X/lib/gcc/$XT/$V/*.[ao] $G/
cp -a $X/$XT/include/c++/$V $R/include/c++/; mv $R/include/c++/$V/$XT $R/include/c++/$V/$P
for l in stdc++ supc++ atomic ssp_nonshared m pthread dl rt crypt util resolv; do cp -L $X/$XT/lib/lib$l.a $R/lib/; done
cp $L/Scrt1.o $L/crti.o $L/crtn.o $R/lib/; cp $L/libc.mynos.2.so $R/lib/libc.so
# a program of MyNOS's: its loader; libgcc and exceptions linked in (no libgcc_s)
cat > $G/specs <<'SPECS'
*link:
+ %{!static:%{!static-pie:%{!shared:-dynamic-linker /lib/libc.mynos.2.so}}} -z max-page-size=4096 --hash-style=gnu

*libgcc:
-lgcc -lgcc_eh

SPECS
rm -rf $R/share/info $R/share/man $R/lib/bfd-plugins $G/plugin
find $R/bin $R/libexec $R/$P/bin -type f -exec $STRIP {} + 2>/dev/null || true
ln -sf gcc $R/bin/cc
du -sh $R
