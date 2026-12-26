#!/bin/sh
# pjdfstest (github.com/pjd/pjdfstest, 85a8aea of 2026) for MyNOS: the POSIX
# semantics of a file system (rename, link, unlink, mkdir, chmod, chown,
# open, symlink, truncate, utimensat...), its tests sh scripts that run
# its program. BSD licence: fetched and its hash checked, never kept here.
#
# Usage: ports/pjdfstest/build.sh [ARCH]     (x86_64, the default)
# In build/pjdfstest-ARCH: pjdfstest (static, MyNOS's), tests/, and
# ports/pjdfstest's run.sh; ports/pjdfstest/test.sh runs them in MyNOX.
# Two changes to its tests: conf (MyNOX taken for Linux, the file system
# given by the run: MyNOS has no df -T), and random names made with md5sum,
# MyNOX having no openssl (with none they were empty, and a loop endless).
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    i386)    tree=.;                  image=dev ;;
    x86_64)  tree=build/x86_64/tree;  image=dev-x86_64 ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64 ;;
    *) echo "build.sh: i386, x86_64 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] || { echo "build.sh: build MyNOS for $arch first" >&2; exit 1; }
c=85a8aea9e685999ef0540392fd80535f873d7ff7
src=build/pjdfstest-src
w=build/pjdfstest-$arch
mkdir -p $src
[ -f $src/pjdfstest-$c.tar.gz ] || {
    curl -fsSL -o $src/pjdfstest-$c.tar.gz.part https://github.com/pjd/pjdfstest/archive/$c.tar.gz
    mv $src/pjdfstest-$c.tar.gz.part $src/pjdfstest-$c.tar.gz; }
echo "2005cdd83b76204177cf136792b1f2058a7418b4fc5b203f51274a698547d754  $src/pjdfstest-$c.tar.gz" | sha256sum -c --quiet
rm -rf $w; mkdir -p $w
tar -xzf $src/pjdfstest-$c.tar.gz -C $w --strip-components=1
cp ports/pjdfstest/config.h ports/pjdfstest/run.sh $w/
cp ports/pjdfstest/conf $w/tests/conf
sed -i "s/openssl md5 | awk '{print \$NF}'/md5sum | awk '{print \$1}'/" $w/tests/misc.sh
[ $(grep -c md5sum $w/tests/misc.sh) = 2 ] || { echo "build.sh: misc.sh not as expected" >&2; exit 1; }
tools/in-container.sh $image sh -euc "
  T=/mynos/$tree; W=/mynos/$w; K=\$W/.kh; MYNOS_ARCH=$arch
  . /mynos/ports/target.sh
  cd \$W && \$TARGET_CC \$TARGET_CPPFLAGS -O2 -D_GNU_SOURCE -I. -o pjdfstest pjdfstest.c \$TARGET_LDFLAGS \$TARGET_LIBS
  \$TARGET_STRIP pjdfstest"
ls -l $w/pjdfstest
