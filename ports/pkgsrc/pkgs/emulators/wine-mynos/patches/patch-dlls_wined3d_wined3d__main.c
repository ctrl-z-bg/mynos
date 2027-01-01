$NetBSD$

MyNOS: wined3d's command thread (CSMT) off unless asked for (the registry's
Direct3D\csmt): its handoffs with the program's thread (spins, yields,
events) cost MyNOS about a second a frame: Direct3D 9 drew 0-1 frames/s
with it, 42-43 without; a DirectDraw game stayed on its first screen
(mynos-rawl.17; the scheduling's side is its own bead).

--- dlls/wined3d/wined3d_main.c.orig
+++ dlls/wined3d/wined3d_main.c
@@ -115,7 +115,11 @@
  * where appropriate. */
 struct wined3d_settings wined3d_settings =
 {
+#ifdef WINE_MYNOS
+    .cs_multithreaded = 0,
+#else
     .cs_multithreaded = WINED3D_CSMT_ENABLE,
+#endif
     .max_gl_version = MAKEDWORD_VERSION(4, 4),
     .pci_vendor_id = PCI_VENDOR_NONE,
     .pci_device_id = PCI_DEVICE_NONE,
