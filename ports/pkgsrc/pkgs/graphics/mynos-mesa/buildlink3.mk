# $NetBSD$
# (graphics/MesaLib/buildlink3.mk comes here on MyNOS: pkgsrc.patch)

BUILDLINK_TREE+=	MesaLib

.if !defined(MESALIB_BUILDLINK3_MK)
MESALIB_BUILDLINK3_MK:=

BUILDLINK_API_DEPENDS.MesaLib+=	MesaLib>=26.3
BUILDLINK_PKGSRCDIR.MesaLib?=	../../graphics/mynos-mesa
BUILDLINK_DEPMETHOD.MesaLib?=	build
BUILDLINK_INCDIRS.MesaLib+=	pkg/mesa/include
BUILDLINK_LIBDIRS.MesaLib+=	pkg/mesa/lib
# (where MyNOS's package mesa has them)
BUILDLINK_LDFLAGS.MesaLib+=	-Wl,-rpath,/usr/local/pkg/mesa/lib
# (CMake's FindOpenGL: that directory, and libGL, which has GLX and brings
# libOpenGL; its first choice is a libOpenGL with a libGLX, glvnd's)
CMAKE_PREFIX_PATH+=		${BUILDLINK_DIR}/pkg/mesa
CMAKE_CONFIGURE_ARGS+=		-DOpenGL_GL_PREFERENCE=LEGACY

.include "../../x11/libX11/buildlink3.mk"
.endif

BUILDLINK_TREE+=	-MesaLib
