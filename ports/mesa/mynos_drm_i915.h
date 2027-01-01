/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

/*
 * mynos_drm_i915.h: mynos_drm.c's part for Intel's graphics: the calls of
 * Linux's i915 that Mesa's crocus (Ivy Bridge) makes, over render/1
 * (gpud's intel_render.c). Included by mynos_drm.c.
 *
 * A buffer keeps the address it was made with. i915 moves buffers, and a
 * batch comes with the places where their addresses are written
 * (relocations), each with the address Mesa took for it: what differs is
 * written here, once, and Mesa told; from then on nothing does.
 *
 * Mesa maps no buffer through the aperture on this GPU (its tiled ones it
 * copies itself): MMAP_GTT is refused. It makes its calls with ioctl, not
 * libdrm's drmIoctl: the linker's --wrap=ioctl brings them here.
 */
#include "drm-uapi/i915_drm.h"

#define CONTEXTS 16                           /* (gpud's, for a session) */
static struct { int used, fresh, engine; long long lost; } ctx_[CONTEXTS + 1];     /* (from 1: Mesa takes 0 for none) */

/* the calls that wait, without lk: done, 0 or -1; else 1 */
static int i915_waits(unsigned long q, void * arg)
{
  long long now, until, ns;
  int r;
  if (q == DRM_IOCTL_I915_GEM_WAIT) {
    struct drm_i915_gem_wait * w = arg;
    if (w->bo_handle >= BUFFERS || !buf[w->bo_handle].size) return fail(ENOENT);
    now = now_ns();
    ns = w->timeout_ns;                       /* (less than 0: for ever) */
    until = ns < 0 || ns > INT64_MAX - now ? INT64_MAX : now + ns;
    r = wait_until(buf[w->bo_handle].fence, until);
    if (ns > 0) { ns -= now_ns() - now; w->timeout_ns = ns > 0 ? ns : 0; }
    return r < 0 ? fail(-r) : 0;
  }
  if (q == DRM_IOCTL_I915_GEM_SET_DOMAIN) {   /* (the processor is to use it: what the GPU does with it, first) */
    struct drm_i915_gem_set_domain * d = arg;
    if (d->handle >= BUFFERS || !buf[d->handle].size) return fail(ENOENT);
    r = wait_until(buf[d->handle].fence, INT64_MAX);
    return r < 0 ? fail(-r) : 0;
  }
  switch (q) {
  case DRM_IOCTL_SYNCOBJ_CREATE: {
    struct drm_syncobj_create * s = arg;
    r = drmSyncobjCreate(-1, s->flags, &s->handle);
    return r < 0 ? fail(-r) : 0;
  }
  case DRM_IOCTL_SYNCOBJ_DESTROY: return drmSyncobjDestroy(-1, ((struct drm_syncobj_destroy *)arg)->handle);
  case DRM_IOCTL_SYNCOBJ_WAIT: {
    struct drm_syncobj_wait * s = arg;
    r = drmSyncobjWait(-1, (uint32_t *)(uintptr_t)s->handles, s->count_handles, s->timeout_nsec, s->flags, &s->first_signaled);
    return r < 0 ? fail(-r) : 0;
  }
  case DRM_IOCTL_SYNCOBJ_HANDLE_TO_FD: {
    struct drm_syncobj_handle * s = arg;
    if (!(s->flags & DRM_SYNCOBJ_HANDLE_TO_FD_FLAGS_EXPORT_SYNC_FILE)) return fail(EINVAL);
    r = drmSyncobjExportSyncFile(-1, s->handle, &s->fd);
    return r < 0 ? fail(-r) : 0;
  }
  case DRM_IOCTL_SYNCOBJ_FD_TO_HANDLE: {      /* (into a sync made before, or a new one) */
    struct drm_syncobj_handle * s = arg;
    if (!(s->flags & DRM_SYNCOBJ_FD_TO_HANDLE_FLAGS_IMPORT_SYNC_FILE) && (r = drmSyncobjCreate(-1, 0, &s->handle)) < 0) return fail(-r);
    r = drmSyncobjImportSyncFile(-1, s->handle, s->fd);
    return r < 0 ? fail(-r) : 0;
  }
  }
  return 1;
}

/* (lk held) a context's first batch: is it for computations? (what its
   first PIPELINE_SELECT chooses: gpud divides the L3 cache by it) */
static int computes(uint32_t h, uint32_t from, uint32_t bytes)
{
  const unsigned char * at = buffer_at(h);
  uint32_t i, v;
  if (at == MAP_FAILED) return 0;
  for (i = 0; i < 512 && i + 4 <= bytes && from + i + 4 <= buf[h].size; i += 4) {
    memcpy(&v, at + from + i, 4);
    if (v >> 16 == 0x6904) return (v & 3) == 2;
  }
  return 0;
}

static int i915_execute(struct drm_i915_gem_execbuffer2 * e)
{
  struct drm_i915_gem_exec_object2 * o = (void *)(uintptr_t)e->buffers_ptr;
  struct drm_i915_gem_exec_fence * fences = (void *)(uintptr_t)e->cliprects_ptr;
  uint32_t n = e->buffer_count, i, k, c = (uint32_t)e->rsvd1, first = e->flags & I915_EXEC_BATCH_FIRST ? 0 : n - 1;
  int moved = !(e->flags & I915_EXEC_NO_RELOC);
  unsigned int w[3];
  long long f;
  if (!n || c > CONTEXTS || (c && !ctx_[c].used)) return fail(ENOENT);
  if ((e->flags & I915_EXEC_RING_MASK) > I915_EXEC_RENDER || e->flags & (I915_EXEC_FENCE_IN | I915_EXEC_FENCE_OUT)) return fail(EINVAL);
  if (!c) return fail(EINVAL);                /* (Mesa's always has one of its own) */
  if (ctx_[c].lost != page[1]) return fail(EIO);              /* (its state may be gone: Mesa makes another) */
  for (i = 0; i < n; i++) {
    if (o[i].handle >= BUFFERS || !buf[o[i].handle].size) return fail(ENOENT);
    if (o[i].offset != (uint64_t)buf[o[i].handle].gpu) moved = 1;
  }
  if (moved)
    for (i = 0; i < n; i++) {
      struct drm_i915_gem_relocation_entry * r = (void *)(uintptr_t)o[i].relocs_ptr;
      unsigned char * at = NULL;
      for (k = 0; k < o[i].relocation_count; k++) {
        uint32_t t = r[k].target_handle, v;
        if (e->flags & I915_EXEC_HANDLE_LUT) { if (t >= n) return fail(EINVAL); t = o[t].handle; }
        if (t >= BUFFERS || !buf[t].size || r[k].offset + 4 > buf[o[i].handle].size) return fail(EINVAL);
        if (r[k].presumed_offset == (uint64_t)buf[t].gpu) continue;
        if (!at && (at = buffer_at(o[i].handle)) == MAP_FAILED) return fail(EFAULT);
        v = (uint32_t)buf[t].gpu + r[k].delta;
        memcpy(at + r[k].offset, &v, 4);
        r[k].presumed_offset = (uint64_t)buf[t].gpu;
      }
    }
  __sync_synchronize();
  w[0] = (unsigned int)buf[o[first].handle].gpu + e->batch_start_offset;
  w[1] = c - 1;
  w[2] = (unsigned int)ctx_[c].fresh;
  if (ctx_[c].fresh) ctx_[c].engine = computes(o[first].handle, e->batch_start_offset, e->batch_len);
  if (submit(ctx_[c].engine, w, 3, &f) < 0) return fail(EIO);
  ctx_[c].fresh = 0;
  for (i = 0; i < n; i++) { buf[o[i].handle].fence = f; o[i].offset = (uint64_t)buf[o[i].handle].gpu; }
  if (e->flags & I915_EXEC_FENCE_ARRAY)       /* (one queue: what it waits for is done before it) */
    for (i = 0; i < e->num_cliprects; i++) if (fences[i].flags & I915_EXEC_FENCE_SIGNAL) signals(fences[i].handle, f);
  return 0;
}

static int i915_param(int p, int * v)
{
  switch (p) {
  case I915_PARAM_CHIPSET_ID: *v = (int)identity[0]; return 0;
  case I915_PARAM_REVISION: *v = (int)identity[1]; return 0;
  case I915_PARAM_HAS_LLC: case I915_PARAM_HAS_EXEC_NO_RELOC: case I915_PARAM_HAS_EXEC_HANDLE_LUT:
  case I915_PARAM_HAS_EXEC_BATCH_FIRST: case I915_PARAM_HAS_EXEC_FENCE_ARRAY: case I915_PARAM_HAS_WAIT_TIMEOUT: *v = 1; return 0;
  case I915_PARAM_MMAP_GTT_VERSION: *v = 1; return 0;         /* (no MMAP_OFFSET: MMAP) */
  }
  return fail(EINVAL);
}

/* (lk held) */
static int i915_request(unsigned long q, void * arg)
{
  uint32_t c;
  switch (q) {
  case DRM_IOCTL_I915_GETPARAM: { struct drm_i915_getparam * p = arg; return i915_param(p->param, p->value); }
  case DRM_IOCTL_I915_GEM_GET_APERTURE: {
    struct drm_i915_gem_get_aperture * a = arg;
    a->aper_size = a->aper_available_size = 256u << 20;       /* (a session's memory in gpud) */
    return 0;
  }
  case DRM_IOCTL_I915_GEM_CREATE: {
    struct drm_i915_gem_create * g = arg;
    struct drm_v3d_create_bo b = { .size = (uint32_t)((g->size + 4095) & ~4095ull) };
    if (!g->size || g->size > 64u << 20) return fail(ENOMEM); /* (render/1's most; larger than a size can say, too) */
    if (request(DRM_IOCTL_V3D_CREATE_BO, &b) < 0) return -1;
    g->size = b.size; g->handle = b.handle;
    return 0;
  }
  case DRM_IOCTL_GEM_CLOSE: return request(q, arg);
  case DRM_IOCTL_I915_GEM_MMAP: {
    struct drm_i915_gem_mmap * m = arg;
    unsigned char * at;
    if (m->handle >= BUFFERS || !buf[m->handle].size) return fail(ENOENT);
    if (m->offset + m->size > buf[m->handle].size) return fail(EINVAL);
    if ((at = buffer_at(m->handle)) == MAP_FAILED) return fail(ENOMEM);
    m->addr_ptr = (uintptr_t)(at + m->offset);
    return 0;
  }
  case DRM_IOCTL_I915_GEM_BUSY: {
    struct drm_i915_gem_busy * b = arg;
    if (b->handle >= BUFFERS || !buf[b->handle].size) return fail(ENOENT);
    b->busy = !done(buf[b->handle].fence);
    return 0;
  }
  case DRM_IOCTL_I915_GEM_MADVISE: ((struct drm_i915_gem_madvise *)arg)->retained = 1; return 0;
  case DRM_IOCTL_I915_GEM_SET_CACHING: return 0;              /* (all are cached, seen by both) */
  case DRM_IOCTL_I915_GEM_SET_TILING:
    ((struct drm_i915_gem_set_tiling *)arg)->swizzle_mode = identity[2] ? I915_BIT_6_SWIZZLE_9_10 : I915_BIT_6_SWIZZLE_NONE;
    return 0;
  case DRM_IOCTL_I915_GEM_GET_TILING: {       /* (asked only of a buffer just made X, how it swizzles) */
    struct drm_i915_gem_get_tiling * t = arg;
    t->tiling_mode = I915_TILING_X;
    t->swizzle_mode = t->phys_swizzle_mode = identity[2] ? I915_BIT_6_SWIZZLE_9_10 : I915_BIT_6_SWIZZLE_NONE;
    return 0;
  }
  case DRM_IOCTL_I915_GEM_CONTEXT_CREATE:
    for (c = 1; c <= CONTEXTS && ctx_[c].used; c++) ;
    if (c > CONTEXTS) return fail(ENOSPC);
    ctx_[c].used = ctx_[c].fresh = 1; ctx_[c].lost = page[1];
    ((struct drm_i915_gem_context_create *)arg)->ctx_id = c;
    return 0;
  case DRM_IOCTL_I915_GEM_CONTEXT_DESTROY:
    c = ((struct drm_i915_gem_context_destroy *)arg)->ctx_id;
    if (!c || c > CONTEXTS || !ctx_[c].used) return fail(ENOENT);
    ctx_[c].used = 0;
    return 0;
  case DRM_IOCTL_I915_GEM_CONTEXT_GETPARAM: {
    struct drm_i915_gem_context_param * p = arg;
    if (p->param == I915_CONTEXT_PARAM_GTT_SIZE) { p->value = 1ull << 30; return 0; }
    if (p->param == I915_CONTEXT_PARAM_PRIORITY) { p->value = 0; return 0; }
    return fail(EINVAL);
  }
  case DRM_IOCTL_I915_GEM_CONTEXT_SETPARAM: return 0;         /* (priorities: one queue; not recovered: as here) */
  case DRM_IOCTL_I915_GET_RESET_STATS: {
    struct drm_i915_reset_stats * s = arg;
    c = s->ctx_id;
    s->batch_active = c && c <= CONTEXTS && ctx_[c].lost != page[1];
    s->batch_pending = 0;
    s->reset_count = (uint32_t)page[1];
    return 0;
  }
  case DRM_IOCTL_I915_GEM_EXECBUFFER2: return i915_execute(arg);
  }
  return fail(EINVAL);
}
