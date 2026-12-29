/*
  MyNOS
  Copyright (C) 2026
  Alessandro Tommasi <alessandro.tommasi@gmail.com>

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* displayd's video layers, whatever the display controller (mynos-0fhx):
   layers under the screen, each a YUV 4:2:0 picture the controller
   scales and turns into colours, seen where the screen's pixels have
   alpha 0 (the holes displayd leaves). A backend per controller gives
   them: the Pi 5's HVS (hvs6.c), and to come the Pi 4's (hvs5), Intel's
   planes (igfx), NVIDIA's overlay. The backend whose init succeeded
   says so with vl_use; until then (and elsewhere) vl_ready is 0 and
   displayd does as without layers. */

#ifndef VLAYER_H
#define VLAYER_H

#define VL_LAYERS 2                   /* layers under the screen */

/* a picture in memory the controller reads (mynos_dmaAlloc's physical
   addresses): YUV 4:2:0 in three planes, its rows pitch[] bytes apart */
struct vl_picture {
  unsigned long plane[3];
  int pitch[3];
  int width, height;
  int colours;                         /* 0 BT.601, 1 BT.709, 2 BT.2020; + 3: full range */
};

/* how a backend's controller reads a picture: three planes (the Pi's
   HVS), NV12, Y then Cb and Cr interleaved (Gemini Lake's planes), or
   YUYV, 4:2:2 packed in one plane, two bytes a pixel (Ivy Bridge's
   sprite: pitch[0] its rows' bytes) */
#define VL_I420 0
#define VL_NV12 1
#define VL_YUYV 2

/* a window shown by the controller (mynos-6acg): its pixels (displayd's
   copy, 32-bit 0x..RRGGBB, the alpha byte ignored: opaque) at phys,
   rows pitch bytes apart, w x h at (x, y) on the screen; phys 0: a window
   displayd composes itself, listed only for its video's place; video:
   its video layer's index, or -1 */
struct vl_window {
  unsigned long phys;
  int pitch, w, h, x, y;
  int video;
  int opaque;                          /* its pixels' alpha byte ignored (a program's own pixels) */
  int alpha;                           /* its opacity as a whole, 0 to 255 (mynos-fvpy) */
  /* its picture's size in memory when scaled to w x h (0: not scaled),
     and how: 0 the nearest pixel, 1 smooth (mynos-irm1's scaled layers) */
  int sw, sh, filter;
  /* its kernels, across and down (display/1's layer_kernel, mynos-zkyj):
     16 weights in 1/256ths, the kernel's values at 0, 1/8 .. 15/8 of a
     source pixel from its centre (0 from 2 on; their sum need not be
     256), in place of filter's; NULL: filter's. Given only to a backend
     with kernels set */
  const int * kern[2];
};

/* a backend's operations (see hvs6.h for their meaning) */
struct vl_ops {
  const char * name;
  int layout;                          /* VL_I420 or VL_NV12: plane[2] unused in NV12 */
  /* (layer and commit NULL: no video layers, windows lifted only:
     Skylake's class, mynos-7aji) */
  void (*layer)(int i, const struct vl_picture * p, int sx, int sy, int sw, int sh,
                int dx, int dy, int dw, int dh);
  void (*commit)(void);
  void (*release)(void);
  /* the screen as composed, layers included, into memory (32-bit, rows
     pitch bytes apart): 0, or -1; NULL: the controller cannot */
  int (*capture)(unsigned long phys, int pitch);
  /* a hole's pixel in the screen: 0, transparent (the layer under the
     screen shows: the screen's alpha is read); else the key colour,
     0xFFRRGGBB, where a layer over the screen shows (Ivy Bridge's sprite,
     a destination key): no other pixel of the screen may have it */
  unsigned int hole;
  /* the windows, bottom to top, as elements under the screen (each its
     window's video layer just above it): 0, or -1 (refused: too many,
     no room in the controller; displayd composes them itself); NULL: the
     controller has no window elements (mynos-6acg) */
  int (*windows)(const struct vl_window * ws, int n);
  /* the commits asked so far (*asked), and the latest one whose list
     the controller shows now (memory a list before it read is no longer
     read): its number; NULL: not known (mynos-vpe1) */
  unsigned int (*shown)(unsigned int * asked);
  /* the topmost windows over the screen, on planes of their own (a
     controller whose screen is its lowest plane, few planes above it:
     Intel's): ws bottom to top, n of them (their alpha per pixel,
     straight; their alpha as a whole too); how many of them it shows,
     the topmost ones (0: none, n 0 to stop; -1: never, off or failed:
     not asked again); NULL: none (mynos-pw9k) */
  int (*lift)(const struct vl_window * ws, int n);
  /* 1: those planes show no alpha (Ivy Bridge's sprite): a window lifted
     is its frame and content only, opaque (its shadow on the screen),
     and one less than opaque is not lifted */
  int lift_opaque;
  /* 1: windows() scales with a vl_window's kernels (kern); 0: a window
     with a layer that has one is composed by displayd (mynos-zkyj) */
  int kernels;
  /* with kernels: 1 if it scales with that kernel (16 weights, as
     vl_window's kern), 0 if not (its range: displayd scales that layer);
     NULL: all of them (mynos-3ihu) */
  int (*kernel_ok)(const int * k);
  /* 1: it applies a kernel normalised (each output pixel's taps weighted
     by their sum: the Pis' HVS); kernel_ok then says only whether it can
     take that shape: displayd keeps what the sums change (an overlay, a
     brightened view: mynos-zkyj) */
  int kernels_normalise;
  /* how many planes lift may take now (0: none; NULL: as many as asked):
     displayd keeps a window's parts together within it (mynos-tpsh) */
  int (*lift_room)(void);
  /* the planes on the buffers lift gave them last: waited for (a frame
     at most), before displayd draws into the ones they left (lifted
     windows in two buffers: mynos-tpsh); NULL: none to wait for */
  void (*lift_wait)(void);
  /* 1: no plane under the screen: the backend draws the layers into the
     screen itself (a GPU: gpuc.c), keyed on back's holes (HOLE: what is
     drawn over the video stays); displayd's copy into the screen leaves
     the layers' rectangles (rects) to it, and present draws their part of
     each rectangle copied (mynos-rawl.1) */
  int into_screen;
  void (*present)(int x0, int y0, int x1, int y1);
  int (*rects)(int (*r)[4], int max);
};

/* the backend now in use (its init succeeded), or NULL: none */
void vl_use(const struct vl_ops * ops);

/* no controller, for the tests (/etc/drivers/testlayers): the layers show nothing,
   and their holes are a colour, 0xFF00FE, that a picture of the screen has */
void vl_test(void);

/* 1 if the backend in use scales with kernels (vl_ops's kernels) */
int vl_kernels(void);

/* 1 if the backend in use scales with that kernel (vl_ops's kernel_ok) */
int vl_kernel_ok(const int * k);

/* 1 if the backend in use normalises kernels (vl_ops's kernels_normalise) */
int vl_kernels_normalise(void);

/* 1 if video layers may be used now (a backend with layer()) */
int vl_ready(void);

/* 1 if a backend is in use (video layers, or windows lifted only) */
int vl_in_use(void);

/* the backend's name (NULL: none) */
const char * vl_name(void);

/* the backend's layout (VL_I420 without one) */
int vl_layout(void);

/* layer [i] (0: the lowest): the picture's rectangle (sx, sy, sw, sh) at
   (dx, dy) as dw x dh on the screen; NULL: off. Shown at vl_commit, from
   the next frame. */
void vl_layer(int i, const struct vl_picture * p, int sx, int sy, int sw, int sh,
              int dx, int dy, int dw, int dh);
void vl_commit(void);

/* the layers gone, the controller as its firmware left it; vl_ready 0
   until a backend's init again */
void vl_release(void);

/* the screen as the controller composes it, layers included, into
   memory at phys: 0, or -1 (none: no backend, or it cannot) */
int vl_capture(unsigned long phys, int pitch);

/* the screen's pixel for a hole (vl_ops.hole): 0 without a backend */
unsigned int vl_hole(void);

/* the windows as elements (vl_ops.windows), shown at vl_commit: 0, or -1
   (none: no backend, it has none, or it refused) */
int vl_windows(const struct vl_window * ws, int n);
int vl_has_windows(void);

/* 1 if the controller lifts windows over the screen (vl_lift) */
int vl_has_lift(void);

/* 1 if the lifted windows' planes show no alpha */
int vl_lift_opaque(void);

/* how many planes vl_lift may take now (vl_ops's lift_room; 3 if not said) */
int vl_lift_room(void);

/* the planes on the buffers given last (vl_ops's lift_wait) */
void vl_lift_wait(void);

/* the topmost of ws (bottom to top) on planes of their own: how many */
int vl_lift(const struct vl_window * ws, int n);

/* 1 if the controller says which commit it shows (vl_shown) */
int vl_has_shown(void);

/* the latest commit the controller shows, *asked those asked so far */
unsigned int vl_shown(unsigned int * asked);

/* whether the controller in use has a writeback (vl_capture) */
int vl_has_capture(void);

/* the backend draws the layers into the screen (vl_ops.into_screen): 1;
   their rectangles on the screen (x0, y0, x1, y1), how many; their part
   of a rectangle just copied into the screen drawn */
int vl_into_screen(void);
int vl_rects(int (*r)[4], int max);
void vl_present(int x0, int y0, int x1, int y1);

#endif
