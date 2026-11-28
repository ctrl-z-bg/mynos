# tools/build-toolchain-mynos.sh's work, in the dev-aarch64 container:
# /mynos the AArch64 tree (built), /w the work directory (the sources
# unpacked), BINUTILS and OCAML their directories' names.
set -eu
L=/disk/ocaml/c                         # on the card: the C start files, libraries
stage=/w/stage/ocaml
mkdir -p $stage/bin $stage/lib $stage/c
strip=aarch64-linux-gnu-strip

# ---- GNU as and ld, with libmynos ----
cat > /w/mcc <<'EOF'
#!/bin/sh
# musl-gcc for MyNOS: a link gets libmynos before the C library
for a in "$@"; do case $a in -c|-S|-E|-M|-MM) exec musl-gcc "$@";; esac; done
exec musl-gcc "$@" -L/mynos/mynos-lib/lib -lmynos
EOF
chmod +x /w/mcc
if [ ! -f /w/binutils-obj/Makefile ]; then
    mkdir -p /w/binutils-obj
    (cd /w/binutils-obj &&
     LDFLAGS="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek -Wl,-u,__stdio_close" \
     ../$BINUTILS/configure --host=aarch64-linux-musl --target=aarch64-linux-musl \
       --build=x86_64-linux-gnu CC=/w/mcc CFLAGS="-g -O2 -D_LARGEFILE64_SOURCE" \
       AR=aarch64-linux-gnu-ar RANLIB=aarch64-linux-gnu-ranlib CC_FOR_BUILD=gcc \
       --prefix=/disk/ocaml --disable-nls --disable-gprofng --disable-plugins \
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

# ---- ocamlopt: a cross tree configured with the card's paths ----
x=/w/ocaml-cross
if [ ! -f $x/.crossopt ]; then
    rm -rf $x
    cp -r /w/$OCAML $x
    (cd $x && export PATH=/opt/ocaml-5.5.2/bin:$PATH &&
     ./configure --prefix=/opt/ocaml-cross-aarch64 --target=aarch64-linux-musl \
       CC=/opt/musl-aarch64/bin/musl-gcc AR=aarch64-linux-gnu-ar \
       RANLIB=aarch64-linux-gnu-ranlib STRIP=aarch64-linux-gnu-strip \
       AS=aarch64-linux-gnu-as ASPP="/opt/musl-aarch64/bin/musl-gcc -c" \
       LDFLAGS=-static --disable-shared --disable-ocamldoc --disable-ocamltest \
       --disable-debug-runtime --disable-instrumented-runtime > /w/ocaml-configure.log 2>&1 &&
     make crossopt -j8 > /w/ocaml-crossopt.log 2>&1) ||
        { echo "inside.sh: OCaml's cross build failed (/w/ocaml-*.log)" >&2; exit 1; }
    touch $x/.crossopt
fi
if [ ! -f $x/.mynos ]; then
    # what ocamlopt runs and links in MyNOS, and where its library is:
    # utils/config.generated.ml's values and config.common.ml's default
    # (config_main.ml, made of the two, and config.ml made again)
    python3 - $x <<'PY'
import re, sys
x = sys.argv[1]
L = '/disk/ocaml/c'
p = x + '/utils/config.generated.ml'
s = open(p).read()
def setv(name, val):
    global s
    assert re.search(r'let %s = \{\|.*?\|\}' % name, s, flags=re.S), name
    s = re.sub(r'let %s = \{\|.*?\|\}' % name, lambda m: 'let %s = {|%s|}' % (name, val), s, count=1, flags=re.S)
setv('asm', '/disk/ocaml/bin/as')
setv('mkexe', '/disk/ocaml/bin/ld -static -Ttext-segment=0x40000000 -z noseparate-code '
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
  with Not_found -> {|/disk/ocaml/lib|}  (* MyNOS: the card's *)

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
    grep -q '/disk/ocaml/bin/as' $x/utils/config.ml ||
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
(cd /opt/ocaml-cross-aarch64/lib/ocaml &&
 find . -path ./compiler-libs -prune -o -type f \( -name '*.cmi' -o -name '*.cmx' \
      -o -name '*.cmxa' -o -name '*.a' -o -name '*.o' \) -print) |
while read -r f; do
    mkdir -p "$stage/lib/$(dirname "$f")"
    cp "/opt/ocaml-cross-aarch64/lib/ocaml/$f" "$stage/lib/$f"
done
for d in /mynos/mynos-lib/ocaml /mynos/third_party/num /mynos/graphics; do
    cp $d/*.cmi $d/*.cmx $d/*.cmxa $stage/lib/
done
cp /mynos/mynos-lib/ocaml/mynos.a /mynos/third_party/num/nums.a /mynos/graphics/graphics.a \
   $stage/lib/

# ---- the C side: musl's start files and libraries, libgcc, libmynos ----
g=/usr/lib/gcc-cross/aarch64-linux-gnu/14
m=/opt/musl-aarch64/lib
cp $m/Scrt1.o $m/crti.o $m/crtn.o $m/libc.a $m/libpthread.a $m/libm.a \
   $g/crtbeginS.o $g/crtendS.o $g/libgcc.a $g/libgcc_eh.a \
   /mynos/mynos-lib/lib/libmynos.a /mynos/mynos-runtime/libmynosrt.a $stage/c/

# without their debugging sections: the card's lighter, the linker reads less
find $stage/lib $stage/c -name '*.a' -o -name '*.o' | while read -r f; do
    $strip --strip-debug "$f" 2>/dev/null || true
done
cp /w/README.TXT $stage/
echo "inside.sh: $(du -sh $stage | cut -f1) in build/toolchain-aarch64/stage/ocaml" >&2
