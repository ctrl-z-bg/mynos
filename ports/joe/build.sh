#!/bin/sh
# JOE 4.8, Joe's Own Editor, for MyNOS: jmacs (Emacs's keys), jstar, jpico,
# joe; syntax highlighting for some 70 languages. GPL 2. Built with MyNOS's
# own compilers (the dev containers' musl-gcc), linked as MyNOS's programs.
#
# Usage: ports/joe/build.sh [ARCH]     (i386, the default; x86_64; aarch64)
# Needs that architecture's MyNOS built first. What goes on MyNOS:
# build/joe-ARCH/stage/usr/local/pkg/joe (bin/joe, and its rc, syntax and
# charmap files in share/joe and etc/joe).
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-i386}
case $arch in
    i386)    tree=.;                  image=dev;         host= ;;
    x86_64)  tree=build/x86_64/tree;  image=dev-x86_64;  host= ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64; host=--host=aarch64-linux-musl ;;  # (a cross compiler)
    *) echo "build.sh: i386, x86_64 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: no $tree/mynos-lib/lib/libmynos.a: build MyNOS for $arch first" >&2; exit 1; }
v=joe-4.8
url="https://sourceforge.net/projects/joe-editor/files/JOE%20sources/$v/$v.tar.gz/download"
sha=6995b28ee20dcdbbcb5a45a4c110642dc96d67748aea27450c74cdb4dd07cc20
src=build/joe-src
w=build/joe-$arch
mkdir -p $src
[ -f $src/$v.tar.gz ] ||
    { curl -fsSL -L -o $src/$v.tar.gz.part "$url" && mv $src/$v.tar.gz.part $src/$v.tar.gz; }
echo "$sha  $src/$v.tar.gz" | sha256sum -c --quiet
rm -rf $w; mkdir -p $w
tar xf $src/$v.tar.gz -C $w
for p in ports/joe/patches/*.patch; do
    [ -f "$p" ] && patch -s -p1 -d $w/$v < "$p"
done
# mynos.mk's flags; libmynos before musl's C library, at the link only
ldflags="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls"
[ $arch = aarch64 ] || ldflags="$ldflags -Wl,-u,memcpy -Wl,-u,memmove"
tools/in-container.sh $image sh -c "cd $w/$v &&
  CC=musl-gcc CFLAGS='-O2 -I/mynos/$tree/mynos-lib/include' ./configure $host --prefix=/usr/local/pkg/joe \
     --sysconfdir=/usr/local/pkg/joe/etc --disable-curses --disable-termcap > ../configure.log 2>&1 &&
  make -j4 LDFLAGS='$ldflags -L/mynos/$tree/mynos-lib/lib' LIBS='-lmynos' > ../make.log 2>&1 &&
  make install DESTDIR=/mynos/$w/stage > ../install.log 2>&1" ||
    { tail -30 $w/configure.log $w/make.log $w/install.log 2>/dev/null; exit 1; }
# MyNOS's own: Zeta's syntax (ports/joe/files/zeta.jsf), for *.zt
cp ports/joe/files/zeta.jsf $w/stage/usr/local/pkg/joe/share/joe/syntax/
cat >> $w/stage/usr/local/pkg/joe/etc/joe/ftyperc <<'END'

 Zeta, MyNOS's language for games on Z80 machines (packages/zeta)
[zeta]
*.zt
-autoindent
-syntax zeta
-highlighter_context
-hash_comment
END
ls -l $w/stage/usr/local/pkg/joe/bin/
