#!/bin/sh
# The Open POSIX Test Suite (LTP's testcases/open_posix_testsuite, release
# 20260930) for MyNOS: its conformance tests, each a program, built with
# MyNOS's own compilers. GPL version 2: the sources are fetched and their
# hash checked, never kept in this repository.
#
# Usage: ports/posixtest/build.sh [ARCH]     (x86_64, the default)
# Needs that architecture's libmynos built first. In build/posixtest-ARCH:
# the suite's tree, its programs (*.run-test) next to their sources; the
# ones that did not build are in build.log (a dozen: glibc's extensions,
# POSIX options MyNOS does not declare). ports/posixtest/test.sh runs them.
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
v=20260930
src=build/posixtest-src
w=build/posixtest-$arch
mkdir -p $src
[ -f $src/ltp-full-$v.tar.xz ] || {
    curl -fsSL -o $src/ltp-full-$v.tar.xz.part \
        https://github.com/linux-test-project/ltp/releases/download/$v/ltp-full-$v.tar.xz
    mv $src/ltp-full-$v.tar.xz.part $src/ltp-full-$v.tar.xz; }
echo "b9837481134fa6eabce91c2fba57d96695f81360468f83e11e6982584ad4d29d  $src/ltp-full-$v.tar.xz" | sha256sum -c --quiet
rm -rf $w; mkdir -p $w
tar -xJf $src/ltp-full-$v.tar.xz -C $w --strip-components=3 ltp-full-$v/testcases/open_posix_testsuite
cp ports/posixtest/run.sh $w/run.sh
# (MyNOS's side, ports/target.sh, in a compiler of the build's own: the
# suite's makefiles link with $(CC) and give it only -lpthread and the like)
tools/in-container.sh $image sh -euc "
  T=/mynos/$tree; W=/mynos/$w; K=\$W/.kh; MYNOS_ARCH=$arch
  . /mynos/ports/target.sh
  mkdir -p \$W/.bin
  cat > \$W/.bin/cc <<EOS
#!/bin/sh
link=yes
for a; do case \\\$a in -c|-E|-S|-M|-MM) link= ;; esac; done
if [ -n \"\\\$link\" ]; then exec \$TARGET_CC \$TARGET_CPPFLAGS \"\\\$@\" \$TARGET_LDFLAGS \$TARGET_LIBS
else exec \$TARGET_CC \$TARGET_CPPFLAGS \"\\\$@\"; fi
EOS
  chmod +x \$W/.bin/cc
  # (--host: configure would run its tests, MyNOS's programs, here)
  case $arch in i386) host=i686 ;; *) host=$arch ;; esac
  cd \$W && ./configure --host=\$host-pc-linux-musl CC=\$W/.bin/cc > configure.log 2>&1 && make generate-makefiles > /dev/null 2>&1
  make -k -j8 conformance-all > build.log 2>&1 || true
  echo \"build.sh: \$(find conformance -name '*.run-test' | wc -l) programs built\"
"
