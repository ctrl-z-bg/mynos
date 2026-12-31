/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/


/*
 * intel-avc-pc: services/gpud/intel_avc.c on a Linux PC whose Intel GPU
 * has the same media engine (Gen9: Skylake to Coffee Lake and Gemini
 * Lake): the batches it writes given to the kernel's i915 as they are,
 * the pictures written in display order, to be compared with FFmpeg's
 * (intel-avc-pc.sh). No part of MyNOS.
 *
 *   intel-avc-pc /dev/dri/renderD128 FILE.264 > pictures (NV12)
 */

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <drm/i915_drm.h>
#include "../../services/gpud/intel_avc.h"

static int fd;
static uint64_t next = 0x10000000;
struct bo { uint32_t handle; struct avc_mem * m; uint64_t gpu; };
static struct bo * bos[64];
static double gpu_ms;

static int xioctl(unsigned long rq, void * a) { int r; do r = ioctl(fd, rq, a); while (r < 0 && (errno == EINTR || errno == EAGAIN)); return r; }

static int gem_alloc(void * c, size_t bytes, const char * who, struct avc_mem * m)
{
  struct drm_i915_gem_create cr = { .size = bytes };
  struct drm_i915_gem_mmap_offset mo = { .flags = I915_MMAP_OFFSET_WB };
  struct bo * b = calloc(1, sizeof *b);
  int i;
  (void)c;
  if (xioctl(DRM_IOCTL_I915_GEM_CREATE, &cr) < 0) { perror(who); return -1; }
  mo.handle = b->handle = cr.handle;
  if (xioctl(DRM_IOCTL_I915_GEM_MMAP_OFFSET, &mo) < 0) { perror("mmap offset"); return -1; }
  m->cpu = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)mo.offset);
  if (m->cpu == MAP_FAILED) { perror("mmap"); return -1; }
  m->size = bytes;
  m->gpu = b->gpu = next;
  next += (bytes + 0x1FFFF) & ~0xFFFFull;
  if (next > 0xF0000000ull) next = 0x10000000;           /* (freed ones' addresses again) */
  m->of = b;
  for (i = 0; i < 64; i++) if (!bos[i]) { bos[i] = b; b->m = m; return 0; }
  return -1;
}

static void gem_free(void * c, struct avc_mem * m)
{
  struct bo * b = m->of;
  struct drm_gem_close cl = { .handle = b->handle };
  int i;
  (void)c;
  munmap(m->cpu, m->size);
  xioctl(DRM_IOCTL_GEM_CLOSE, &cl);
  for (i = 0; i < 64; i++) if (bos[i] == b) bos[i] = NULL;
  free(b);
}

static int gem_run(void * c, const struct avc_mem * batch, size_t bytes, const struct avc_mem * bits, size_t bb)
{
  struct drm_i915_gem_exec_object2 o[64];
  struct drm_i915_gem_execbuffer2 e;
  struct drm_i915_gem_wait w;
  struct bo * last = batch->of;
  struct timespec a, z;
  int i, n = 0;
  (void)c; (void)bits; (void)bb;
  memset(o, 0, sizeof o);
  for (i = 0; i <= 64; i++) {
    struct bo * b = i < 64 ? bos[i] : last;
    if (!b || (i < 64 && b == last)) continue;
    o[n].handle = b->handle;
    o[n].offset = b->gpu;
    o[n++].flags = EXEC_OBJECT_PINNED | (b == last ? 0 : EXEC_OBJECT_WRITE);   /* (a batch is only read) */
  }
  memset(&e, 0, sizeof e);
  e.buffers_ptr = (uintptr_t)o;
  e.buffer_count = (uint32_t)n;
  e.batch_len = (uint32_t)((bytes + 7) & ~7ull);
  e.flags = I915_EXEC_BSD | I915_EXEC_NO_RELOC;
  clock_gettime(CLOCK_MONOTONIC, &a);
  if (xioctl(DRM_IOCTL_I915_GEM_EXECBUFFER2, &e) < 0) { perror("execbuffer2"); return -1; }
  memset(&w, 0, sizeof w);
  w.bo_handle = last->handle;
  w.timeout_ns = 500000000;
  if (xioctl(DRM_IOCTL_I915_GEM_WAIT, &w) < 0) { fprintf(stderr, "HUNG: %s\n", strerror(errno)); exit(3); }
  clock_gettime(CLOCK_MONOTONIC, &z);
  gpu_ms += (double)(z.tv_sec - a.tv_sec) * 1e3 + (double)(z.tv_nsec - a.tv_nsec) / 1e6;
  {
    struct drm_i915_reset_stats rs = { 0 };
    if (xioctl(DRM_IOCTL_I915_GET_RESET_STATS, &rs) == 0 && (rs.batch_active || rs.batch_pending)) { fprintf(stderr, "HUNG: reset by the kernel\n"); exit(3); }
  }
  return 0;
}

/* pictures held for their order: 17 at most (no stream may need more),
   the first in order out; all of them before an IDR, or an mmco5 */
struct held { int poc; size_t n; unsigned char * d; };
#define HELD 17
static struct held held[HELD];
static int nheld;
static void put_first(void)
{
  int i, k = 0;
  for (i = 1; i < nheld; i++) if (held[i].poc < held[k].poc) k = i;
  fwrite(held[k].d, 1, held[k].n, stdout);
  free(held[k].d);
  held[k] = held[--nheld];
}
static void put(void) { while (nheld) put_first(); }

static int starts(const uint8_t * nal, size_t n)           /* an access unit's first unit? (a new slice 0, or what precedes one) */
{
  int t = nal[0] & 31;
  return t == 9 || t == 7 || t == 8 || t == 6 || (n > 1 && (t == 1 || t == 5) && (nal[1] & 0x80));
}

int main(int argc, char ** argv)
{
  static struct avc_dec d;
  static struct h264_picture pic;
  uint8_t * f;
  size_t n, at = 0, st, len, from = 0;
  int vcl = 0, pictures = 0, k, more;
  FILE * in;
  if (argc < 3 || (fd = open(argv[1], O_RDWR | O_CLOEXEC)) < 0 || !(in = fopen(argv[2], "rb"))) { perror("open"); return 2; }
  fseek(in, 0, SEEK_END); n = (size_t)ftell(in); rewind(in);
  f = malloc(n + 1);
  if (fread(f, 1, n, in) != n) return 2;
  h264_parser_init(&d.p);
  d.gen = 9; d.mocs = 2;
  d.alloc = gem_alloc; d.release = gem_free; d.run = gem_run;
  do {
    more = h264_next_nal(f, n, &at, &st, &len);
    if (!more || (vcl && len && starts(f + st, len))) {
      size_t to = more ? st - 3 : n;
      k = avc_decode(&d, f + from, to - from, &pic);
      if (k == -2) { fprintf(stderr, "picture %d: %s\n", pictures, d.error); put(); return 1; }
      if (k >= 0) {
        int cx = pic.sps->crop_x & ~1, cy = pic.sps->crop_y & ~1, w = pic.sps->crop_w & ~1, h = pic.sps->crop_h & ~1;
        struct held * o;
        if (pic.idr || pic.mmco5) put();
        if (nheld == HELD) put_first();
        o = &held[nheld++];
        o->poc = pic.mmco5 ? -0x7FFFFFFF : pic.poc;
        o->n = (size_t)w * (size_t)h * 3 / 2;
        o->d = malloc(o->n);
        avc_copy_out(&d, k, cx, cy, w, h, o->d, o->d + (size_t)w * (size_t)h, (unsigned)w, 0);
        pictures++;
      }
      from = to;
      vcl = 0;
    }
    if (more && len && ((f[st] & 31) == 1 || (f[st] & 31) == 5)) vcl = 1;
  } while (more);
  put();
  fprintf(stderr, "%d pictures, %.2f ms each\n", pictures, pictures ? gpu_ms / pictures : 0);
  return 0;
}
