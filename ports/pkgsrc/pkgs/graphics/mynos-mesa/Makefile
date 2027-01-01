# $NetBSD$
# MyNOS's OpenGL for pkgsrc's packages (mynos-rawl.19, mynos-ysxl): a
# picture, in the cross root, of MyNOS's own package mesa (ports/mesa: its
# libraries, in /usr/local/pkg/mesa), for what needs graphics/MesaLib to be
# built with. Needed to build only: on MyNOS the libraries are the package
# mesa's (ports/pkgsrc/needs). Never published. /mynos/build/mesa-ARCH/stage
# is made by ports/mesa/build.sh ARCH.

DISTNAME=	MesaLib-26.3.3
CATEGORIES=	graphics
MASTER_SITES=	# none
DISTFILES=	# none

MAINTAINER=	pkgsrc-users@NetBSD.org
HOMEPAGE=	https://mesa3d.org/
COMMENT=	MyNOS's OpenGL, to build packages with
LICENSE=	mit

NO_CHECKSUM=	yes
NO_CONFIGURE=	yes
NO_BUILD=	yes
WRKSRC=		${WRKDIR}
USE_TOOLS+=	pax tr

.include "../../mk/bsd.prefs.mk"

MYNOS_MESA=	/mynos/build/mesa-${MACHINE_ARCH}/stage
MYNOS_MESA_DIR=	pkg/mesa
INSTALLATION_DIRS=	${MYNOS_MESA_DIR}/lib ${MYNOS_MESA_DIR}/include lib/pkgconfig
CHECK_FILES=		no
CHECK_SHLIBS_SUPPORTED=	no
CHECK_RELRO_SUPPORTED=	no
GENERATE_PLIST+=	(cd ${DESTDIR}${PREFIX} && ${FIND} ${MYNOS_MESA_DIR} lib ! -type d);

do-install:
	cd ${MYNOS_MESA}/include && pax -rw . ${DESTDIR}${PREFIX}/${MYNOS_MESA_DIR}/include/
	cd ${MYNOS_MESA}/lib && pax -rw . ${DESTDIR}${PREFIX}/${MYNOS_MESA_DIR}/lib/
	for l in EGL GLESv2 OpenGL; do \
		f=$$(cd ${MYNOS_MESA}/lib && ${ECHO} lib$$l.so.*); \
		${LN} -s $$f ${DESTDIR}${PREFIX}/${MYNOS_MESA_DIR}/lib/lib$$l.so; \
	done
	# (VirtualGL's libGL has GLX and the calls it takes for itself; the other
	# gl functions are libOpenGL's, which it needs: a linker's script)
	${ECHO} 'INPUT ( libGL.so.1 libOpenGL.so.0 )' > ${DESTDIR}${PREFIX}/${MYNOS_MESA_DIR}/lib/libGL.so
	for l in GL EGL GLESv2; do \
		${PRINTF} 'Name: %s\nDescription: OpenGL on MyNOS\nVersion: %s\nLibs: -L%s/lib -l%s\nCflags: -I%s/include\n' \
			$$l ${PKGVERSION_NOREV} ${PREFIX}/${MYNOS_MESA_DIR} $$l ${PREFIX}/${MYNOS_MESA_DIR} \
			> ${DESTDIR}${PREFIX}/lib/pkgconfig/$$(${ECHO} $$l | ${TR} A-Z a-z).pc; \
	done

.include "../../mk/bsd.pkg.mk"
