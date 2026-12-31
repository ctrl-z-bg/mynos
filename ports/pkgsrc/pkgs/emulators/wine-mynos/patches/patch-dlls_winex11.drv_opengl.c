$NetBSD$

MyNOS: Xmynos has no GLX; MyNOS's libGL (VirtualGL) answers for it, and
says so through glXQueryExtension. Its XQueryExtension, which says the
same, is not the one called here: libX11 was bound before libGL came, by
dlopen (mynos-rawl.17). No GLX request reaches the server: glx_opcode 0.

--- dlls/winex11.drv/opengl.c.orig
+++ dlls/winex11.drv/opengl.c
@@ -661,7 +661,12 @@
 
     if(!X11DRV_WineGL_InitOpenglInfo()) goto failed;
 
+#ifdef WINE_MYNOS
+    Bool (*query)( Display *, int *, int * ) = dlsym( opengl_handle, "glXQueryExtension" );
+    if (query && query( gdi_display, &error_base, &event_base ))
+#else
     if (XQueryExtension( gdi_display, "GLX", &glx_opcode, &event_base, &error_base ))
+#endif
     {
         TRACE("GLX is up and running error_base = %d\n", error_base);
     } else {
