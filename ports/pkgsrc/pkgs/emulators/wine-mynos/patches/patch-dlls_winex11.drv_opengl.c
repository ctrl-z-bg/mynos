$NetBSD$

MyNOS: Xmynos has no GLX; MyNOS's libGL (VirtualGL) answers for it, by
its own XQueryExtension, asked here by name: the one this file calls is
libX11's, bound before libGL came by dlopen (mynos-rawl.17). glx_opcode is
then VirtualGL's, as the GLX errors it makes carry (a context version it
cannot make: wined3d tries the next one).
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
+    Bool (*query)( Display *, const char *, int *, int *, int * ) = dlsym( opengl_handle, "XQueryExtension" );
+    if (query && query( gdi_display, "GLX", &glx_opcode, &event_base, &error_base ))
+#else
     if (XQueryExtension( gdi_display, "GLX", &glx_opcode, &event_base, &error_base ))
+#endif
     {
         TRACE("GLX is up and running error_base = %d\n", error_base);
     } else {
