# tools/build-toolchain-mynos.sh's work, in the dev-ARCH container:
# /mynos the ARCH tree (built), /w the work directory (the sources
# unpacked), BINUTILS and OCAML their directories' names, ARCH aarch64
# or x86_64.
set -eu
L=/usr/local/ocaml/c                         # on the card: the C start files, libraries
stage=/w/stage/ocaml
mkdir -p $stage/bin $stage/lib $stage/c
case ${ARCH:-aarch64} in
    aarch64)
        triple=aarch64-linux-musl strip=aarch64-linux-gnu-strip
        ar=aarch64-linux-gnu-ar ranlib=aarch64-linux-gnu-ranlib
        olib=/opt/ocaml-cross-aarch64/lib/ocaml          # the target's OCaml library
        m=/opt/musl-aarch64/lib g=/usr/lib/gcc-cross/aarch64-linux-gnu/14 ;;
    x86_64)
        triple=x86_64-linux-musl strip=strip ar=ar ranlib=ranlib
        olib=/opt/ocaml-musl-native/lib/ocaml
        m=/usr/lib/x86_64-linux-musl g=/usr/lib/gcc/x86_64-linux-gnu/14 ;;
esac

# ---- GNU as and ld, with libmynos ----
cat > /w/mcc <<'EOF'
#!/bin/sh
# musl-gcc for MyNOS: a link gets libmynos before the C library, and is
# static (libtool drops LDFLAGS' -static; x86-64's musl has a libc.so,
# whose internal symbols, __libc_malloc, __mmap, libmynos cannot reach)
for a in "$@"; do case $a in -c|-S|-E|-M|-MM) exec musl-gcc "$@";; esac; done
exec musl-gcc -static "$@" -L/mynos/mynos-lib/lib -lmynos
EOF
chmod +x /w/mcc
if [ ! -f /w/binutils-obj/Makefile ]; then
    mkdir -p /w/binutils-obj
    (cd /w/binutils-obj &&
     LDFLAGS="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls" \
     ../$BINUTILS/configure --host=$triple --target=$triple \
       --build=x86_64-linux-gnu CC=/w/mcc CFLAGS="-g -O2 -D_LARGEFILE64_SOURCE" \
       AR=$ar RANLIB=$ranlib CC_FOR_BUILD=gcc \
       --prefix=/usr/local/ocaml --disable-nls --disable-gprofng --disable-plugins \
       --disable-shared --enable-static --disable-werror --disable-gdb --disable-sim \
       --disable-libdecnumber --disable-readline --without-zstd --disable-gprof \
       > /w/binutils-configure.log 2>&1) ||
        { echo "inside.sh: binutils' configure failed (/w/binutils-configure.log)" >&2; exit 1; }
fi
# (relinked every time: libmynos may have changed)
for p in gas/as-new ld/ld-new; do [ -f /w/binutils-obj/$p ] && mv -f /w/binutils-obj/$p /w/binutils-obj/$p.old; done
(cd /w/binutils-obj && make -j8 all-gas all-ld > /w/binutils-make.log 2>&1) ||
    { echo "inside.sh: binutils' build failed (/w/binutils-make.log)" >&2; exit 1; }
$strip -o $stage/bin/as /w/binutils-obj/gas/as-new
$strip -o $stage/bin/ld /w/binutils-obj/ld/ld-new
echo "inside.sh: as, ld" >&2

# ---- ocamlopt: a tree configured with the card's paths ----
# (AArch64: a cross one, whose ocamlopt.opt runs on the build host and
# makes AArch64's code; x86-64: a native one, built with musl)
x=/w/ocaml-cross
if [ ! -f $x/.crossopt ]; then
    rm -rf $x
    cp -r /w/$OCAML $x
    if [ "${ARCH:-aarch64}" = aarch64 ]; then
        (cd $x && export PATH=/opt/ocaml-5.5.2/bin:$PATH &&
         ./configure --prefix=/opt/ocaml-cross-aarch64 --target=aarch64-linux-musl \
           CC=/opt/musl-aarch64/bin/musl-gcc AR=aarch64-linux-gnu-ar \
           RANLIB=aarch64-linux-gnu-ranlib STRIP=aarch64-linux-gnu-strip \
           AS=aarch64-linux-gnu-as ASPP="/opt/musl-aarch64/bin/musl-gcc -c" \
           LDFLAGS=-static --disable-shared --disable-ocamldoc --disable-ocamltest \
           --disable-debug-runtime --disable-instrumented-runtime > /w/ocaml-configure.log 2>&1 &&
         make crossopt -j8 > /w/ocaml-crossopt.log 2>&1) ||
            { echo "inside.sh: OCaml's cross build failed (/w/ocaml-*.log)" >&2; exit 1; }
    else
        (cd $x &&
         ./configure --prefix=/opt/ocaml-musl-native CC=musl-gcc LDFLAGS=-static \
           --disable-shared --disable-ocamldoc --disable-ocamltest \
           --disable-debug-runtime --disable-instrumented-runtime > /w/ocaml-configure.log 2>&1 &&
         make -j8 > /w/ocaml-crossopt.log 2>&1) ||
            { echo "inside.sh: OCaml's native build failed (/w/ocaml-*.log)" >&2; exit 1; }
    fi
    touch $x/.crossopt
fi
if [ ! -f $x/.mynos ]; then
    # what ocamlopt runs and links in MyNOS, and where its library is:
    # utils/config.generated.ml's values and config.common.ml's default
    # (config_main.ml, made of the two, and config.ml made again)
    python3 - $x <<'PY'
import re, sys
x = sys.argv[1]
L = '/usr/local/ocaml/c'
p = x + '/utils/config.generated.ml'
s = open(p).read()
def setv(name, val):
    global s
    assert re.search(r'let %s = \{\|.*?\|\}' % name, s, flags=re.S), name
    s = re.sub(r'let %s = \{\|.*?\|\}' % name, lambda m: 'let %s = {|%s|}' % (name, val), s, count=1, flags=re.S)
setv('asm', '/usr/local/ocaml/bin/as')
setv('mkexe', '/usr/local/ocaml/bin/ld -static -Ttext-segment=0x40000000 -z noseparate-code '
     '--build-id=none -u __stdio_read -u __stdio_write -u __stdout_write -u __stdio_seek '
     '-u __stdio_close %s/Scrt1.o %s/crti.o %s/crtbeginS.o' % (L, L, L))
setv('native_c_libraries', '-L%s -lmynosrt -lmynos --start-group -lgcc -lgcc_eh -lc '
     '--end-group %s/crtendS.o %s/crtn.o' % (L, L, L))
open(p, 'w').write(s)
p = x + '/utils/config.common.ml'
s = open(p).read()
# the library: OCAMLLIB_NATIVE, else the card's. Not OCAMLLIB: MyNOS's sh
# sets it to / for the bytecode ocamlc and toplevel, whose library (no
# .cmx) is in the RAM disk.
s = re.sub(r'let standard_library =\n.*?\n\n', '''let standard_library =
  try Sys.getenv "OCAMLLIB_NATIVE"
  with Not_found -> {|/usr/local/ocaml/lib|}  (* MyNOS: the card's *)

''', s, count=1, flags=re.S)
assert 'OCAMLLIB_NATIVE' in s
open(p, 'w').write(s)
PY
    rm -f $x/utils/config_main.ml $x/utils/config.ml
    (cd $x && export PATH=/opt/ocaml-5.5.2/bin:$PATH &&
     make compilerlibs/ocamlcommon.cmxa compilerlibs/ocamloptcomp.cmxa driver/optmain.cmx \
       OCAMLRUN=ocamlrun NEW_OCAMLRUN=ocamlrun BOOT_OCAMLLEX=ocamllex OCAMLYACC=ocamlyacc \
       BINDIR=/opt/ocaml-5.5.2/bin/ CAMLC=ocamlc \
       CAMLOPT="$x/ocamlopt.opt -nostdlib -I $x/stdlib" > /w/ocaml-target.log 2>&1) ||
        { echo "inside.sh: the compiler's libraries for MyNOS failed (/w/ocaml-target.log)" >&2; exit 1; }
    grep -q '/usr/local/ocaml/bin/as' $x/utils/config.ml ||
        { echo "inside.sh: the configuration did not take" >&2; exit 1; }
    touch $x/.mynos
fi
(cd $x && /mynos/tools/ocamlopt-mynos.sh -I compilerlibs compilerlibs/ocamlcommon.cmxa \
   compilerlibs/ocamloptcomp.cmxa driver/optmain.cmx -o /w/ocamlopt.mynos)
$strip -o $stage/bin/ocamlopt /w/ocamlopt.mynos
echo "inside.sh: ocamlopt" >&2

# ---- tm: a command timed (MyNOS's sh has no time) ----
(cd /w && mkdir -p tmb && cp tm.ml tmb/ && cd tmb &&
 /mynos/tools/ocamlopt-mynos.sh -I +unix unix.cmxa tm.ml -o /w/tm.mynos)
$strip -o $stage/bin/tm /w/tm.mynos

# ---- the OCaml libraries: the standard one's native parts, Mynos, Num ----
(cd $olib &&
 find . -path ./compiler-libs -prune -o -type f \( -name '*.cmi' -o -name '*.cmx' \
      -o -name '*.cmxa' -o -name '*.a' -o -name '*.o' \) -print) |
while read -r f; do
    mkdir -p "$stage/lib/$(dirname "$f")"
    cp "$olib/$f" "$stage/lib/$f"
done
for d in /mynos/mynos-lib/ocaml /mynos/third_party/num /mynos/graphics; do
    cp $d/*.cmi $d/*.cmx $d/*.cmxa $stage/lib/
done
cp /mynos/mynos-lib/ocaml/mynos.a /mynos/third_party/num/nums.a /mynos/graphics/graphics.a \
   $stage/lib/

# ---- the C side: musl's start files and libraries, libgcc, libmynos ----
cp $m/Scrt1.o $m/crti.o $m/crtn.o $m/libc.a $m/libpthread.a $m/libm.a \
   $g/crtbeginS.o $g/crtendS.o $g/libgcc.a $g/libgcc_eh.a \
   /mynos/mynos-lib/lib/libmynos.a /mynos/mynos-runtime/libmynosrt.a $stage/c/

# without their debugging sections: the card's lighter, the linker reads less
find $stage/lib $stage/c -name '*.a' -o -name '*.o' | while read -r f; do
    $strip --strip-debug "$f" 2>/dev/null || true
done
cp /w/README.TXT $stage/
echo "inside.sh: $(du -sh $stage | cut -f1) in build/toolchain-${ARCH:-aarch64}/stage/ocaml" >&2
