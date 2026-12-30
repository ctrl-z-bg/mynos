#!/bin/sh
# pkgsrc's tree made ready to build inside MyNOX (mynos-7wqy.51): MyNOS's
# files and changes, and pkgsrc's makefiles for Linux as MyNOS's too (their
# libraries want neither lorder nor BSD's tsort -q, which MyNOX has not).
# Usage: ports/pkgsrc/native-tree.sh PKGSRC     (a tree just unpacked)
# Then, in MyNOX, as root (what is made in /usr/local is root's), with the
# gcc package (pkg install gcc) under other names than its own: a compiler
# in /usr/local is one of pkgsrc's to it, not the system's, and MyNOX's cc
# is tcc. CC is a whole path: the bootstrap puts /usr/local/bin, where pkg's
# own gcc is, first in PATH. In /home/user (/tmp is memory):
#   mkdir cc; for l in cc:gcc c++:g++ gcc:gcc g++:g++ cpp:cpp; do
#       ln -s /usr/local/pkg/gcc/bin/${l#*:} cc/${l%:*}; done
#   export PATH=$PWD/cc:/usr/local/pkg/gcc/bin:/usr/local/bin:/usr/local/sbin:$PATH
#   cd PKGSRC/bootstrap && CC=/home/user/cc/gcc SH=/bin/sh sh ./bootstrap --prefix /usr/local \
#       --pkgdbdir /usr/local/pkgdb --sysconfbase /etc --varbase /var --workdir /home/user/bw --make-jobs 4
#   cat ports/pkgsrc/mk.conf.native >> /usr/local/etc/mk.conf
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cd "${1:?usage: native-tree.sh PKGSRC}"
cp -r "$here/mk" .
patch -s -p1 < "$here/pkgsrc.patch"
sh "$here/localpatches.sh" "$PWD/localpatches" > /dev/null
cd pkgtools/bootstrap-mk-files/files/mods
for f in Linux.*; do cp "$f" "MyNOS.${f#Linux.}"; done
