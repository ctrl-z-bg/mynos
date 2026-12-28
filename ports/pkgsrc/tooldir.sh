#!/bin/sh
# Makes TOOLDIR (the first argument) for pkgsrc's cross builds for MyNOS:
# x86_64-pc-linux-musl-gcc, -g++ and friends: musl-cross-make's compilers
# (the mynos-dosbox container's /opt/cross) with MyNOS's flags, as
# ports/target.sh says them. Also the cross root (the second argument):
# the compilers' own sysroot, where pkgsrc installs the dependencies.
# T is MyNOS's x86-64 tree.
#
# Dynamic programs and shared libraries (the default, mynos-7wqy.39;
# MYNOS_SHARED=no: static), as loader.md has them: position-independent, linked to MyNOS's
# libc.mynos.2.so (musl and libmynos in one), started by /lib/ld-mynos;
# the cross root's C library and start files are then MyNOS's own.
#
# MYNOS_ARCH (mynos-7wqy.38): x86_64 (the default), i386 or aarch64; the
# compilers are named as pkgsrc names that processor (i486-pc-linux-musl
# for the i386), T is its MyNOS tree (/mynos for the i386, which builds in
# the sources).
set -eu
D=$1; R=$2; K=$D/kh; MYNOS_ARCH=${MYNOS_ARCH:-x86_64}
case $MYNOS_ARCH in
    x86_64)  m=x86_64-linux-musl  P=x86_64-pc-linux-musl  t=/mynos/build/x86_64/tree ;;
    i386)    m=i686-linux-musl    P=i486-pc-linux-musl    t=/mynos ;;
    aarch64) m=aarch64-linux-musl P=aarch64-pc-linux-musl t=/mynos/build/aarch64/tree ;;
    *) echo "tooldir.sh: no processor $MYNOS_ARCH" >&2; exit 2 ;;
esac
T=${T:-$t}
X=/opt/cross/bin/$m
MYNOS_CC=$X-gcc
. /mynos/ports/target.sh
# (readlink: musl's realpath asks for it after libmynos has been searched,
# and would get musl's, a call MyNOS has not: ports/dosbox)
TARGET_LDFLAGS="$TARGET_LDFLAGS -Wl,-u,readlink"
mkdir -p $D/bin
for c in gcc g++; do
cat > $D/bin/$P-$c <<EOS
#!/bin/sh
# MyNOS's compiler: musl's, libmynos's headers first, a static program of
# MyNOS's when it links. (-shared: none in a static build, MYNOS_SHARED=no.)
link=yes
for a; do case \$a in -c|-S|-E|-M|-MM) link= ;; -shared) echo "\$0: a static build (MYNOS_SHARED=no): no shared libraries" >&2; exit 1 ;; esac; done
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
if [ "${MYNOS_SHARED:-yes}" != no ]; then
L=$T/loader/out
DYNLINK="-Wl,--dynamic-linker=/lib/libc.mynos.2.so -Wl,-z,max-page-size=4096 -Wl,--hash-style=gnu -Wl,--build-id=none"
CRTB=$($X-gcc -print-file-name=crtbeginS.o)
for c in gcc g++; do
# (g++'s own libraries, -nostdlib took them away: libstdc++ linked in, as
# MyNOS has no libstdc++.so, with libgcc_eh for exceptions; mynos-7wqy.41)
xl= xe=
[ $c = g++ ] && xl="-Wl,-Bstatic -lstdc++ -Wl,-Bdynamic -lm" xe=$($X-gcc -print-file-name=libgcc_eh.a)
# (libssp_nonshared: the i386's __stack_chk_fail_local, which -fstack-protector
# calls there and musl keeps hidden in its static libc; FLAC's, mynos-7wqy.41)
ssp=$($X-gcc -print-file-name=libssp_nonshared.a); [ -f "$ssp" ] || ssp=
# (libatomic linked in, as libstdc++: MyNOS has no libatomic.so; DOSBox-X's
# on the AArch64, mynos-7wqy.41)
atomic=$($X-gcc -print-file-name=libatomic.a)
DYNEND="$DYNLINK $ssp $L/libc.mynos.2.so $($X-gcc -print-libgcc-file-name) $xe $($X-gcc -print-file-name=crtendS.o) $L/crtn.o"
cat > $D/bin/$P-$c <<EOS
#!/bin/sh
# MyNOS's compiler, dynamic (mynos-7wqy.39): position-independent code; a
# program is a PIE whose interpreter is /lib/libc.mynos.2.so, a library is
# -shared; both linked to libc.mynos.2.so, the cross root's libc.so.
link=yes shared= own=
for a; do case \$a in -c|-S|-E|-M|-MM) link= ;; -shared) shared=yes ;; -nostdlib) own=yes ;; esac; done
[ \$# -gt 0 ] || link=
first=1
for a; do
  [ -n "\$first" ] && { set --; first=; }
  case \$a in -I/usr/include|-L/usr/lib|-static) ;; -lc) [ -n "\$link" ] || set -- "\$@" "\$a" ;; -latomic) set -- "\$@" $atomic ;; *) set -- "\$@" "\$a" ;; esac
done
# (the start files, the C library and libgcc named here: the compiler's
# own, musl's, come before the cross root's otherwise)
# (-nostdlib given: libtool's, which names them itself, as it saw them here)
if [ -n "\$link" ] && [ -n "\$own" ]; then
  exec $X-$c -fPIC $TARGET_CPPFLAGS "\$@" $ssp $DYNLINK
elif [ -n "\$link" ] && [ -z "\$shared" ]; then
  exec $X-$c -fPIC $TARGET_CPPFLAGS -pie -nostdlib $L/Scrt1.o $L/crti.o $CRTB "\$@" $xl $DYNEND
elif [ -n "\$link" ]; then
  exec $X-$c -fPIC $TARGET_CPPFLAGS -nostdlib $L/crti.o $CRTB "\$@" $xl $DYNEND
else
  exec $X-$c -fPIC $TARGET_CPPFLAGS "\$@"
fi
EOS
done
fi
cat > $D/bin/$P-cpp <<EOS
#!/bin/sh
# (the build machine's headers, never MyNOS's)
first=1
for a; do [ -n "\$first" ] && { set --; first=; }; [ "\$a" = -I/usr/include ] || set -- "\$@" "\$a"; done
exec $X-gcc -E $TARGET_CPPFLAGS "\$@"
EOS
ln -sf $P-gcc $D/bin/$P-cc
ln -sf $P-g++ $D/bin/$P-c++
# ldd as pkgsrc reads it for a package's REQUIRES (mk/pkgformat/pkg/
# metadata.mk): the build machine's ldd took MyNOS's programs for its own and
# listed Linux's libraries (mynos-bn2u.1). Each NEEDED library, from the
# program's dynamic section, looked for in MYNOS_LDD_PATH (the package's
# DESTDIR and the cross root: LDD_ENV, cross.MyNOS.mk), named by its place in
# MyNOS: /usr/local/lib, or /lib for MyNOS's C library.
cat > $D/bin/mynos-ldd <<EOS
#!/bin/sh
for f; do
  $X-readelf -dW "\$f" 2>/dev/null | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | while read n; do
    case \$n in libc.mynos.*) printf '\t%s => /lib/%s (0)\n' "\$n" "\$n"; continue ;; esac
    w=
    IFS=:; for d in \${MYNOS_LDD_PATH:-}; do [ -e "\$d/\$n" ] && { w=/usr/local/lib/\$n; break; }; done; unset IFS
    printf '\t%s => %s (0)\n' "\$n" "\${w:-not found}"
  done
done
EOS
chmod +x $D/bin/mynos-ldd
for t in ar as ld nm objcopy objdump ranlib readelf strip; do ln -sf $X-$t $D/bin/$P-$t; done
chmod +x $D/bin/$P-gcc $D/bin/$P-g++ $D/bin/$P-cpp
# the build machine's compilers (NATIVE_CC, a package's BUILD_CC): its own
# programs first, /usr/bin's ld; else the cross ld a package's tools put on
# PATH is the one found (AArch64's cannot link for this machine)
mkdir -p /t/native
for c in gcc g++; do printf '#!/bin/sh\nexec /usr/bin/%s -B/usr/bin/ "$@"\n' $c > /t/native/$c; chmod +x /t/native/$c; done
# the cross root: pkgsrc gives the compilers --sysroot=R
S=/opt/cross/$m
mkdir -p $R/usr
if [ "${MYNOS_SHARED:-yes}" != no ]; then
  # (the C library and its start files MyNOS's: libc.so is libc.mynos.2.so,
  # whose name the programs keep; libm, libpthread... empty, as musl's)
  for d in include; do ln -sfn $S/$d $R/$d; ln -sfn $S/$d $R/usr/$d; done
  rm -rf $R/lib $R/usr/lib; mkdir -p $R/lib; ln -sfn ../lib $R/usr/lib
  for f in $S/lib/*; do case ${f##*/} in libc.so|libc.a|crt1.o|Scrt1.o|rcrt1.o|crti.o|crtn.o|ld-musl-*) ;; *) ln -sf $f $R/lib/ ;; esac; done
  cp $L/libc.mynos.2.so $R/lib/libc.so
  cp $L/Scrt1.o $L/crti.o $L/crtn.o $R/lib/
  ln -sf Scrt1.o $R/lib/crt1.o
else
  for d in include lib; do ln -sfn $S/$d $R/$d; ln -sfn $S/$d $R/usr/$d; done
fi
