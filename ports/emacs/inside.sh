#!/bin/sh
# ports/emacs/build.sh's part in the mynos-dosbox container: ncurses
# (static, its terminals built in: no terminfo files on MyNOS), then Emacs
# for Linux with musl (it runs here: its Lisp compiled), then Emacs's
# objects linked again with libmynos.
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
w=/mynos/build/emacs-$arch
deps=$w/deps
em=$w/emacs-31.1
stage=$w/stage
prefix=/disk/pkg/emacs
export CC=$t-gcc AR=$t-ar RANLIB=$t-ranlib STRIP=$t-strip
# as MyNOS's programs (mynos.mk): static, at 0x40000000, libmynos's
# stdio in place of musl's
mynos="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls"
[ $arch = aarch64 ] || mynos="$mynos -Wl,-u,memcpy -Wl,-u,memmove"
mkdir -p $deps $stage
jobs=$(nproc)

# ---- ncurses: static; the terminals MyNOS's consoles may be, built in ----
if [ ! -f $deps/lib/libncursesw.a ]; then
  (cd $w/ncurses-6.5 && ./configure --host=$t --prefix=$deps --without-shared --without-cxx \
     --without-cxx-binding --without-ada --without-progs --without-tests --without-manpages \
     --disable-database --with-fallbacks=vt100,vt220,xterm,xterm-256color,linux \
     --enable-widec CFLAGS=-O2 BUILD_CC=gcc >/tmp/ncurses.log 2>&1 &&
     make -j$jobs >>/tmp/ncurses.log 2>&1 && make install >>/tmp/ncurses.log 2>&1) ||
    { tail -30 /tmp/ncurses.log; exit 1; }
  echo "inside.sh: ncurses"
fi

# ---- Emacs, for Linux with musl: it runs here, and compiles its Lisp ----
if [ ! -f $em/.mynos-configured ]; then
  (cd $em && CPPFLAGS="-I$deps/include -I$deps/include/ncursesw" LDFLAGS="-static -L$deps/lib" \
     CFLAGS=-O2 ./configure --prefix=$prefix --without-all --without-x --with-x-toolkit=no \
     --without-native-compilation --without-modules \
     --without-sound --without-gpm --without-selinux --without-libsystemd \
     --without-compress-install --disable-build-details \
     >/tmp/emacs-configure.log 2>&1) || { tail -40 /tmp/emacs-configure.log; exit 1; }
  touch $em/.mynos-configured
  grep -E "^  (Does Emacs|What|Should)" /tmp/emacs-configure.log | head -30
fi
make -C $em -j$jobs >/tmp/emacs-make.log 2>&1 ||
  { grep -B3 -A10 -e 'error' /tmp/emacs-make.log | head -80; exit 1; }
echo "inside.sh: emacs for Linux, $(ls $em/lisp/*.elc | wc -l) of lisp/'s files compiled"
echo '(princ (format "emacs runs here: %s\n" emacs-version))' > /tmp/v.el
$em/src/emacs -batch -l /tmp/v.el

# ---- the same objects, linked with libmynos ----
# (the link of temacs as src/Makefile does it, with MyNOS's flags and
# libmynos before musl's C library)
rm -rf $stage; mkdir -p $stage
make -C $em install DESTDIR=$stage >/tmp/emacs-install.log 2>&1 ||
  { tail -20 /tmp/emacs-install.log; exit 1; }
# (make -n writes it on lines ended by a backslash: joined)
link=$(cd $em/src && rm -f temacs && make -n temacs 2>/dev/null |
         sed -e :a -e '/\\$/N; s/\\\n//; ta' | grep -E "^$t-gcc .* -o temacs\.tmp" | tail -1)
[ -n "$link" ] || { echo "inside.sh: no temacs link line"; exit 1; }
# The dump is made on MyNOS (emacs --batch -l loadup --temacs=pdump: a
# dump holds the program's own addresses), where Emacs looks for its Lisp
# while dumping in PATH_DUMPLOADSEARCH, this build's lisp/ (EMACSLOADPATH
# is ignored then): lread.c and callproc.c compiled again for MyNOS with
# the Lisp where it is installed.
# The dump read whole into memory at start, not mapped: pdumper maps it
# page by page where there is mmap (MAP_FIXED), and on MyNOS a page of a
# file comes from the pager, one request each (3,000 for Emacs's dump):
# pdumper.c compiled again for MyNOS as without mmap
(cd $em/src &&
   cp epaths.h epaths.h.linux && cp pdumper.c pdumper.c.linux &&
   sed -i "s|^#define PATH_DUMPLOADSEARCH .*|#define PATH_DUMPLOADSEARCH \"$prefix/share/emacs/31.1/lisp\"|" epaths.h &&
   sed -i "s|^#define VM_POSIX 1|#undef HAVE_MMAP /* (MyNOS: the dump read, not mapped) */\n#define VM_POSIX 1|" pdumper.c &&
   for o in lread callproc pdumper; do
     mv $o.o $o.o.linux && make $o.o >/dev/null && mv $o.o $o.mynos.o && mv $o.o.linux $o.o || exit 1
   done &&
   mv epaths.h.linux epaths.h && touch -r lread.o epaths.h &&
   mv pdumper.c.linux pdumper.c && touch -r pdumper.o pdumper.c) ||
  { echo "inside.sh: lread.c, callproc.c, pdumper.c for MyNOS"; exit 1; }
link=$(echo "$link" | sed 's/ lread\.o / lread.mynos.o /; s/ callproc\.o / callproc.mynos.o /; s/ pdumper\.o / pdumper.mynos.o /')
echo "$link" | grep -q " lread.mynos.o .* callproc.mynos.o \| callproc.mynos.o .* lread.mynos.o " || { echo "inside.sh: lread.o not in the link line"; exit 1; }
rm -f $em/src/temacs.mynos
(cd $em/src && sh -c "$(echo "$link" | sed 's/-o temacs\.tmp/-o temacs.mynos/') $mynos -L$tree/mynos-lib/lib -lmynos") \
  >/tmp/emacs-link.log 2>&1 || { tail -30 /tmp/emacs-link.log; exit 1; }
$STRIP -o $stage$prefix/bin/emacs.mynos $em/src/temacs.mynos
# (put back the Linux one, for the next make)
make -C $em/src temacs >/dev/null 2>&1
echo "inside.sh: emacs for MyNOS, $(wc -c < $stage$prefix/bin/emacs.mynos) bytes"
