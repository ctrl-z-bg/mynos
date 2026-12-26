#!/bin/sh
# Makes TOOLDIR (the first argument) for pkgsrc's cross builds for MyNOS:
# x86_64-pc-linux-musl-gcc, -g++ and friends: musl-cross-make's compilers
# (the mynos-dosbox container's /opt/cross) with MyNOS's flags, as
# ports/target.sh says them. Also the cross root (the second argument):
# the compilers' own sysroot, where pkgsrc installs the dependencies.
# T is MyNOS's x86-64 tree.
set -eu
D=$1; R=$2; T=${T:-/mynos/build/x86_64/tree}; K=$D/kh; MYNOS_ARCH=x86_64
X=/opt/cross/bin/x86_64-linux-musl
MYNOS_CC=$X-gcc
. /mynos/ports/target.sh
# (readlink: musl's realpath asks for it after libmynos has been searched,
# and would get musl's, a call MyNOS has not: ports/dosbox)
TARGET_LDFLAGS="$TARGET_LDFLAGS -Wl,-u,readlink"
P=x86_64-pc-linux-musl
mkdir -p $D/bin
for c in gcc g++; do
cat > $D/bin/$P-$c <<EOS
#!/bin/sh
# MyNOS's compiler: musl's, libmynos's headers first, a static program of
# MyNOS's when it links. (-shared: MyNOS has no shared libraries.)
link=yes
for a; do case \$a in -c|-S|-E|-M|-MM) link= ;; -shared) echo "\$0: MyNOS has no shared libraries" >&2; exit 1 ;; esac; done
[ \$# -gt 0 ] || link=
# (the build machine's headers and libraries, never MyNOS's: itcl's
# configure was given -I/usr/include by Tcl's; -lc dropped when linking: the
# C library comes after libmynos, and the compiler adds it at the end
# anyway; a -lc of a configure test put it first)
first=1
for a; do
  [ -n "\$first" ] && { set --; first=; }
  case \$a in -I/usr/include|-L/usr/lib) ;; -lc) [ -n "\$link" ] || set -- "\$@" "\$a" ;; *) set -- "\$@" "\$a" ;; esac
done
if [ -n "\$link" ]; then
  exec $X-$c $TARGET_CPPFLAGS "\$@" $TARGET_LDFLAGS $TARGET_LIBS
else
  exec $X-$c $TARGET_CPPFLAGS "\$@"
fi
EOS
done
cat > $D/bin/$P-cpp <<EOS
#!/bin/sh
# (the build machine's headers, never MyNOS's)
first=1
for a; do [ -n "\$first" ] && { set --; first=; }; [ "\$a" = -I/usr/include ] || set -- "\$@" "\$a"; done
exec $X-gcc -E $TARGET_CPPFLAGS "\$@"
EOS
ln -sf $P-gcc $D/bin/$P-cc
ln -sf $P-g++ $D/bin/$P-c++
for t in ar as ld nm objcopy objdump ranlib readelf strip; do ln -sf $X-$t $D/bin/$P-$t; done
chmod +x $D/bin/$P-gcc $D/bin/$P-g++ $D/bin/$P-cpp
# the cross root: pkgsrc gives the compilers --sysroot=R
S=/opt/cross/x86_64-linux-musl
mkdir -p $R/usr
for d in include lib; do ln -sfn $S/$d $R/$d; ln -sfn $S/$d $R/usr/$d; done
