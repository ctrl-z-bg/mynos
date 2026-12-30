/*
 * mynos_egl.h: an EGL window on MyNOS (ports/mesa, doc/decisions/gpu.md).
 *
 * The window is the program's (or its toolkit's), made with display/1 as
 * any other; EGL is told where its pixels are and how to show them. With
 * eglGetDisplay(EGL_DEFAULT_DISPLAY) and a config with EGL_WINDOW_BIT:
 *
 *   struct mynos_egl_window win = { sizeof win, w, h, w * 4, pixels, show, me };
 *   s = eglCreateWindowSurface(d, config, MYNOS_EGL_WINDOW(&win), NULL);
 *
 * eglSwapBuffers copies the picture there, 0xAARRGGBB, the top row first,
 * and calls show. To resize, change the fields between two swaps, or in
 * show: the next frame has the new size. The structure lives as long as
 * the surface.
 */
#ifndef MYNOS_EGL_H
#define MYNOS_EGL_H
#include <stdint.h>

struct mynos_egl_window {
  unsigned int size;                    /* sizeof this: later fields, later */
  int width, height;
  int pitch;                            /* a row, in bytes */
  void * pixels;
  int (*show)(struct mynos_egl_window *);   /* 0, or -1: the window is gone (eglSwapBuffers fails) */
  void * user;                          /* the program's own */
};

#define MYNOS_EGL_WINDOW(w) ((EGLNativeWindowType)(uintptr_t)(w))

#endif
