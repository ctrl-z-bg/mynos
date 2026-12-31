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
 * mynos_drm.c: what Mesa's drivers (the Raspberry Pis' v3d; Intel's
 * crocus, mynos_drm_i915.h) call of Linux's libdrm and kernel, over gpud's render/1 (doc/decisions/gpu.md): linked
 * in the place of libdrm, with the linker's
 *   --wrap=mmap --wrap=munmap --wrap=ioctl --wrap=loader_open_device
 * (a buffer is mapped with mmap on the device's file; there is no file
 * here). Mesa itself is not changed.
 *
 * A process has one session, opened at its first use. A fence is a number
 * of the session's; the last one done is in a page gpud shares, read
 * without asking.
 */
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/mman.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>
#include <xf86drm.h>
#include "drm-uapi/v3d_drm.h"

#define PROTOCOL "render/1"
#define BUFFERS 4096
#define SYNCS 1024
#define FDS 1024

static pthread_mutex_t lk = PTHREAD_MUTEX_INITIALIZER;
static int channel = -1, port = -1, failed, intel;  /* (intel: the GPU is Intel's, else a V3D) */
static long long token, last;                 /* the last fence asked for */
static volatile long long * page;             /* [0] the last done, [1] jobs lost */
static unsigned int identity[7];
static struct { unsigned int size; long long gpu, fence; void * at; mynos_msg_t * m; } buf[BUFFERS];
static struct { int used; long long fence; } sync_[SYNCS];
static long long fd_fence[FDS];

/* ---- render/1 ---- */

static void begin(wire_writer * w, int n) { wire_writer_init(w); wire_put_cstring(w, PROTOCOL); wire_put_int(w, n); }

/* sent on channel ch, its answer in *m and *r after "ok": 0, or -1 */
static int call(int ch, wire_writer * w, wire_reader * r, mynos_msg_t ** m)
{
  int ok = ch >= 0 && !w->error && mynos_send(ch, w->buf, w->len, 0) >= 0 && mynos_recv(ch, m, 0, 0) >= 0;
  wire_writer_free(w);
  if (!ok) return -1;
  wire_reader_init(r, (*m)->start, (*m)->size);
  if (wire_get_int(r) == 0) return 0;
  mynos_freeMsg(m);
  return -1;
}

static int start(void)                        /* (lk held) */
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m, * shared;
  char name[32];
  int i, n;
  if (channel >= 0) return 0;
  if (failed) return -1;
  failed = 1;
  if ((port = mynos_registryLookUp("render")) < 0 || (channel = mynos_connectToPort(port)) < 0) { channel = -1; return -1; }
  begin(&w, 0);
  if (call(channel, &w, &r, &m) < 0) goto no;
  token = wire_get_int(&r);
  wire_get_cstring(&r, name, sizeof name);
  n = (int)wire_get_int(&r);
  for (i = 0; i < n; i++) { long long v = wire_get_int(&r); if (i < 7) identity[i] = (unsigned int)v; }
  intel = !strcmp(name, "crocus");
  i = r.error || (intel ? n < 3 : strcmp(name, "v3d") || n < 7);
  mynos_freeMsg(&m);
  if (i || mynos_recv(channel, &shared, 0, 2000) < 0) goto no;
  page = shared->start;                       /* (kept) */
  failed = 0;
  return 0;
no:
  mynos_freeChannel(channel);
  channel = -1;
  return -1;
}

static int done(long long fence) { return !fence || page[0] >= fence; }

static long long now_ns(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000000ll + t.tv_nsec; }

/* until fence is done, or the time until: 0, or -ETIME. By a connection of
   its own: another thread's jobs go on meanwhile */
static int wait_until(long long fence, long long until)
{
  while (!done(fence)) {
    long long left = until - now_ns();
    wire_writer w;
    wire_reader r;
    mynos_msg_t * m;
    int ch;
    if (left <= 0) return -ETIME;
    left = (left + 999999) / 1000000;
    begin(&w, 5);
    wire_put_int(&w, token); wire_put_int(&w, fence); wire_put_int(&w, left > 2000 ? 2000 : left);
    ch = mynos_connectToPort(port);
    if (call(ch, &w, &r, &m) < 0) { if (ch >= 0) mynos_freeChannel(ch); return -EIO; }
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
  }
  __sync_synchronize();
  return 0;
}

static int submit(int engine, const unsigned int * words, int n, long long * fence)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  int i;
  begin(&w, 4);
  wire_put_int(&w, engine);
  wire_put_int(&w, 0);                        /* (its queue is in order: nothing to wait for) */
  wire_put_int(&w, n);
  for (i = 0; i < n; i++) wire_put_int(&w, words[i]);
  if (call(channel, &w, &r, &m) < 0) return -1;
  *fence = last = wire_get_int(&r);
  mynos_freeMsg(&m);
  return 0;
}

static void uses(const uint32_t * handles, unsigned int n, long long fence)
{
  while (n-- > 0) if (handles[n] && handles[n] < BUFFERS) buf[handles[n]].fence = fence;
}
static void signals(uint32_t sync, long long fence) { if (sync && sync < SYNCS) sync_[sync].fence = fence; }

/* ---- the kernel's calls ---- */

static int fail(int e) { errno = e; return -1; }

static int request(unsigned long q, void * arg)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  long long f;
  switch (q) {
  case DRM_IOCTL_V3D_GET_PARAM: {
    struct drm_v3d_get_param * p = arg;
    switch (p->param) {
    case DRM_V3D_PARAM_V3D_UIFCFG: p->value = identity[0]; return 0;
    case DRM_V3D_PARAM_V3D_HUB_IDENT1: p->value = identity[1]; return 0;
    case DRM_V3D_PARAM_V3D_HUB_IDENT2: p->value = identity[2]; return 0;
    case DRM_V3D_PARAM_V3D_HUB_IDENT3: p->value = identity[3]; return 0;
    case DRM_V3D_PARAM_V3D_CORE0_IDENT0: p->value = identity[4]; return 0;
    case DRM_V3D_PARAM_V3D_CORE0_IDENT1: p->value = identity[5]; return 0;
    case DRM_V3D_PARAM_V3D_CORE0_IDENT2: p->value = identity[6]; return 0;
    case DRM_V3D_PARAM_SUPPORTS_TFU: case DRM_V3D_PARAM_SUPPORTS_CSD:
    case DRM_V3D_PARAM_SUPPORTS_CACHE_FLUSH: p->value = 1; return 0;
    case DRM_V3D_PARAM_GLOBAL_RESET_COUNTER: case DRM_V3D_PARAM_CONTEXT_RESET_COUNTER: p->value = (uint64_t)page[1]; return 0;
    case DRM_V3D_PARAM_SUPPORTS_PERFMON: case DRM_V3D_PARAM_SUPPORTS_MULTISYNC_EXT:
    case DRM_V3D_PARAM_SUPPORTS_CPU_QUEUE: case DRM_V3D_PARAM_SUPPORTS_SUPER_PAGES: p->value = 0; return 0;
    }
    return fail(EINVAL);
  }
  case DRM_IOCTL_V3D_CREATE_BO: {
    struct drm_v3d_create_bo * c = arg;
    long long h, at;
    begin(&w, 1);
    wire_put_int(&w, c->size); wire_put_int(&w, 0);
    if (call(channel, &w, &r, &m) < 0) return fail(ENOMEM);
    h = wire_get_int(&r); at = wire_get_int(&r);
    mynos_freeMsg(&m);
    if (h < 1 || h >= BUFFERS) return fail(ENOMEM);
    memset(&buf[h], 0, sizeof buf[h]);
    buf[h].size = c->size; buf[h].gpu = at;
    c->handle = (uint32_t)h; c->offset = (uint32_t)at;
    return 0;
  }
  case DRM_IOCTL_V3D_MMAP_BO: {
    struct drm_v3d_mmap_bo * b = arg;
    if (b->handle >= BUFFERS || !buf[b->handle].size) return fail(ENOENT);
    b->offset = 0x5Dull << 40 | (uint64_t)b->handle << 12;
    return 0;
  }
  case DRM_IOCTL_V3D_GET_BO_OFFSET: {
    struct drm_v3d_get_bo_offset * b = arg;
    if (b->handle >= BUFFERS || !buf[b->handle].size) return fail(ENOENT);
    b->offset = (uint32_t)buf[b->handle].gpu;
    return 0;
  }
  case DRM_IOCTL_GEM_CLOSE: {
    uint32_t h = ((struct drm_gem_close *)arg)->handle;
    if (h >= BUFFERS || !buf[h].size) return fail(ENOENT);
    if (buf[h].m) mynos_freeMsg(&buf[h].m);
    memset(&buf[h], 0, sizeof buf[h]);
    begin(&w, 3);
    wire_put_int(&w, h);
    if (call(channel, &w, &r, &m) < 0) return fail(EIO);
    mynos_freeMsg(&m);
    return 0;
  }
  case DRM_IOCTL_V3D_SUBMIT_CL: {
    struct drm_v3d_submit_cl * s = arg;
    unsigned int v[8] = { s->bcl_start, s->bcl_end, s->rcl_start, s->rcl_end, s->qma, s->qms, s->qts,
                          s->flags & DRM_V3D_SUBMIT_CL_FLUSH_CACHE ? 1 : 0 };
    if (s->flags & ~DRM_V3D_SUBMIT_CL_FLUSH_CACHE) return fail(EINVAL);
    if (submit(0, v, 8, &f) < 0) return fail(EIO);
    uses((const uint32_t *)(uintptr_t)s->bo_handles, s->bo_handle_count, f);
    signals(s->out_sync, f);
    return 0;
  }
  case DRM_IOCTL_V3D_SUBMIT_TFU: {
    struct drm_v3d_submit_tfu * s = arg;
    unsigned int v[12] = { s->iia, s->iis, s->ica, s->iua, s->ioa, s->v71.ioc, s->ios, s->coef[0], s->coef[1], s->coef[2],
                           s->coef[3], s->icfg };
    if (submit(1, v, 12, &f) < 0) return fail(EIO);
    uses(s->bo_handles, 4, f);
    signals(s->out_sync, f);
    return 0;
  }
  case DRM_IOCTL_V3D_SUBMIT_CSD: {
    struct drm_v3d_submit_csd * s = arg;
    if (submit(2, s->cfg, 7, &f) < 0) return fail(EIO);
    uses((const uint32_t *)(uintptr_t)s->bo_handles, s->bo_handle_count, f);
    signals(s->out_sync, f);
    return 0;
  }
  }
  return fail(EINVAL);
}

static void * buffer_at(uint32_t h);
int drmSyncobjCreate(int fd, uint32_t flags, uint32_t * h);
#include "mynos_drm_i915.h"

int drmIoctl(int fd, unsigned long q, void * arg)
{
  int r;
  (void)fd;
  if (intel && (r = i915_waits(q, arg)) <= 0) return r;
  if (q == DRM_IOCTL_V3D_WAIT_BO) {
    struct drm_v3d_wait_bo * b = arg;
    long long now = now_ns(), until = b->timeout_ns > (uint64_t)(INT64_MAX - now) ? INT64_MAX : now + (long long)b->timeout_ns;
    if (b->handle >= BUFFERS || channel < 0) return fail(ENOENT);
    r = wait_until(buf[b->handle].fence, until);
    return r < 0 ? fail(-r) : 0;
  }
  pthread_mutex_lock(&lk);
  r = start() < 0 ? fail(ENODEV) : intel ? i915_request(q, arg) : request(q, arg);
  pthread_mutex_unlock(&lk);
  return r;
}

/* (a program's own, but for the kernel's graphics calls: their type, 'd') */
int __real_ioctl(int, int, ...);
int __wrap_ioctl(int fd, int q, ...)
{
  va_list l;
  void * arg;
  va_start(l, q);
  arg = va_arg(l, void *);
  va_end(l);
  return channel >= 0 && (q >> 8 & 0xFF) == DRM_IOCTL_BASE ? drmIoctl(fd, (unsigned int)q, arg) : __real_ioctl(fd, q, arg);
}

void * __real_mmap(void *, size_t, int, int, int, off_t);
int __real_munmap(void *, size_t);

/* (lk held) buffer h's memory here, or MAP_FAILED */
static void * buffer_at(uint32_t h)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  if (h < BUFFERS && buf[h].size && !buf[h].m) {
    begin(&w, 2);
    wire_put_int(&w, h);
    if (call(channel, &w, &r, &m) == 0) {
      mynos_freeMsg(&m);
      if (mynos_recv(channel, &buf[h].m, 0, 2000) < 0) buf[h].m = NULL;
    }
  }
  if (h >= BUFFERS || !buf[h].m) return MAP_FAILED;
  return buf[h].at = buf[h].m->start;
}

void * __wrap_mmap(void * a, size_t n, int prot, int flags, int fd, off_t off)
{
  if (fd < 0 || off >> 40 != 0x5D) return __real_mmap(a, n, prot, flags, fd, off);
  pthread_mutex_lock(&lk);
  a = buffer_at((uint32_t)(off >> 12 & 0xFFFFFFF));
  pthread_mutex_unlock(&lk);
  if (a == MAP_FAILED) errno = ENOMEM;
  return a;
}

/* (a buffer's mapping ends with the buffer) */
int __wrap_munmap(void * a, size_t n)
{
  int h;
  if (channel >= 0) for (h = 1; h < BUFFERS; h++) if (buf[h].at == a && a) return 0;
  return __real_munmap(a, n);
}

/* ---- syncs: a fence each ---- */

int drmSyncobjCreate(int fd, uint32_t flags, uint32_t * h)
{
  uint32_t i;
  (void)fd; (void)flags;
  pthread_mutex_lock(&lk);
  for (i = 1; i < SYNCS && sync_[i].used; i++) ;
  if (i < SYNCS) { sync_[i].used = 1; sync_[i].fence = 0; *h = i; }
  pthread_mutex_unlock(&lk);
  return i < SYNCS ? 0 : -ENOMEM;
}
int drmSyncobjDestroy(int fd, uint32_t h) { (void)fd; if (h < SYNCS) sync_[h].used = 0; return 0; }
int drmSyncobjWait(int fd, uint32_t * h, unsigned n, int64_t until, unsigned flags, uint32_t * first)
{
  long long f = 0;
  unsigned i;
  (void)fd; (void)flags;
  for (i = 0; i < n; i++) if (h[i] < SYNCS && sync_[h[i]].fence > f) f = sync_[h[i]].fence;
  if (first) *first = 0;
  return f ? wait_until(f, until) : 0;
}
/* (a fence as a file: any file, its fence by its number; a copy Mesa made
   of it has another number: then the last fence asked for, later at most) */
int drmSyncobjExportSyncFile(int fd, uint32_t h, int * out)
{
  int f = open("/dev/null", O_RDWR | O_CLOEXEC);
  (void)fd;
  if (f < 0) return -errno;
  if (f < FDS) fd_fence[f] = h < SYNCS && sync_[h].fence ? sync_[h].fence : -1;
  *out = f;
  return 0;
}
int drmSyncobjImportSyncFile(int fd, uint32_t h, int in)
{
  long long f = in >= 0 && in < FDS && fd_fence[in] ? fd_fence[in] : last;
  (void)fd;
  if (h >= SYNCS) return -EINVAL;
  sync_[h].fence = f < 0 ? 0 : f;
  return 0;
}

/* ---- one device, the GPU's ---- */

static char node[] = "/dev/dri/renderD128";
static char * nodes[DRM_NODE_MAX];
static drmPlatformBusInfo bus = { "v3d" };
static char * compatible[] = { "brcm,v3d", NULL };
static drmPlatformDeviceInfo info = { compatible };
static drmDevice device;
static drmPciBusInfo pci_bus = { 0, 0, 2, 0 };
static drmPciDeviceInfo pci_info;

static int found(void)
{
  int r;
  pthread_mutex_lock(&lk);
  r = start();
  pthread_mutex_unlock(&lk);
  nodes[DRM_NODE_RENDER] = node;
  device.nodes = nodes; device.available_nodes = 1 << DRM_NODE_RENDER;
  device.bustype = DRM_BUS_PLATFORM; device.businfo.platform = &bus; device.deviceinfo.platform = &info;
  if (intel) {
    pci_info.vendor_id = 0x8086; pci_info.device_id = (uint16_t)identity[0]; pci_info.revision_id = (uint8_t)identity[1];
    device.bustype = DRM_BUS_PCI; device.businfo.pci = &pci_bus; device.deviceinfo.pci = &pci_info;
  }
  return r;
}
int __wrap_loader_open_device(const char * name) { (void)name; return found() < 0 ? -1 : open("/dev/null", O_RDWR | O_CLOEXEC); }
int drmGetDevices2(uint32_t f, drmDevicePtr d[], int n) { (void)f; if (found() < 0) return 0; if (d && n > 0) d[0] = &device; return 1; }
int drmGetDevice2(int fd, uint32_t f, drmDevicePtr * d) { (void)fd; (void)f; if (found() < 0) return -ENODEV; *d = &device; return 0; }
int drmGetDeviceFromDevId(dev_t i, uint32_t f, drmDevicePtr * d) { (void)i; return drmGetDevice2(0, f, d); }
void drmFreeDevice(drmDevicePtr * d) { *d = NULL; }
void drmFreeDevices(drmDevicePtr d[], int n) { while (n-- > 0) d[n] = NULL; }
int drmDevicesEqual(drmDevicePtr a, drmDevicePtr b) { return a == b; }
drmVersionPtr drmGetVersion(int fd)
{
  drmVersionPtr v = calloc(1, sizeof *v);
  (void)fd;
  if (!v) return NULL;
  v->version_major = 1; v->name = strdup(intel ? "i915" : "v3d"); v->name_len = (int)strlen(v->name); v->date = strdup(""); v->desc = strdup("MyNOS render/1");
  return v;
}
void drmFreeVersion(drmVersionPtr v) { if (v) { free(v->name); free(v->date); free(v->desc); free(v); } }
char * drmGetRenderDeviceNameFromFd(int fd) { (void)fd; return strdup(node); }
char * drmGetPrimaryDeviceNameFromFd(int fd) { (void)fd; return NULL; }
char * drmGetDeviceNameFromFd2(int fd) { (void)fd; return strdup(node); }
int drmGetNodeTypeFromFd(int fd) { (void)fd; return DRM_NODE_RENDER; }
int drmGetCap(int fd, uint64_t c, uint64_t * v) { (void)fd; *v = c == DRM_CAP_SYNCOBJ; return 0; }
int drmCommandWriteRead(int fd, unsigned long i, void * d, unsigned long n) { (void)fd; (void)i; (void)d; (void)n; return -EINVAL; }
/* (sharing a buffer with another program: not yet) */
int drmPrimeHandleToFD(int fd, uint32_t h, uint32_t f, int * p) { (void)fd; (void)h; (void)f; (void)p; return -ENOSYS; }
int drmPrimeFDToHandle(int fd, int p, uint32_t * h) { (void)fd; (void)p; (void)h; return -ENOSYS; }
