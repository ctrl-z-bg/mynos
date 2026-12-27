#!/bin/sh
# ports/vst3/build.sh's part in the mynos-dosbox container
set -eu
arch=$1
cd /mynos
sdk=/mynos/build/vst3-src/vst3sdk
w=/mynos/build/vst3-$arch
tree=/mynos/build/$arch/tree; [ $arch = i386 ] && tree=/mynos
tri=$arch; [ $arch = i386 ] && tri=i686            # (the musl cross compilers' names; the bundles' folder stays i386-linux)
cxx="$tri-linux-musl-g++"; cc="$tri-linux-musl-gcc"; strip=$tri-linux-musl-strip
flags="-O2 -fPIC -std=c++17 -DRELEASE=1 -I$sdk -Wno-deprecated-declarations"
o=$w/obj; mkdir -p $o
# (projectversion.h: what the SDK's cmake would make from its template, the SDK's version)
mkdir -p $w/gen && cat > $w/gen/projectversion.h <<'H'
#pragma once
#define MAJOR_VERSION_STR "3"
#define MAJOR_VERSION_INT 3
#define SUB_VERSION_STR "8"
#define SUB_VERSION_INT 8
#define RELEASE_NUMBER_STR "1"
#define RELEASE_NUMBER_INT 1
#define BUILD_NUMBER_STR "84"
#define BUILD_NUMBER_INT 84
#define FULL_VERSION_STR "3.8.1.84"
#define VERSION_STR "3.8.1"
H
flags="$flags -I$w/gen"
comp() { f=$1; out=$o/$(echo $f | tr / _).o; [ -f $out ] || $cxx $flags -c $sdk/$f -o $out; echo $out; }
common="base/source/baseiids.cpp base/source/fbuffer.cpp base/source/fdebug.cpp base/source/fdynlib.cpp
 base/source/fobject.cpp base/source/fstreamer.cpp base/source/fstring.cpp base/source/timer.cpp
 base/source/updatehandler.cpp base/thread/source/fcondition.cpp base/thread/source/flock.cpp
 pluginterfaces/base/conststringtable.cpp pluginterfaces/base/coreiids.cpp pluginterfaces/base/funknown.cpp
 pluginterfaces/base/ustring.cpp public.sdk/source/common/commoniids.cpp public.sdk/source/common/memorystream.cpp
 public.sdk/source/common/pluginview.cpp public.sdk/source/common/commonstringconvert.cpp
 public.sdk/source/vst/vstinitiids.cpp public.sdk/source/vst/utility/stringconvert.cpp
 public.sdk/source/common/threadchecker_linux.cpp"
hosting="public.sdk/source/vst/hosting/module.cpp public.sdk/source/vst/hosting/hostclasses.cpp
 public.sdk/source/vst/hosting/parameterchanges.cpp public.sdk/source/vst/hosting/eventlist.cpp
 public.sdk/source/vst/hosting/plugprovider.cpp public.sdk/source/vst/hosting/connectionproxy.cpp
 public.sdk/source/vst/hosting/pluginterfacesupport.cpp public.sdk/source/vst/hosting/processdata.cpp"
plugsdk="public.sdk/source/main/pluginfactory.cpp public.sdk/source/main/moduleinit.cpp public.sdk/source/main/linuxmain.cpp
 public.sdk/source/vst/vstaudioeffect.cpp public.sdk/source/vst/vstcomponent.cpp public.sdk/source/vst/vstcomponentbase.cpp
 public.sdk/source/vst/vsteditcontroller.cpp public.sdk/source/vst/vstbus.cpp public.sdk/source/vst/vstparameters.cpp
 public.sdk/source/vst/vstnoteexpressiontypes.cpp public.sdk/source/vst/vstrepresentation.cpp"
C=""; for f in $common; do C="$C $(comp $f)"; done
H=""; for f in $hosting; do H="$H $(comp $f)"; done
P=""; for f in $plugsdk; do P="$P $(comp $f)"; done

# ---- vst3host: MyNOS's libc (libmynos in it), libstdc++ beside it ----
$cxx $flags -I$tree/mynos-lib/include -c /mynos/ports/vst3/host/vst3host.cpp -o $o/vst3host.o
$cc -O2 -fPIC -c /mynos/ports/clap/host/xwin.c -o $o/xwin.o
$cxx -pie -o $w/vst3host $o/vst3host.o $o/xwin.o $H $C \
    -Wl,--dynamic-linker=/lib/libc.mynos.2.so -Wl,-rpath,'$ORIGIN' -Wl,--hash-style=gnu -Wl,-z,max-page-size=4096 \
    $tree/loader/out/libc.mynos.2.so
cp /opt/cross/$tri-linux-musl/lib/libstdc++.so.6 /opt/cross/$tri-linux-musl/lib/libgcc_s.so.1 $w/
$strip --strip-unneeded $w/vst3host $w/libstdc++.so.6 $w/libgcc_s.so.1
echo "ok   vst3host"

# ---- the SDK's example plugins, each a bundle NAME.vst3/Contents/ARCH-linux/NAME.so:
# mda's set (the mda-vst3 package) in mda/, adelay (a test) in test/ ----
bundle() {
  name=$1; shift
  dir=$1; shift
  b=$w/$dir/$name.vst3/Contents/$arch-linux; mkdir -p $b
  objs=""
  for f in "$@"; do objs="$objs $(comp $f)"; done
  if $cxx -shared -o $b/$name.so $objs $P $C -Wl,--no-undefined -Wl,--hash-style=gnu -Wl,-z,max-page-size=4096 2> $w/$name.err; then
    $strip --strip-unneeded $b/$name.so; echo "ok   $name $(stat -c %s $b/$name.so)"
  else echo "FAIL $name: $(grep -m2 -E 'error|undefined' $w/$name.err | tr '\n' ' ')"; fi
}
mda=$(cd $sdk && ls public.sdk/samples/vst/mda-vst3/source/*.cpp)
bundle mda-vst3 mda $mda public.sdk/source/vst/utility/vst2persistence.cpp
bundle adelay test public.sdk/samples/vst/adelay/source/adelaycontroller.cpp public.sdk/samples/vst/adelay/source/adelayprocessor.cpp public.sdk/samples/vst/adelay/source/factory.cpp public.sdk/source/vst/utility/testing.cpp
