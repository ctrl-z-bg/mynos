# $NetBSD$
# MyNOS's SDL2 (mynos-7wqy.41): SDL 2's interface over SDL 3, whose drivers
# MyNOS has (ports/sdl3, doc/decisions/sdl3.md, "SDL 2"). Named SDL2, so
# that what needs devel/SDL2 takes it: mk.conf.mynos sets
# BUILDLINK_PKGSRCDIR.SDL2 to this folder. It loads libSDL3.so.0 with dlopen.

DISTNAME=	sdl2-compat-2.32.76
PKGNAME=	SDL2-${DISTNAME:S/sdl2-compat-//}
CATEGORIES=	devel
MASTER_SITES=	${MASTER_SITE_GITHUB:=libsdl-org/}
GITHUB_PROJECT=	sdl2-compat
GITHUB_RELEASE=	release-${PKGVERSION_NOREV}

MAINTAINER=	pkgsrc-users@NetBSD.org
HOMEPAGE=	https://github.com/libsdl-org/sdl2-compat
COMMENT=	SDL 2's interface over SDL 3 (sdl2-compat)
LICENSE=	zlib

USE_LANGUAGES=	c

CMAKE_CONFIGURE_ARGS+=	-DSDL2COMPAT_TESTS=OFF
CMAKE_CONFIGURE_ARGS+=	-DSDL2COMPAT_X11=OFF
CMAKE_CONFIGURE_ARGS+=	-DSDL2COMPAT_WERROR=OFF

# (pkg-config's name for SDL 2 is sdl2: what programs ask)
post-install:
	${LN} -sf sdl2-compat.pc ${DESTDIR}${PREFIX}/lib/pkgconfig/sdl2.pc

.include "../../devel/cmake/build.mk"
.include "../../devel/SDL3/buildlink3.mk"
.include "../../mk/dlopen.buildlink3.mk"
.include "../../mk/bsd.pkg.mk"
