# $NetBSD$
# Wine 11.0 for MyNOS (mynos-m3mx.8, doc/decisions/wine.md): pkgsrc's own
# emulators/wine is 9.0, builds its Windows half with the host's compiler
# and cannot cross-build. This one is ports/wine's build in pkgsrc's form:
#   - Wine's tools for the build machine first (widl, winebuild, wrc...),
#     with NATIVE_CC, in ${WRKDIR}/tools; then Wine for MyNOS with them
#     (--with-wine-tools);
#   - the Unix half (wine, wineserver, the .so files) with MyNOS's
#     compiler, the PE half with llvm-mingw (clang and lld for Windows,
#     fetched as a second distfile: a program of the build machine's);
#   - its display driver X11's (winex11.drv on Xmynos), on pkgsrc's X
#     libraries and FreeType, which become its dependencies.
# patches/patch-configure: no preloader, PIE programs.
# patches/patch-dlls_win32u_freetype.c: MyNOS's fonts, /share/fonts (WINE_MYNOS).
# patches/patch-programs_explorer_desktop.c: no display: how to start Xmynos
# (X11 the only driver tried).
# patches/patch-loader_wine.inf.in: Liberation for Arial, Times New Roman, Courier New.
# pkg installs xserver with it: ports/pkgsrc/needs (mynos-m3mx.34).
# Sound: soundd's driver, files/winesoundd.drv (mynos-m3mx.35), copied into
# Wine's tree; patch-configure builds it, patch-dlls_mmdevapi_main.c tries it.
# 32-bit programs (mynos-m3mx.31): patch-dlls_ntdll_unix_signal__x86__64.c,
# their segments in the LDT as on macOS; the i386 PE half beside x86_64's.
# OpenGL, and Direct3D on it (mynos-rawl.17): MyNOS's Mesa (graphics/MesaLib
# is graphics/mynos-mesa; the package mesa on MyNOS, ports/pkgsrc/needs), by
# GLX: patch-dlls_winex11.drv_x11drv__main.c, patch-dlls_winex11.drv_opengl.c.

DISTNAME=	wine-11.0
PKGREVISION=	4
CATEGORIES=	emulators
MASTER_SITES=	https://dl.winehq.org/wine/source/11.0/
EXTRACT_SUFX=	.tar.xz
LLVM_MINGW=	llvm-mingw-20261215-ucrt-ubuntu-22.04-x86_64
SITES.${LLVM_MINGW}.tar.xz= \
		${MASTER_SITE_GITHUB:=mstorsjo/}llvm-mingw/releases/download/20261215/
DISTFILES=	${DEFAULT_DISTFILES} ${LLVM_MINGW}.tar.xz

MAINTAINER=	pkgsrc-users@NetBSD.org
HOMEPAGE=	https://www.winehq.org/
COMMENT=	Windows programs on MyNOS (Wine 11.0, 64-bit and 32-bit, X11, sound, OpenGL)
LICENSE=	gnu-lgpl-v2.1

ONLY_FOR_PLATFORM=	MyNOS-*-x86_64

USE_LANGUAGES=	c
USE_TOOLS+=	bison gmake perl pkg-config
# (flex as a tool of the build machine's only: pkgsrc's tool "flex" would
# build its library for MyNOS too, which Wine does not use and which does
# not cross-build, its gm4)
TOOL_DEPENDS+=	flex>=2.5.4a:../../devel/flex
GNU_CONFIGURE=	yes
UNLIMIT_RESOURCES=	datasize
CHECK_PIE_SUPPORTED=	no

TOOL_DEPENDS+=	freetype2-[0-9]*:../../graphics/freetype2
CONFIGURE_ENV+=	FLEX=${TOOLBASE}/bin/flex

WINE_TOOLS=	${WRKDIR}/tools
PREPEND_PATH+=	${WRKDIR}/${LLVM_MINGW}/bin

# (patch-configure's switch: pkgsrc names the host x86_64-pc-linux-musl,
# ports/wine x86_64-mynos-linux-musl)
CONFIGURE_ENV+=		wine_mynos=yes
CPPFLAGS+=		-DWINE_MYNOS
# (the Windows side's code too, built by llvm-mingw: wined3d's patch)
CONFIGURE_ENV+=		CROSSCFLAGS="-g -O2 -DWINE_MYNOS"
CONFIGURE_ARGS+=	--with-wine-tools=${WINE_TOOLS}
# 32-bit programs too (WoW64: the i386 PE half, llvm-mingw's i686; one
# 64-bit Unix half; mynos-m3mx.31)
CONFIGURE_ARGS+=	--enable-archs=i386,x86_64
CONFIGURE_ARGS+=	--disable-tests --disable-win16
CONFIGURE_ARGS+=	--with-x --with-freetype --with-opengl
# X's extensions that Xmynos answers, each its library loaded by name
# (mynos-m3mx.25): display modes (RandR), raw and relative pointer events
# (XInput 2; XInput 1 for tablets), Windows' colour cursors (Xcursor, on
# Render's ARGB cursors), clipboard owner changes (XFIXES). Without:
# XF86VidMode (Xorg's own server only; Wine's fallback for RandR),
# Xinerama (Xmynos is one screen), Xcomposite (for OpenGL's child windows).
X_EXTS=			xrandr xinput xinput2 xcursor xfixes
.for x in ${X_EXTS}
CONFIGURE_ARGS+=	--with-${x}
.endfor
.for w in alsa capi coreaudio cups dbus ffmpeg fontconfig gettext gphoto \
	gnutls gssapi gstreamer inotify krb5 netapi opencl oss pcap \
	pcsclite pulse sane sdl udev unwind usb v4l2 vulkan wayland \
	xcomposite xinerama xxf86vm
CONFIGURE_ARGS+=	--without-${w}
.endfor
# The Unix libraries' own folder in their RPATH: each needs ntdll.so by
# name, which wine loaded by its path; musl finds it only by a search
# (mynos-m3mx.16, mynos-72g8). /usr/local/lib, pkgsrc's wrapper adds:
# libX11 and libXext linked, libXrender, FreeType and the extensions'
# libraries loaded by name.
LDFLAGS+=	-Wl,-rpath,${PREFIX}/lib/wine/x86_64-unix

# Wine's tools for the build machine (with FreeType: sfnt2fon makes Wine's
# bitmap fonts), in an environment of its own: pkgsrc's is the cross build's
# (and pkgsrc's wrappers named clang out: winebuild runs the clang it
# finds, for the PE half, llvm-mingw's; pkgsrc's is MyNOS's gcc)
pre-configure:
	${RM} -f ${WRKDIR}/.cwrapper/bin/clang ${WRKDIR}/.cwrapper/bin/clang++ \
	    ${WRKDIR}/.cwrapper/bin/clang-cpp
	${MKDIR} ${WINE_TOOLS}
	cd ${WINE_TOOLS} && ${SETENV} PATH=${PATH:Q} CC=${NATIVE_CC:Q} \
	    CFLAGS=-O2 CPPFLAGS= LDFLAGS= PKG_CONFIG=false FLEX=${TOOLBASE}/bin/flex \
	    FREETYPE_CFLAGS=-I${TOOLBASE}/include/freetype2 \
	    FREETYPE_LIBS="-L${TOOLBASE}/lib -Wl,-rpath,${TOOLBASE}/lib -lfreetype" \
	    ${CONFIG_SHELL} ${WRKSRC}/configure --enable-win64 --without-x \
	    --without-mingw --disable-tests --without-unwind > configure.log 2>&1 \
	    || { ${TAIL} -30 configure.log; exit 1; }
	cd ${WINE_TOOLS} && ${SETENV} PATH=${PATH:Q} ${GMAKE} -j${MAKE_JOBS:U1} \
	    __tooldeps__ > make.log 2>&1 || { ${TAIL} -30 make.log; exit 1; }

# soundd's sound driver: a folder of Wine's dlls, as Wine's own drivers are
post-extract:
	${CP} -R ${FILESDIR}/winesoundd.drv ${WRKSRC}/dlls/

# configure only notes an extension it does not find: here that stops the build
# (and the sound driver must be in the build)
post-configure:
	${GREP} -q 'dlls/winesoundd.drv' ${WRKSRC}/Makefile || \
		{ ${ECHO} "wine-mynos: no dlls/winesoundd.drv in Wine's Makefile"; exit 1; }
	for d in SONAME_LIBXRANDR SONAME_LIBXI SONAME_LIBXCURSOR SONAME_LIBXFIXES \
	    HAVE_X11_EXTENSIONS_XINPUT2_H; do \
		${GREP} -q "^#define $$d " ${WRKSRC}/include/config.h || \
		{ ${ECHO} "wine-mynos: configure found no $$d"; exit 1; }; \
	done

# What running programs does not need: the headers and import libraries
# (for building with winegcc), its manual pages, the desktop's files; in
# bin, all but wineserver (a cross build's links: notepad, winecfg...,
# which `wine notepad` starts as well), and the command wine, a link to
# the loader (a cross build installs none). Stripped: the Unix half with
# MyNOS's strip, the PE half with llvm-mingw's.
post-install:
	${RM} -rf ${DESTDIR}${PREFIX}/include ${DESTDIR}${PREFIX}/share/man \
	    ${DESTDIR}${PREFIX}/share/applications
	${FIND} ${DESTDIR}${PREFIX}/lib -name '*.a' -exec ${RM} {} +
	cd ${DESTDIR}${PREFIX}/bin && for f in *; do \
	    case $$f in wineserver) ;; *) ${RM} -f $$f ;; esac; done
	${LN} -s ../lib/wine/x86_64-unix/wine ${DESTDIR}${PREFIX}/bin/wine
	${FIND} ${DESTDIR}${PREFIX} -name '*.so' -exec ${STRIP} --strip-unneeded {} +
	${STRIP} --strip-unneeded ${DESTDIR}${PREFIX}/lib/wine/x86_64-unix/wine \
	    ${DESTDIR}${PREFIX}/bin/wineserver
	${FIND} ${DESTDIR}${PREFIX}/lib/wine/x86_64-windows ${DESTDIR}${PREFIX}/lib/wine/i386-windows -type f \
	    -exec ${WRKDIR}/${LLVM_MINGW}/bin/llvm-strip --strip-debug {} + \
	    2>/dev/null || ${TRUE}

# Thousands of files, as Wine's version gives them: the PLIST is made
GENERATE_PLIST+=	cd ${DESTDIR}${PREFIX} && \
			${FIND} * \( -type f -o -type l \) -print | ${SORT};

.include "../../graphics/freetype2/buildlink3.mk"
.include "../../graphics/MesaLib/buildlink3.mk"
.include "../../x11/libX11/buildlink3.mk"
.include "../../x11/libXext/buildlink3.mk"
.include "../../x11/libXrender/buildlink3.mk"
.include "../../x11/libXcursor/buildlink3.mk"
.include "../../x11/libXfixes/buildlink3.mk"
.include "../../x11/libXi/buildlink3.mk"
.include "../../x11/libXrandr/buildlink3.mk"
.include "../../mk/dlopen.buildlink3.mk"
.include "../../mk/pthread.buildlink3.mk"
.include "../../mk/bsd.pkg.mk"
