#!/bin/sh
# TinyCC for MyNOS (MyNOX 1, mynos-7wqy.4; doc/decisions/mynox-toolchain.md):
# a C compiler that runs in MyNOS and makes MyNOS's programs. LGPL 2.1: its
# sources fetched from its repository at one commit (the commit's hash is
# the check), never kept here. Built with MyNOS's own compilers (the dev
# containers' musl-gcc, libmynos), as BusyBox is.
#
# Usage: ports/tcc/build.sh [ARCH]      (x86_64, the default; i386; aarch64)
# Needs that architecture's libmynos built first. In build/tcc-ARCH/root,
# the files as they go on MyNOX's RAM disk:
#   usr/bin/tcc, usr/bin/cc       the compiler (cc: the same program)
#   usr/lib/tcc/libtcc1.a, include  its runtime and its own headers
#   usr/lib/crt1.o, crti.o, crtn.o   musl's, crt1.o with libmynos's needs
#   usr/lib/libc.a                 a script: libmynos, then musl's C library
#   usr/lib/libmynos.a, libc-musl.a, libm.a ...
#   usr/include                    musl's headers, then libmynos's over them
# (patches/: what tcc's own linker lacks for libmynos on the
# i386 and the AArch64)
# A program it makes is static, at 0x40000000, as MyNOS's are (tcc's
# implicit switches: -static -Wl,-Ttext=0x40000000).
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64) tree=build/x86_64/tree; image=dev-x86_64; cpu=x86_64; musl='/usr/lib/x86_64-linux-musl /usr/include/x86_64-linux-musl' ;;
    i386)   tree=.;                 image=dev;        cpu=i386;   musl='/usr/lib/i386-linux-musl /usr/include/i386-linux-musl' ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64; cpu=aarch64; musl='/opt/musl-aarch64/lib /opt/musl-aarch64/include' ;;
    *) echo "build.sh: x86_64, i386 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: build MyNOS (at least libmynos) for $arch first" >&2; exit 1; }
commit=b7f9029d4683bb6081de7052bc5dbac2eb14c0bd    # mob, 2026-12-24
src=build/tcc-src
w=build/tcc-$arch
if [ ! -d $src/.git ]; then
    git clone -q https://repo.or.cz/tinycc.git $src
fi
(cd $src && { git cat-file -e $commit 2>/dev/null || git fetch -q origin; } &&
    git -c advice.detachedHead=false checkout -q $commit && [ "$(git rev-parse HEAD)" = $commit ])
rm -rf $w; mkdir -p $w/b $w/root
(cd $src && git archive $commit) | tar -x -C $w/b
for p in ports/tcc/patches/*.patch; do patch -s -p1 -d $w/b < $p; done
tools/in-container.sh $image sh -euc "
  T=/mynos/$tree; W=/mynos/$w; K=\$W/.kh; M=${musl% *}; I=${musl#* }
  . /mynos/ports/target.sh
  cd \$W/b
  # (configured for MyNOS: its paths, its implicit switches; built first for
  # the container, which makes its generated header and its runtime)
  ./configure --prefix=/usr --cpu=$cpu --config-musl --config-bcheck=no --config-backtrace=no \
    --sysincludepaths='{B}/include:/usr/include' --libpaths='{B}:/usr/lib' --crtprefix=/usr/lib \
    --tcc-switches='-static -Wl,-Ttext=0x40000000' > ../configure.log
  make -j6 tcc > ../make.log 2>&1
  make libtcc1.a XCC=\"\$PWD/tcc -nostdinc -I\$PWD/include -I\$I\" >> ../make.log 2>&1
  # (then for MyNOS, the same sources, with MyNOS's compiler)
  \$TARGET_CC \$TARGET_CPPFLAGS -O2 -DONE_SOURCE=1 -o tcc.mynos tcc.c \$TARGET_LDFLAGS \$TARGET_LIBS -lm >> ../make.log 2>&1
  \$TARGET_STRIP tcc.mynos
  R=\$W/root; mkdir -p \$R/usr/bin \$R/usr/lib/tcc/include \$R/usr/include
  cp tcc.mynos \$R/usr/bin/tcc
  cp libtcc1.a \$R/usr/lib/tcc/
  cp include/*.h \$R/usr/lib/tcc/include/
  # (musl's headers, then libmynos's, which say what MyNOS has)
  cp -r \$I/. \$R/usr/include/
  cp -r \$T/mynos-lib/include/. \$R/usr/include/
  # (the C library: libmynos first, then musl's, as MyNOS's link puts them;
  # crt1.o asks for what MyNOS's links ask with -u: libmynos's stdio and
  # Linux's calls, memcpy and memmove; mynos.mk)
  cp \$T/mynos-lib/lib/libmynos.a \$R/usr/lib/
  cp \$M/libc.a \$R/usr/lib/libc-musl.a
  for l in libm libpthread libdl librt libutil libresolv libcrypt libxnet; do
    [ -f \$M/\$l.a ] && cp \$M/\$l.a \$R/usr/lib/
  done
  # (gcc's own library after them: the atomic operations the AArch64's
  # objects call, the 64-bit divisions of the i386's)
  g=
  if [ $arch != x86_64 ]; then cp \$(\$TARGET_CC -print-libgcc-file-name) \$R/usr/lib/libgcc.a; g=/usr/lib/libgcc.a; fi
  printf 'GROUP ( /usr/lib/libmynos.a /usr/lib/libc-musl.a %s )\n' \$g > \$R/usr/lib/libc.a
  printf '%s\n' 'extern char __stdio_read[], __stdio_write[], __stdout_write[], __stdio_seek[],' \
    '  __stdio_close[], __mynos_linux_calls[], memcpy[], memmove[];' \
    'void * const __mynos_crt_wants[] = { __stdio_read, __stdio_write, __stdout_write,' \
    '  __stdio_seek, __stdio_close, __mynos_linux_calls, memcpy, memmove };' > wants.c
  \$TARGET_CC -c -O2 -fno-builtin wants.c -o wants.o
  \$TARGET_LD -r \$M/crt1.o wants.o -o \$R/usr/lib/crt1.o
  cp \$M/crti.o \$M/crtn.o \$R/usr/lib/
  cd \$R/usr/bin && ln -sf tcc cc
" || { tail -n 20 $w/make.log; exit 1; }
ls -l $w/root/usr/bin/tcc
