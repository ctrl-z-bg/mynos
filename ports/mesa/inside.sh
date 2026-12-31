#!/bin/sh
# ports/mesa/build.sh's part in the mynos-mesa container: inside.sh ARCH JOBS
set -eu
a=$1; jobs=$2; t=$a-linux-musl; top=$PWD; w=$top/build/mesa-$a
DYN=$top/build/$a/tree/loader/out; L=$top/build/$a/tree/mynos-lib; X=$w/xlibs; I=$w/inst; ld=$w/ldlink
drivers=softpipe; [ $a = aarch64 ] && drivers=v3d,softpipe; [ $a = x86_64 ] && drivers=crocus,softpipe
quiet() { "$@" > $w/log 2>&1 || { grep -n 'error\|undefined' $w/log | head -20; tail -30 $w/log; exit 1; }; }
SO="-Wl,--hash-style=gnu -Wl,-z,max-page-size=4096 -Wl,-rpath,\$ORIGIN"
WRAP="-Wl,--wrap=mmap,--wrap=munmap,--wrap=ioctl,--wrap=loader_open_device"
# (at the link only: MyNOS's libc as libc.so, which musl's loader takes for the libc running)
mkdir -p $ld; ln -sf $DYN/libc.mynos.2.so $ld/libc.so
cat > $w/cross.txt <<X
[binaries]
c = '$t-gcc'
cpp = '$t-g++'
ar = '$t-ar'
strip = '$t-strip'
pkg-config = 'pkg-config'
[built-in options]
c_link_args = ['-Wl,--allow-shlib-undefined','-Wl,--unresolved-symbols=ignore-in-shared-libs','-Wl,--wrap=mmap,--wrap=munmap,--wrap=ioctl,--wrap=loader_open_device','-Wl,--hash-style=gnu','-Wl,-z,max-page-size=4096','-Wl,-rpath,\$ORIGIN','-L$I/lib','-Wl,--no-as-needed','-ldrm','-Wl,--as-needed']
cpp_link_args = c_link_args
[properties]
pkg_config_libdir = '$I/lib/pkgconfig'
[host_machine]
system = 'linux'
cpu_family = '$a'
cpu = '$a'
endian = 'little'
X

# 1. libdrm: its headers, and MyNOS's own in its place
if [ ! -f $I/lib/pkgconfig/libdrm.pc ]; then
    sed '/link_args/d' $w/cross.txt > $w/cross-drm.txt
    o=; for d in intel radeon amdgpu nouveau vmwgfx freedreno vc4 etnaviv man-pages cairo-tests valgrind; do o="$o -D$d=disabled"; done
    quiet meson setup $w/b-drm $w/libdrm --cross-file $w/cross-drm.txt -Dprefix=$I -Dlibdir=lib -Ddefault_library=static -Dtests=false $o
    quiet ninja -C $w/b-drm install
    rm -f $I/lib/libdrm.a
fi
$t-gcc -O2 -fPIC -Wall -shared $WRAP $SO -Wl,-soname,libdrm.so.2 -I$L/include -I$I/include -I$I/include/libdrm -I$w/mesa/include \
    -o $I/lib/libdrm.so ports/mesa/mynos_drm.c $DYN/libc.mynos.2.so
cp $I/lib/libdrm.so $ld/libdrm.so.2

# 2. Mesa (mynos_egl.h: its windows)
cp ports/mesa/mynos_egl.h $w/mesa/include/
# (Intel's drivers have shaders in OpenCL C: Mesa's own two tools for them,
# of this machine)
clc=
if [ $a = x86_64 ]; then
    clc="-Dmesa-clc=system -Dprecomp-compiler=system"
    if [ ! -x $w/clc/bin/mesa_clc ] || [ ! -x $w/clc/bin/vtn_bindgen2 ]; then
        o=; for d in shader-cache zstd expat xmlconfig gbm glx egl gles1 gles2 glvnd valgrind libunwind; do o="$o -D$d=disabled"; done
        rm -rf $w/b-clc
        quiet meson setup $w/b-clc $w/mesa -Dprefix=$w/clc -Dbuildtype=release -Dplatforms= -Dgallium-drivers= -Dvulkan-drivers= -Dopengl=false \
            -Dbuild-tests=false -Dllvm=enabled -Dspirv-tools=enabled -Dmesa-clc=enabled -Dinstall-mesa-clc=true $o
        quiet ninja -j $jobs -C $w/b-clc install
    fi
    PATH=$w/clc/bin:$PATH
fi
if [ ! -f $w/b-mesa/build.ninja ]; then
    o=$clc; for d in llvm shader-cache zstd expat xmlconfig gbm glx glvnd spirv-tools valgrind libunwind gles1; do o="$o -D$d=disabled"; done
    quiet meson setup $w/b-mesa $w/mesa --cross-file $w/cross.txt -Dprefix=$I -Dlibdir=lib -Dbuildtype=release -Ddefault_library=shared \
        -Db_lundef=false -Dplatforms= -Dgallium-drivers=$drivers -Dvulkan-drivers= -Degl=enabled -Dgles2=enabled -Dopengl=true -Dbuild-tests=false $o
fi
quiet ninja -j $jobs -C $w/b-mesa install
quiet ninja -C $w/b-mesa src/mesa/glapi/glapi/libglapi_bridge.a
cp ports/mesa/mynos_egl.h $I/include/
cp $w/mesa/include/GL/glx.h $w/mesa/include/GL/glxext.h $I/include/GL/

# 3. libOpenGL: Mesa's OpenGL functions under their names
o=$w/o; rm -rf $o; mkdir -p $o/include $o/lib
RL="-Wl,-rpath-link,$ld:$X/lib:$I/lib:$o/lib"
$t-gcc -D_GNU_SOURCE -O2 -fPIC -Wall -c -o $o/getproc.o ports/mesa/getproc.c
$t-gcc -shared -Wl,-Bsymbolic $SO $RL -Wl,-soname,libOpenGL.so.0 -o $o/lib/libOpenGL.so.0 $o/getproc.o \
    -Wl,--whole-archive $w/b-mesa/src/mesa/glapi/glapi/libglapi_bridge.a -Wl,--no-whole-archive $I/lib/libgallium-*.so $I/lib/libEGL.so $w/b-mesa/src/util/libmesa_util.a

# 4. libGL: VirtualGL's library, the real OpenGL the next after it
V=$w/virtualgl
sed 's|@INLINE@|inline __attribute__((always_inline))|' $V/include/vglinline.h.in > $o/include/vglinline.h
# (no System V memory for its settings: no window of its own to change them)
sed -e 's|@CMAKE_INSTALL_FULL_BINDIR@|/usr/local/pkg/mesa/bin|' \
    -e 's|^#if FCONFIG_USESHM == 1|#if FCONFIG_USESHM != 1\nstatic inline int fconfig_getshmid(void) { return -1; }\n#else|' \
    $V/server/fakerconfig.h.in > $o/include/fakerconfig.h
printf '#define VGL_FAKER_NAME "GL"\n#define VGL_DLFAKER_NAME "none"\n#define VGL_GEFAKER_NAME "none"\n' > $o/include/vendor.h
printf '#define __BUILD "MyNOS"\n#define __APPNAME "VirtualGL"\n#define __VERSION "3.1.5"\n' > $o/include/ver.h
cp $w/libjpeg-turbo/src/turbojpeg.h $o/include/
DEF="-D_GNU_SOURCE -DINFAKER"
$t-gcc -E -P $DEF $V/server/faker-mapfile.c > $o/map
F="-O2 -fPIC -w -include $o/include/ver.h $DEF -DLIBX11_18 -D__BITS=64 -DFCONFIG_USESHM=0 -D_LARGEFILE_SOURCE -I$o/include -I$V/include -I$V/common -I$V/server -I$X/include -I$I/include"
{ for f in backend ContextHash ContextHashEGL EGLXDisplayHash EGLXVirtualWin EGLXWindowHash FakePbuffer faker faker-egl faker-gl faker-glx faker-sym faker-x11 fakerconfig GlobalCriticalSection GLXDrawableHash glxvisual PbufferHashEGL PixmapHash RBOContext TransPlugin VirtualDrawable VirtualPixmap VirtualWin VisualHash WindowHash X11Trans vglconfigLauncher VGLTrans; do echo $V/server/$f.cpp; done
  for f in common/Frame.cpp common/Profiler.cpp util/GenericQ.cpp util/Log.cpp util/Mutex.cpp util/Thread.cpp util/Socket.cpp util/bmp.c util/pf.c util/fbx.c; do echo $V/$f; done
  echo $top/ports/mesa/nojpeg.c; } > $o/list
F="$F" t=$t o=$o xargs -P $jobs -I@ sh -c 'c=$t-gcc; case @ in *.cpp) c=$t-g++ ;; esac; $c $F -c -o $o/$(basename @).o @' < $o/list
# (-Bsymbolic-functions: its own X functions are its own to it, in a program
# that has libX11 before it too)
$t-g++ -shared -Wl,-Bsymbolic-functions -static-libstdc++ -static-libgcc $SO $RL -Wl,-soname,libGL.so.1 -Wl,--version-script,$o/map -Wl,-z,defs -o $o/lib/libGL.so.1 \
    $o/*.cpp.o $o/*.c.o $o/lib/libOpenGL.so.0 $I/lib/libEGL.so $X/lib/libXext.so $X/lib/libX11.so

# 5. the stage: each library under its soname, stripped
s=$w/stage; rm -rf $s $w/tests; mkdir -p $s/lib $s/bin $w/tests
cp $o/lib/* $s/lib/; cp $I/lib/libdrm.so $s/lib/libdrm.so.2
cp -L $I/lib/libEGL.so.1 $I/lib/libGLESv2.so.2 $I/lib/libz.so.1 $I/lib/libgallium-*.so $s/lib/
for l in libstdc++.so.6 libgcc_s.so.1; do cp -L $($t-g++ -print-file-name=$l) $s/lib/; done
$t-strip --strip-unneeded $s/lib/*
mkdir -p $s/include; cp -r $I/include/EGL $I/include/GL $I/include/GLES2 $I/include/GLES3 $I/include/KHR $I/include/mynos_egl.h $s/include/
{ echo "Mesa (libEGL, libGLESv2, libOpenGL, libgallium): MIT, parts SGI-B-2.0 and BSL-1.0; libGL is VirtualGL: the wxWindows Library Licence; libz: zlib's;"
  echo "libstdc++, libgcc_s: GCC's, GPL 3 or later with the GCC Runtime Library Exception; libdrm.so.2: MyNOS's (LGPL 2.1 with its exception)"
  for f in mesa/licenses/MIT mesa/licenses/SGI-B-2.0 mesa/licenses/BSL-1.0 virtualgl/LICENSE.txt virtualgl/LGPL.txt mesa/subprojects/zlib-1.3.1/LICENSE; do echo; echo "==== $f"; cat $w/$f; done; } > $s/COPYING

# 6. programs, MyNOS's dynamic ones (mynos-dynamic.mk)
program() {   # out source libraries
    out=$1 c=$2; shift 2
    $t-gcc -O2 -fPIC -w -nostdinc -isystem $DYN/include -isystem $($t-gcc -print-file-name=include) -I$L/include -I$X/include -I$I/include -c -o $o/p.o $c
    $t-gcc -pie -nostdlib -s -Wl,--build-id=none -Wl,-z,max-page-size=4096 -Wl,--hash-style=gnu -Wl,--dynamic-linker=/lib/libc.mynos.2.so \
        $RL -Wl,-rpath,/usr/local/pkg/mesa/lib:/usr/local/pkg/xlibs/lib -o $out $DYN/Scrt1.o $DYN/crti.o $o/p.o "$@" \
        $DYN/libc.mynos.2.so $($t-gcc -print-libgcc-file-name) $DYN/crtn.o
}
program $s/bin/glxgears $w/mesa-demos/src/xdemos/glxgears.c $o/lib/libGL.so.1 $o/lib/libOpenGL.so.0 $X/lib/libX11.so
program $w/tests/rendertest tests/render/rendertest.c
for p in triangle more window hang; do program $w/tests/$p tests/render/$p.c $I/lib/libEGL.so $I/lib/libGLESv2.so; done
