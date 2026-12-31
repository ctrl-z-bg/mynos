$NetBSD$

MyNOS: soundd's sound driver (winesoundd.drv), the only one built, tried
(mynos-m3mx.35).

--- dlls/mmdevapi/main.c.orig
+++ dlls/mmdevapi/main.c
@@ -125,7 +125,8 @@
 
 static BOOL WINAPI init_driver(INIT_ONCE *once, void *param, void **context)
 {
-    static WCHAR default_list[] = L"pulse,alsa,oss,coreaudio";
+    /* MyNOS: soundd's, the only one built (winesoundd.drv) */
+    static WCHAR default_list[] = L"soundd";
     DriverFuncs driver;
     HKEY key;
     WCHAR reg_list[256], *p, *next, *driver_list = default_list;
