$NetBSD$

MyNOS: Xmynos has no GLX; MyNOS's libGL (VirtualGL) answers for it, and
says so through glXQueryExtension. Its XQueryExtension, which says the
same, is not the one called here: libX11 was bound before libGL came, by
dlopen (mynos-rawl.17). No GLX request reaches the server: glx_opcode 0.
And the GL extension string kept as a copy: it is the context's, which is
destroyed before the string is read again (init_wgl_extensions); freed
memory there faulted on MyNOS (status 0xc0000005 from get_pixel_formats).

--- dlls/winex11.drv/opengl.c.orig
+++ dlls/winex11.drv/opengl.c
@@ -401,7 +401,8 @@
     }
     gl_renderer = (const char *)pglGetString(GL_RENDERER);
     gl_version  = (const char *)pglGetString(GL_VERSION);
-    glExtensions = (const char *) pglGetString(GL_EXTENSIONS);
+    /* (a copy: the string is the context's, destroyed below) */
+    glExtensions = strdup( (const char *) pglGetString(GL_EXTENSIONS) ?: "" );
 
     /* Get the common GLX version supported by GLX client and server ( major/minor) */
     pglXQueryVersion(gdi_display, &glxVersion[0], &glxVersion[1]);
@@ -661,7 +662,12 @@
 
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
