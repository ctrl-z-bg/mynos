# Cross toolchain for MyNOS: musl's compiler with libmynos, as
# MyNOS's ports/target.sh says it (TOOLDIR made by tooldir.sh).

.for _t_ in ar as ld nm objcopy objdump ranlib readelf strip
TOOLS_PATH.${MACHINE_GNU_PLATFORM}-${_t_}?=	\
	${TOOLDIR}/bin/${MACHINE_GNU_PLATFORM}-${_t_}
TOOLS_CREATE+=	${MACHINE_GNU_PLATFORM}-${_t_}
.endfor

TOOLS_PLATFORM.strip?=		${TOOLDIR}/bin/${MACHINE_GNU_PLATFORM}-strip
TOOLS_PATH.ar?=			${TOOLDIR}/bin/${MACHINE_GNU_PLATFORM}-ar
TOOLS_CREATE+=			ar
TOOLS_PATH.ranlib?=		${TOOLDIR}/bin/${MACHINE_GNU_PLATFORM}-ranlib
TOOLS_CREATE+=			ranlib
TOOLS_PATH.readelf?=		${TOOLDIR}/bin/${MACHINE_GNU_PLATFORM}-readelf
TOOLS_CREATE+=			readelf

CC=		${TOOLDIR}/bin/${MACHINE_GNU_PLATFORM}-gcc
CXX=		${TOOLDIR}/bin/${MACHINE_GNU_PLATFORM}-g++
CPP=		${TOOLDIR}/bin/${MACHINE_GNU_PLATFORM}-cpp
LD=		${TOOLDIR}/bin/${MACHINE_GNU_PLATFORM}-ld

# a package's REQUIRES: MyNOS's libraries its programs need, read by
# tooldir.sh's mynos-ldd (the build machine's ldd listed its own)
LDD=		${TOOLDIR}/bin/mynos-ldd
LDD_ENV=	MYNOS_LDD_PATH=${DESTDIR}${PREFIX}/lib:${_CROSS_DESTDIR}${PREFIX}/lib
