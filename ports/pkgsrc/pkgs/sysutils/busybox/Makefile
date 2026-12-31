# $NetBSD$
# MyNOS's BusyBox (mynos-n1kt.4): the program alone, bin/busybox, no
# command of its own in PREFIX/bin: run as "busybox ls". pkgsrc's index is
# MyNOS's and MyNOX's, and in MyNOX /usr/local/bin is before /bin: links
# there would cover the system's commands (Cesare, 2026-12-31). pkgsrc has
# no BusyBox (pkgsrc-wip's is 1.3.1, 2012, Linux's only). The release and
# the configuration of ports/busybox (MyNOX's, Cesare's), its overlay in
# files/config with the two changes it says.

DISTNAME=	busybox-1.38.0
CATEGORIES=	sysutils
MASTER_SITES=	https://busybox.net/downloads/
EXTRACT_SUFX=	.tar.bz2

MAINTAINER=	pkgsrc-users@NetBSD.org
HOMEPAGE=	https://busybox.net/
COMMENT=	Small versions of the common Unix commands in one program
LICENSE=	gnu-gpl-v2

USE_LANGUAGES=	c
# (BusyBox keeps its configuration in itself, compressed by bzip2)
USE_TOOLS+=	gmake bzip2

BB_MAKE=	${SETENV} ${MAKE_ENV} ${GMAKE} -C ${WRKSRC} HOSTCC=${NATIVE_CC:Q} \
		CC=${CC:Q} AR=${AR:Q} SKIP_STRIP=y V=1

do-configure:
	${BB_MAKE} defconfig
	${SH} ${FILESDIR}/configure.sh ${WRKSRC}/.config ${FILESDIR}/config
	yes '' | ${BB_MAKE} oldconfig

do-build:
	${BB_MAKE} busybox

do-install:
	${INSTALL_PROGRAM_DIR} ${DESTDIR}${PREFIX}/bin
	${INSTALL_PROGRAM} ${WRKSRC}/busybox ${DESTDIR}${PREFIX}/bin/busybox

.include "../../mk/bsd.pkg.mk"
