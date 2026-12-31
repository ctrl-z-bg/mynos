$NetBSD$

MyNOS: no display (no X server, or no DISPLAY): say how to start one. The
text reaches the program's error (win32u's nodrv_CreateWindow), at most 79
characters. Only X11's driver tried: the package has no other (with the
default list, wayland's, missing, came last and said "The graphics driver is
missing. Check your build!" in its place).

--- programs/explorer/desktop.c.orig
+++ programs/explorer/desktop.c
@@ -40,7 +40,7 @@
 #define DESKTOP_CLASS_ATOM ((LPCWSTR)MAKEINTATOM(32769))
 #define DESKTOP_ALL_ACCESS 0x01ff
 
-static const WCHAR default_driver[] = L"mac,x11,wayland";
+static const WCHAR default_driver[] = L"x11";
 
 static BOOL using_root = TRUE;
 
@@ -1041,7 +1041,7 @@
             strcpy( error, "The graphics driver is missing. Check your build!" );
             break;
         case ERROR_DLL_INIT_FAILED:
-            strcpy( error, "Make sure that your display server is running and that its variables are set." );
+            strcpy( error, "No X server: start one (Xmynos :0 &), then export DISPLAY=:0 (package xserver)" );
             break;
         default:
             sprintf( error, "Unknown error (%lu).", GetLastError() );
