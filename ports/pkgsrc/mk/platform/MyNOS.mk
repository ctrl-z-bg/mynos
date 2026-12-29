# Variable definitions for MyNOS (a microkernel with a POSIX library,
# libmynos, over musl). Programs are shared, or static with MYNOS_SHARED=no.
# Cross-built from Linux (USE_CROSS_COMPILE, mk.conf.mynos), or built inside
# MyNOX on x86-64 (mk.conf.native).

ECHO_N?=	${ECHO} -n
PKGLOCALEDIR?=	share
TYPE?=		type			# Shell builtin
PS?=		/bin/ps
SU?=		/bin/su
NOLOGIN?=	/bin/false
USERADD?=	/bin/false
GROUPADD?=	/bin/false

CPP_PRECOMP_FLAGS?=	# unset
DEF_UMASK?=		022
DEFAULT_SERIAL_DEVICE?=	/dev/null
# Shared libraries and dynamic programs, by MyNOS's loader
# (doc/decisions/loader.md), with tooldir.sh's compilers made the same
# way: the default (Cesare, 2026-12-27, mynos-7wqy.39); MYNOS_SHARED=no in
# mk.conf, static programs only.
.if ${MYNOS_SHARED:Uyes} != "no"
EXPORT_SYMBOLS_LDFLAGS?=	-Wl,-E
.else
EXPORT_SYMBOLS_LDFLAGS?=	# no dynamic symbol table
.endif
PKG_TOOLS_BIN?=		${LOCALBASE}/sbin
ROOT_CMD?=		${SU} - root -c
ROOT_GROUP?=		root
ROOT_USER?=		root
SERIAL_DEVICES?=	/dev/null
ULIMIT_CMD_datasize?=	: ulimit -d
ULIMIT_CMD_stacksize?=	: ulimit -s
ULIMIT_CMD_memorysize?=	: ulimit -m
ULIMIT_CMD_cputime?=	: ulimit -t

_OPSYS_SYSTEM_RPATH=	/lib:/usr/lib
_OPSYS_LIB_DIRS?=	/lib /usr/lib
_OPSYS_INCLUDE_DIRS?=	/usr/include

# musl has them
_OPSYS_PREFER.getopt?=		native
_OPSYS_PREFER.gettext?=		native
_OPSYS_PREFER.iconv?=		native
_OPSYS_PREFER.sysexits?=	native
_OPSYS_PREFER.dl?=		native
_OPSYS_PREFER.pthread?=		native

_OPSYS_HAS_INET6=	no	# netd has IPv4 only
_OPSYS_HAS_JAVA=	no
_OPSYS_HAS_MANZ=	no
_OPSYS_PTHREAD_AUTO=	yes	# in the C library (musl)
.if ${MYNOS_SHARED:Uyes} != "no"
_OPSYS_SHLIB_TYPE=	ELF	# libc.mynos.2.so's loader (musl's)
.else
_OPSYS_SHLIB_TYPE=	none	# static programs only (as FreeMiNT)
.endif
_PATCH_CAN_BACKUP=	yes
_PATCH_BACKUP_ARG?= 	-b -V simple -z
_USE_RPATH=		no	# static programs; dynamic ones find /usr/local/lib by musl's default path
_STRIPFLAG_CC?=		${_INSTALL_UNSTRIPPED:D:U-s}
_STRIPFLAG_INSTALL?=	${_INSTALL_UNSTRIPPED:D:U-s}
_OPSYS_SUPPORTS_CWRAPPERS=	yes
_OPSYS_SUPPORTS_MKTOOLS=	yes
_OPSYS_CAN_CHECK_SHLIBS=	no
# no REQUIRES or PROVIDES in +BUILD_INFO (mk/pkgformat/pkg/metadata.mk): the
# build machine's ldd read MyNOS's programs as its own, and listed Linux's
# libraries; the right ones, pkg_add, installing a dependency into the cross
# root, looks for on the build machine (it reads a destdir only with -P,
# which pkgsrc does not give it). As pkgsrc's emulator packages (mynos-bn2u.3)
CHECK_SHLIBS_SUPPORTED=	no
_OPSYS_CAN_CHECK_SSP=		no
_OPSYS_SUPPORTS_FORTIFY=	no	# musl has no _FORTIFY_SOURCE
_OPSYS_SUPPORTS_RELRO=		no	# static, linked at 0x40000000
_OPSYS_SUPPORTS_SSP=		no

.if ${MACHINE_ARCH} == "x86_64"
ABI?=		64
.endif

OPSYS_HAS_SENDFILE=	# defined
OPSYS_HAS_POSIX_SPAWN=	# defined

# No shared libraries: libtool's packages build static ones only.
.if ${MYNOS_SHARED:Uyes} == "no"
.if defined(GNU_CONFIGURE) || defined(USE_LIBTOOL)
CONFIGURE_ARGS+=	--disable-shared --enable-static
.endif
# CMake's and meson's, the same (brotli, harfbuzz: Emacs with X)
CMAKE_CONFIGURE_ARGS+=	-DBUILD_SHARED_LIBS=OFF
MESON_ARGS+=		-Ddefault_library=static -Dprefer_static=true
.endif

# Run-time tools the target has where the native system has them (the
# cross check in mk/tools/replace.mk): /bin/sh is POSIX in MyNOX (BusyBox ash).
_OPSYS_CROSS_RUN_TOOLS=	sh install-info	# (install-info: registering info files, which MyNOS does not read)
