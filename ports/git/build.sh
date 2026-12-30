#!/bin/sh
# git 2.47.1 for MyNOS (MyNOX 1, mynos-7wqy.4; doc/decisions/
# mynox-toolchain.md), with zlib 1.3.1 under it. git GPL 2, zlib its own
# licence: sources fetched from kernel.org and zlib.net and their hashes
# checked, never kept here. Built with MyNOS's compilers (the dev
# containers' musl-gcc, libmynos), as BusyBox is. Local work (init, add,
# commit, log, diff, branch, merge), and the network's (clone, fetch,
# push) over https with ports/curl's libcurl (mbedTLS; the server's
# certificate checked against /share/cacert.pem, mynos-7wqy.17) and over
# ssh with nettools' ssh: no perl, python, Tcl/Tk, gettext, expat (push
# over WebDAV, http's old way).
#
# Usage: ports/git/build.sh [ARCH]     (x86_64, the default; i386; aarch64)
# Output: build/git-ARCH/root (usr/bin/git and its few others, usr/libexec,
# usr/share/git-core's templates), for tools/build-mynox.sh
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64) tree=build/x86_64/tree; image=dev-x86_64; m=x86_64 ;;
    i386)   tree=.;                 image=dev;        m=i686 ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64; m=aarch64 ;;
    *) echo "build.sh: x86_64, i386 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: build MyNOS (at least libmynos) for $arch first" >&2; exit 1; }
[ -f build/curl-$arch/prefix/lib/libcurl.a ] || ports/curl/build.sh $arch
gv=2.47.1 zv=1.3.1
src=build/git-src
w=build/git-$arch
mkdir -p $src
[ -f $src/git-$gv.tar.xz ] || {
    curl -fsSL -o $src/git-$gv.tar.xz.part https://www.kernel.org/pub/software/scm/git/git-$gv.tar.xz
    mv $src/git-$gv.tar.xz.part $src/git-$gv.tar.xz; }
[ -f $src/zlib-$zv.tar.gz ] || {
    curl -fsSL -o $src/zlib-$zv.tar.gz.part https://zlib.net/fossils/zlib-$zv.tar.gz
    mv $src/zlib-$zv.tar.gz.part $src/zlib-$zv.tar.gz; }
sha256sum -c --quiet <<EOF
f3d8f9bb23ae392374e91cd9d395970dabc5b9c5ee72f39884613cd84a6ed310  $src/git-$gv.tar.xz
9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23  $src/zlib-$zv.tar.gz
EOF
rm -rf $w; mkdir -p $w/git $w/zlib-src $w/root
tar -xJf $src/git-$gv.tar.xz -C $w/git --strip-components=1
tar -xzf $src/zlib-$zv.tar.gz -C $w/zlib-src --strip-components=1
tools/in-container.sh $image sh -euc "
  T=/mynos/$tree; W=/mynos/$w; K=\$W/.kh; C=/mynos/build/curl-$arch/prefix
  . /mynos/ports/target.sh
  # zlib, static, for git alone
  cd \$W/zlib-src
  AR=\$TARGET_AR RANLIB=\$TARGET_RANLIB CC=\"\$TARGET_CC\" CFLAGS=\"-O2 \$TARGET_CPPFLAGS\" ./configure --static --prefix=\$W/zlib > ../zlib.log 2>&1
  make -j6 install >> ../zlib.log 2>&1
  cd \$W/git
  set -- CC=\"\$TARGET_CC\" AR=\$TARGET_AR CFLAGS=\"-O2 \$TARGET_CPPFLAGS -I\$W/zlib/include\" \
    LDFLAGS=\"\$TARGET_LDFLAGS -L\$W/zlib/lib\" EXTLIBS=\"-lz \$TARGET_LIBS\" \
    uname_S=Linux uname_M=$m uname_O=GNU/Linux uname_R=6.0 uname_P=unknown uname_V=1 \
    prefix=/usr gitexecdir=/usr/libexec/git-core \
    NO_PERL=YesPlease NO_PYTHON=YesPlease NO_TCLTK=YesPlease NO_GETTEXT=YesPlease \
    CURLDIR=\$C CURL_CFLAGS=-I\$C/include \
    CURL_LDFLAGS=\"-L\$C/lib -lcurl -lmbedtls -lmbedx509 -lmbedcrypto\" NO_EXPAT=YesPlease NO_OPENSSL=YesPlease NO_REGEX=NeedsStartEnd \
    NO_INSTALL_HARDLINKS= SKIP_DASHED_BUILT_INS=YesPlease INSTALL_SYMLINKS= \
    NO_GITWEB=YesPlease NO_SVN_TESTS=YesPlease
  make -j6 \"\$@\" all > ../make.log 2>&1
  make \"\$@\" DESTDIR=\$W/root install >> ../make.log 2>&1
  # (what MyNOX does without: the manuals' sources, the shells' completion)
  rm -rf \$W/root/usr/share/man \$W/root/usr/share/perl5 \$W/root/usr/share/gitk \$W/root/usr/share/git-gui
  # (programs of their own, 3 MB each, for servers and mail: scalar,
  # git-shell, the daemon, http-backend, imap-send; cvsserver wants perl;
  # http-fetch, a dumb http fetch by hand: remote-http does clone's)
  cd \$W/root/usr && rm -f bin/scalar bin/git-shell bin/git-cvsserver libexec/git-core/git-shell \
    libexec/git-core/git-cvsserver libexec/git-core/scalar libexec/git-core/git-daemon \
    libexec/git-core/git-http-backend libexec/git-core/git-imap-send \
    libexec/git-core/git-http-fetch
  find \$W/root -type f -perm -u+x -exec sh -c 'file=\$1; head -c 4 \"\$file\" | grep -q ELF && \$TARGET_STRIP \"\$file\"' _ {} \\; 2>/dev/null || true
" || { tail -n 25 $w/make.log $w/zlib.log 2>/dev/null; exit 1; }
ls -l $w/root/usr/bin/git
find $w/root -type f | wc -l
