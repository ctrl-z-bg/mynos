#!/bin/sh
# pkgsrc's local patches for MyNOS (LOCALPATCHES, mynos-7wqy.41), made from
# the ports they come from, so that each change stays in one place:
#   devel/SDL3: ports/sdl3's patches (MyNOS's display and sound drivers in
#   SDL's lists and CMake, the software renderer's) and its two drivers,
#   as new files
#   converters/fribidi: its man page's rule, cross-building, copied the
#   shipped page onto itself when built in its sources (cp: same file)
#   emulators/dosbox-x: musl's C++ NULL is nullptr, not glibc's __null
#   (NULL compared with an enum, passed for an integer), and its ioperm is
#   in sys/io.h, not glibc's sys/perm.h; without X11 it does not know the
#   screen's size, keeps -1 x -1 and took it for one, 65535, at the full
#   screen: it drew far past its surface; and its picture is enlarged to the
#   full screen, or to a window made larger (local/dosbox-x-stretch.patch:
#   without OpenGL it stayed small in the middle; mynos-7wqy.63)
#   devel/cmake: on MyNOS it says Linux, as Python does (mynos-7wqy.53):
#   its modules, and programs' CMakeLists.txt, ask for that name, while the
#   compiler has __linux__ (mynos-7wqy.51)
#   emulators/vice: a ROM image not found says how to have it (the package
#   has none: vice-roms, README.roms), and the log's folder is made before the log is
#   opened (mynos-6m7x.3)
# pkgsrc applies a package's local patches with patch -p0 in its source
# folder; the ports' are -p1 (a/, b/).
# Usage: localpatches.sh OUTDIR    (in mk.conf: LOCALPATCHES=OUTDIR)
set -eu
out=$1; src=$(cd "$(dirname "$0")/../.." && pwd)
d=$out/devel/SDL3; rm -rf "$d"; mkdir -p "$d"
for p in "$src"/ports/sdl3/patches/*.patch; do
  sed 's|^--- a/|--- |; s|^+++ b/|+++ |' "$p" > "$d/patch-$(basename "$p" .patch)"
done
new() {  # FILE (from ports/sdl3), its place in SDL's tree
  n=$(wc -l < "$1")
  { printf -- '--- %s.orig\n+++ %s\n@@ -0,0 +1,%s @@\n' "$2" "$2" "$n"; sed 's/^/+/' "$1"; } >> "$d/patch-mynos-drivers-files"
}
new "$src/ports/sdl3/SDL_mynosvideo.c" src/video/mynos/SDL_mynosvideo.c
new "$src/ports/sdl3/SDL_mynosaudio.c" src/audio/mynos/SDL_mynosaudio.c
ls "$d"
d=$out/converters/fribidi; rm -rf "$d"; mkdir -p "$d"
printf -- '--- bin/Makefile.in.orig\n+++ bin/Makefile.in\n@@ -843 +843 @@\n-@CROSS_COMPILING_TRUE@\t@if test -f $(srcdir)/$@; then \\\n+@CROSS_COMPILING_TRUE@\t@if test -f $(srcdir)/$@ && ! test $(srcdir)/$@ -ef $@; then \\\n' > "$d/patch-mynos-man"
ls "$d"
d=$out/emulators/dosbox-x; rm -rf "$d"; mkdir -p "$d"
cat > "$d/patch-mynos-musl" <<'PATCH'
--- src/libs/porttalk/porttalk.cpp.orig
+++ src/libs/porttalk/porttalk.cpp
@@ -239,7 +239,7 @@
 #ifdef LINUX
 # if defined(__i386__) || defined(__amd64__) || defined(__x86_64__)
 // This Linux ioperm only works up to port 0x3FF
-#include <sys/perm.h>
+#include <sys/io.h>	/* musl: ioperm is here */
 // For musl-libc based toolchain, use <sys/io.h> instead of <sys/perm.h>
 //#include <sys/io.h>
 
--- src/hardware/adlib.cpp.orig
+++ src/hardware/adlib.cpp
@@ -1327,7 +1327,7 @@
 std::string getoplmode() {
 #if !defined(__FreeBSD__)
 	// Todo: is this needed at all? opmode cannot be null...
-	if (Adlib::Module::oplmode == NULL || Adlib::Module::oplmode == OPL_none) return "None";
+	if (Adlib::Module::oplmode == 0 || Adlib::Module::oplmode == OPL_none) return "None";
 #else
 	if (Adlib::Module::oplmode == 0 || Adlib::Module::oplmode == OPL_none) return "None";
 #endif
--- src/gui/sdl_gui.cpp.orig
+++ src/gui/sdl_gui.cpp
@@ -3575,7 +3575,7 @@
         PIC_AddEvent(RunCfgTool, 100);
     } else
 #endif
-    RunCfgTool(NULL);
+    RunCfgTool(0);
 }
 
 void GUI_Run(bool pressed) {
@@ -3590,5 +3590,5 @@
         PIC_AddEvent(RunCfgTool, 100);
     } else
 #endif
-    RunCfgTool(NULL);
+    RunCfgTool(0);
 }
PATCH
cp "$src/ports/pkgsrc/local/dosbox-x-stretch.patch" "$d/patch-mynos-stretch"
cat > "$d/patch-mynos-fullscreen" <<'PATCH'
--- src/gui/sdlmain.cpp.orig
+++ src/gui/sdlmain.cpp
@@ -2623,7 +2623,7 @@
     if (!sdl.desktop.fullscreen) {/*is GOING fullscreen*/
         UpdateWindowDimensions();
 
-        if (screen_size_info.screen_dimensions_pixels.width != 0 && screen_size_info.screen_dimensions_pixels.height != 0) {
+        if (screen_size_info.screen_dimensions_pixels.width > 0 && screen_size_info.screen_dimensions_pixels.height > 0) {	/* (-1: not known) */
             if (sdl.desktop.full.width_auto)
                 sdl.desktop.full.width = (unsigned int)screen_size_info.screen_dimensions_pixels.width;
             if (sdl.desktop.full.height_auto)
@@ -3955,7 +3955,7 @@
     }
 
     /* TODO: Only if FULLSCREEN_DESKTOP */
-    if (screen_size_info.screen_dimensions_pixels.width != 0 && screen_size_info.screen_dimensions_pixels.height != 0) {
+    if (screen_size_info.screen_dimensions_pixels.width > 0 && screen_size_info.screen_dimensions_pixels.height > 0) {
         sdl.desktop.full.width = (uint16_t)screen_size_info.screen_dimensions_pixels.width;
         sdl.desktop.full.height = (uint16_t)screen_size_info.screen_dimensions_pixels.height;
     }
PATCH
ls "$d"
d=$out/devel/cmake; rm -rf "$d"; mkdir -p "$d"
cat > "$d/patch-mynos-name" <<'PATCH'
--- Source/cmSystemTools.cxx.orig
+++ Source/cmSystemTools.cxx
@@ -4273,6 +4273,9 @@
     if (bsdOsRegex.find(uts_name.sysname, match)) {
       systemName = "BSDOS";
     }
+    if (systemName == "MyNOS") {
+      systemName = "Linux";
+    }
 
     return systemName;
   }
PATCH
ls "$d"
d=$out/emulators/vice; rm -rf "$d"; mkdir -p "$d"
cat > "$d/patch-mynos-roms" <<'PATCH'
--- src/sysfile.c.orig
+++ src/sysfile.c
@@ -270,6 +270,11 @@
         local_name = NULL;
 
         if (fp == NULL) {
+            /* (MyNOS's package has no ROM images: README.roms) */
+            log_error(sysfile_log, "%s/%s: not found. The ROM images are not in this package: "
+                      "vice-roms fetches them; or put yours in ~/.local/share/vice/%s "
+                      "(/usr/local/share/doc/vice/README.roms).",
+                      subpath ? subpath : ".", name, subpath ? subpath : "");
             goto fail;
         }
     }
--- src/arch/shared/archdep_default_logfile.c.orig
+++ src/arch/shared/archdep_default_logfile.c
@@ -26,6 +26,7 @@
  */
 
 #include "vice.h"
+#include "archdep_mkdir.h"
 #include "archdep_user_state_path.h"
 #include "util.h"
 
@@ -38,5 +39,8 @@
  */
 char *archdep_default_logfile(void)
 {
+    /* (the log is opened before main makes this folder: the first start with
+       no terminal ended here) */
+    archdep_mkdir_recursive(archdep_user_state_path(), 0755);
     return util_join_paths(archdep_user_state_path(), "vice.log", NULL);
 }
PATCH
ls "$d"
