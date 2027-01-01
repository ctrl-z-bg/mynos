$NetBSD$

MyNOS: OpenGL through GLX, MyNOS's libGL on Xmynos (VirtualGL over MyNOS's
Mesa), not EGL: that Mesa's EGL has no X platform, only its own windows and
none (mynos-rawl.17). The registry's UseEGL still chooses.

--- dlls/winex11.drv/x11drv_main.c.orig
+++ dlls/winex11.drv/x11drv_main.c
@@ -68,7 +68,11 @@ Window root_window;
 BOOL usexvidmode = TRUE;
 BOOL usexrandr = TRUE;
 BOOL usexcomposite = TRUE;
+#ifdef WINE_MYNOS
+BOOL use_egl = FALSE;
+#else
 BOOL use_egl = TRUE;
+#endif
 BOOL use_take_focus = TRUE;
 BOOL use_primary_selection = FALSE;
 BOOL use_system_cursors = TRUE;
