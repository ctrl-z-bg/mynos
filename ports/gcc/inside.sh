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
    # a program's loader: MyNOS's (loader.md), which is its C library too. In
    # gcc itself, not a specs file: with one, gcc leaves out its own settings
    # that are made as it starts (the i386's linker emulation)
    sed -i 's|"/lib/ld-musl-[^\n]*$|"/lib/libc.mynos.2.so"|' mcm/gcc-$V/gcc/config/i386/linux.h mcm/gcc-$V/gcc/config/i386/linux64.h \
        mcm/gcc-$V/gcc/config/aarch64/aarch64-linux.h
    [ "$(cat mcm/gcc-$V/gcc/config/i386/linux.h mcm/gcc-$V/gcc/config/i386/linux64.h mcm/gcc-$V/gcc/config/aarch64/aarch64-linux.h |
         grep -c '"/lib/libc.mynos.2.so"')" -ge 4 ] || { echo "inside.sh: the loader's name not found in gcc" >&2; exit 1; }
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
    --with-native-system-header-dir=/usr/include --with-linker-hash-style=gnu &&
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
# (libgcc_s, which g++ and a shared link ask for: MyNOS has none; libgcc's own
# archives in its place, exceptions with them)
echo 'GROUP ( libgcc_eh.a libgcc.a )' > $G/libgcc_s.so
# the C headers, one set, in the folder: MyNOS has none, and MyNOX's
# (/usr/include, tcc's) are not looked at then. musl's, Linux's (constants and
# structures some programs name: GNU m4's linux/fs.h), libmynos's over them
I=$R/$P/include; mkdir -p $I
(cd $X/$XT/include && for f in *; do [ "$f" = c++ ] || cp -a "$f" $I/; done)
# (Linux's are the container's, Debian's linux-libc-dev, as the cross builds
# have them: musl-cross-make's are 4.19's, older than the calls musl names:
# util-linux wanted linux/openat2.h, for SYS_openat2)
for d in linux asm-generic mtd misc rdma sound video drm xen; do
    [ -d /usr/include/$d ] && { rm -rf $I/$d; cp -rL /usr/include/$d $I/; }
done
case $MYNOS_ARCH in i386) A=i386 ;; *) A=$MYNOS_ARCH ;; esac
rm -rf $I/asm; cp -rL /usr/include/$A-linux-gnu/asm $I/
[ -f $I/linux/openat2.h ] && [ -f $I/asm/unistd.h ] || { echo "inside.sh: no Linux headers for $A in the container" >&2; exit 1; }
sed -n '/^Package: linux-libc-dev$/,/^$/s/^Version: //p' /var/lib/dpkg/status | head -1 > linux-headers.version
cp -r $T/mynos-lib/include/. $I/
rm -rf $R/share $R/lib/bfd-plugins $G/plugin $G/install-tools $R/libexec/gcc/$P/$V/install-tools
# (a package holds no links: one copy of each program, the names with the
# triple and LTO's programs left out; $P/bin has what gcc itself starts)
rm -f $R/bin/$P-* $R/bin/c++ $R/bin/ld.bfd $R/bin/gcc-ar $R/bin/gcc-nm $R/bin/gcc-ranlib $R/libexec/gcc/$P/$V/lto-wrapper
for f in $R/$P/bin/*; do case ${f##*/} in as|ld) ;; *) rm -f $f ;; esac; done
# the licences: GPL v3 (the programs), the runtime exception (libgcc,
# libstdc++: what they are linked into is not under the GPL), LGPL v3 (GMP,
# MPFR, MPC, in cc1), musl's
D=$R/licenses; mkdir -p $D
cp mcm/gcc-$V/COPYING3 $D/GPL-3.txt; cp mcm/gcc-$V/COPYING.RUNTIME $D/GCC-RUNTIME-EXCEPTION.txt
cp mcm/gcc-$V/COPYING3.LIB $D/LGPL-3.txt; cp mcm/musl-1.2.5/COPYRIGHT $D/musl.txt
find $R/bin $R/libexec $R/$P/bin -type f -exec $STRIP {} + 2>/dev/null || true
du -sh $R
