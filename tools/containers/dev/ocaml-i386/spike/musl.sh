#!/bin/sh
# musl.sh: the strand built as MyNOS's x86_64 dev container builds its
# MYNOS_OCAMLOPT (CC=musl-gcc, static), in the i386 dev image (mynos-dev),
# installed into ../musl-native (mounted at /opt/ocaml-musl-native)
cd "$(dirname "$0")/.."
rm -rf work-musl && cp -a src-5.5.2 work-musl
cp -r strand/asmcomp-i386 work-musl/asmcomp/i386
cp strand/runtime-i386.S work-musl/runtime/i386.S
cp strand/testsuite-tools/asmgen_i386.S work-musl/testsuite/tools/asmgen_i386.S
for p in strand/patches/*.patch; do patch -s -p1 -d work-musl < "$p"; done
rm -rf musl-native && mkdir musl-native
podman run --rm --arch=386 -v "$PWD/work-musl:/w:Z" -v "$PWD/musl-native:/opt/ocaml-musl-native:Z" \
  -w /w localhost/mynos-dev sh -c '
  setarch i686 ./configure --prefix=/opt/ocaml-musl-native CC=musl-gcc LDFLAGS=-static \
      --disable-shared --disable-ocamldoc --disable-ocamltest \
      --disable-debug-runtime --disable-instrumented-runtime > /w/musl-configure.log 2>&1 || { tail -20 /w/musl-configure.log; exit 1; }
  make -s world > /dev/null 2>&1
  make asmcomp.depend ARCHES=i386 >/dev/null 2>&1
  sed -n "/ifeq \"\$(ARCH)\" \"i386\"/,/endif/p" asmcomp.depend >> .depend; rm -f asmcomp.depend
  make -j12 world.opt > /w/musl-build.log 2>&1 && make install >> /w/musl-build.log 2>&1
  tail -3 /w/musl-build.log; /opt/ocaml-musl-native/bin/ocamlopt -config | grep -E "^architecture|^native_c_compiler|^c_compiler"'
