/*
  MyNOS
  Copyright (C) 2026
  Alessandro Tommasi <alessandro.tommasi@gmail.com>

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* displayd's video layers: the backend in use (vlayer.h) */

#include <stddef.h>
#include "vlayer.h"

static const struct vl_ops * in_use;

void vl_use(const struct vl_ops * ops) { in_use = ops; }

static void test_layer(int i, const struct vl_picture * p, int sx, int sy, int sw, int sh,
                       int dx, int dy, int dw, int dh)
{
  (void)i; (void)p; (void)sx; (void)sy; (void)sw; (void)sh; (void)dx; (void)dy; (void)dw; (void)dh;
}
static const struct vl_ops test_ops = { .name = "none (a test's)", .layout = VL_I420, .layer = test_layer, .hole = 0xFFFF00FEu };
void vl_test(void) { if (!in_use) in_use = &test_ops; }

/* (video layers: a backend with layer(); one may only lift windows,
   mynos-7aji) */
int vl_ready(void) { return in_use != NULL && in_use->layer != NULL; }

int vl_in_use(void) { return in_use != NULL; }

const char * vl_name(void) { return in_use ? in_use->name : NULL; }

int vl_kernels(void) { return in_use && in_use->kernels; }

int vl_kernels_normalise(void) { return in_use && in_use->kernels && in_use->kernels_normalise; }

int vl_kernel_ok(const int * k)
{
  return in_use && in_use->kernels && (!in_use->kernel_ok || in_use->kernel_ok(k));
}

int vl_layout(void) { return in_use ? in_use->layout : VL_I420; }

void vl_layer(int i, const struct vl_picture * p, int sx, int sy, int sw, int sh,
              int dx, int dy, int dw, int dh)
{
  if (in_use && in_use->layer && i >= 0 && i < VL_LAYERS) in_use->layer(i, p, sx, sy, sw, sh, dx, dy, dw, dh);
}

void vl_commit(void) { if (in_use && in_use->commit) in_use->commit(); }

int vl_has_capture(void) { return in_use && in_use->capture; }

int vl_into_screen(void) { return in_use && in_use->into_screen; }

int vl_rects(int (*r)[4], int max) { return in_use && in_use->into_screen && in_use->rects ? in_use->rects(r, max) : 0; }

void vl_present(int x0, int y0, int x1, int y1) { if (in_use && in_use->present) in_use->present(x0, y0, x1, y1); }

unsigned int vl_hole(void) { return in_use ? in_use->hole : 0; }

int vl_has_windows(void) { return in_use && in_use->windows; }

int vl_has_shown(void) { return in_use && in_use->shown; }

int vl_has_lift(void) { return in_use && in_use->lift; }

int vl_lift_opaque(void) { return in_use && in_use->lift_opaque; }

void vl_lift_wait(void) { if (in_use && in_use->lift_wait) in_use->lift_wait(); }

int vl_lift_room(void)
{
  if (!in_use || !in_use->lift) return 0;
  return in_use->lift_room ? in_use->lift_room() : 3;
}

int vl_lift(const struct vl_window * ws, int n)
{
  return in_use && in_use->lift ? in_use->lift(ws, n) : 0;
}

unsigned int vl_shown(unsigned int * asked)
{
  if (in_use && in_use->shown) return in_use->shown(asked);
  *asked = 0;
  return 0;
}

int vl_windows(const struct vl_window * ws, int n)
{
  return in_use && in_use->windows ? in_use->windows(ws, n) : -1;
}

int vl_capture(unsigned long phys, int pitch)
{
  return in_use && in_use->capture ? in_use->capture(phys, pitch) : -1;
}

void vl_release(void)
{
  const struct vl_ops * o = in_use;
  in_use = NULL;
  if (o) o->release();
}
