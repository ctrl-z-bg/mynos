#!/bin/bash
# Emacs from pkgsrc for MyNOS (doc/guides/pkgsrc.md, "A package that runs
# what it builds"). Emacs's build runs programs it has just compiled
# (make-docfile, then temacs to load and dump its Lisp), and MyNOS's do not
# run on Linux: this machine's Emacs, the same source, does that part; MyNOS's
# temacs becomes the package's emacs, and its dump is made in MyNOX
# (emacs-dump.sh). In the mynos-dosbox container, /t the pkgsrc folder.
#
#   emacs.sh stage [PKGPATH]           built and installed in the staging
#                                      area, without the dump
#   emacs.sh package [PKGPATH] PDMP    the dump put in, the package made
#
# PKGPATH: editors/emacs30-nox11 (default), or editors/emacs30.
set -eu
step=$1; P=${2:-editors/emacs30-nox11}
cd /t; export PATH=/t/pkg/bin:/t/pkg/sbin:$PATH TAR_OPTIONS=--no-same-owner
WRK=/t/pkgsrc/$P/work.MyNOS-2.0-x86_64; W=$WRK/emacs-30.2; D=$WRK/.destdir/usr/local
H=/t/emacs-host; T=/t/emacs-target
static() { file "$1" | grep -q "statically linked"; }
case $step in
stage)
  (cd pkgsrc/$P && bmake configure) > /t/emacs-configure.log 2>&1
  # 1. the same Emacs for this machine: its tools and its temacs
  rm -rf $H; cp -a $W $H
  (cd $H && { make distclean > /dev/null 2>&1 || true; } &&
   ./configure --without-all --without-x --without-ns --without-makeinfo CC=/usr/bin/gcc \
     CPPFLAGS=-I/t/pkg/include LDFLAGS="-L/t/pkg/lib -Wl,-rpath,/t/pkg/lib" &&
   make -j16) > /t/emacs-host.log 2>&1
  # 2. the dump, in MyNOS, reads the installed Lisp (the build tree's otherwise)
  sed -i 's|^#define PATH_DUMPLOADSEARCH .*|#define PATH_DUMPLOADSEARCH "/usr/local/share/emacs/30.2/lisp"|' $W/src/epaths.h
  # 3. the build stops at make-docfile, MyNOS's: this machine's in its place
  (cd pkgsrc/$P && bmake build) > /t/emacs-build1.log 2>&1 || true
  cp $H/lib-src/make-docfile $H/lib-src/make-fingerprint $W/lib-src/
  touch $W/lib-src/make-docfile $W/lib-src/make-fingerprint
  # 4. then at temacs's first run: MyNOS's temacs kept, this machine's in its place
  (cd pkgsrc/$P && bmake build) > /t/emacs-build2.log 2>&1 || true
  static $W/src/temacs || { echo "emacs.sh: no temacs of MyNOS's (/t/emacs-build2.log)" >&2; exit 1; }
  mkdir -p $T; cp $W/src/temacs $T/temacs; cp $W/lisp/loadup.el $T/
  cp $H/src/temacs $W/src/temacs; touch $W/src/temacs
  rm -f $W/src/bootstrap-emacs $W/src/bootstrap-emacs.pdmp
  # 5. the rest (the Lisp compiled, installed), then MyNOS's emacs in the staging area
  (cd pkgsrc/$P && bmake build && bmake stage-install) > /t/emacs-build3.log 2>&1
  cp $T/temacs $D/bin/emacs-30.2
  rm -f $D/libexec/emacs/30.2/*/emacs.pdmp
  echo "emacs.sh: staged in $D; its dump: emacs-dump.sh, then emacs.sh package"
  ;;
package)
  L=$(echo $D/libexec/emacs/30.2/*/); cp "$3" ${L}emacs.pdmp
  rm -f $WRK/.package_done                # (again: from the staging area as it is)
  (cd pkgsrc/$P && bmake package) > /t/emacs-package.log 2>&1
  ls -la /t/pkgsrc/packages.MyNOS-2.0-x86_64/All/ | grep emacs
  ;;
*) echo "usage: emacs.sh stage|package [PKGPATH] [PDMP]" >&2; exit 2 ;;
esac
