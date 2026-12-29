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
#   in sys/io.h, not glibc's sys/perm.h
#   devel/cmake: on MyNOS it says Linux, as Python does (mynos-7wqy.53):
#   its modules, and programs' CMakeLists.txt, ask for that name, while the
#   compiler has __linux__ (mynos-7wqy.51)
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
