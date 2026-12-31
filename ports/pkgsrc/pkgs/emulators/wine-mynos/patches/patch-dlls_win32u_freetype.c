$NetBSD$

MyNOS: its TrueType fonts (Liberation, DejaVu) are in one folder,
/share/fonts, read as Android's /system/fonts is (no fontconfig;
WINE_MYNOS, which the Makefile defines). Wine's default lists put
Liberation Sans, Serif and Mono in place of Arial, Times New Roman and
Courier New.

--- dlls/win32u/freetype.c.orig
+++ dlls/win32u/freetype.c
@@ -1097,7 +1097,7 @@
     return AddFontToList( NULL, NULL, ptr, size, flags );
 }
 
-#ifdef __ANDROID__
+#if defined(__ANDROID__) || defined(WINE_MYNOS)
 static BOOL ReadFontDir(const char *dirname, BOOL external_fonts)
 {
     DIR *dir;
@@ -1548,6 +1548,8 @@
     load_mac_fonts();
 #elif defined(__ANDROID__)
     ReadFontDir("/system/fonts", TRUE);
+#elif defined(WINE_MYNOS)
+    ReadFontDir("/share/fonts", TRUE);
 #endif
 }
 
