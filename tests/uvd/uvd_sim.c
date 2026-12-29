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
 * uvd-sim: gpud's UVD module (services/gpud/radeon_uvd.c, included here)
 * on the host, against a simulated UVD (mynos-rawl.2): a radeon_core.h
 * whose registers and video memory are arrays, whose RBC runs
 * the ring and the indirect buffers as the UVD would take them, checking
 * them as Linux's radeon_uvd_cs_parse does (a message first, each buffer
 * within 256 MB, the message and the feedback in the VCPU's segment, the
 * DPB as large as the firmware wants, 16 dwords an indirect buffer) and
 * the decode message's H.264 fields against the parser's; its VCPU
 * writes the fences. decode/1's slots are stubs here, the pictures'
 * display order checked (their POCs rising between IDRs):
 *
 *   uvd-sim FILE.h264 [WIDTH HEIGHT]
 *
 * (Annex B with an access unit delimiter before each: FFmpeg's
 * -bsf:v h264_mp4toannexb,h264_metadata=aud=insert, as h264parse-test.)
 * Prints "uvd-sim: ok, N pictures ..." or what is wrong; exit 1 then.
 */

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#define UVD_SIM 1
#include "../../services/gpud/radeon_uvd.c"

/* ---- the simulated GPU ---- */

#define VRAM_BASE 0xF00000000ull           /* (above 4 GB: the 40-bit extensions used) */
#define VRAM_SIZE (192u << 20)
static unsigned char * vram;
static uint32_t regs[0x10000 / 4];
static uint64_t vcpu_gpu;                  /* the first allocation: the VCPU's */
static int bad;
static long long ibs, decodes;

static void sim_fail(const char * fmt, ...)
{
  va_list a;
  va_start(a, fmt);
  printf("uvd-sim: ");
  vprintf(fmt, a);
  va_end(a);
  bad = 1;
}

void rc_say(const char * fmt, ...)
{
  va_list a;
  if (!getenv("UVDSIM_LOG")) return;
  va_start(a, fmt);
  printf("  log: ");
  vprintf(fmt, a);
  va_end(a);
}

static unsigned char * at(uint64_t gpu, size_t n)
{
  if (gpu < VRAM_BASE || gpu + n > VRAM_BASE + VRAM_SIZE) { sim_fail("an address %llx outside the video memory\n", (unsigned long long)gpu); return NULL; }
  return vram + (gpu - VRAM_BASE);
}

/* UVD_LMI_EXT40_ADDR's: an index (bits 16-20), its address bits 32-39 */
static uint32_t ext40[32];

/* the VCPU's memory: OFFSET0's bits 0-27 (address bits 3-30), LMI_ADDR_EXT's
   bits 28-31, EXT40's (index 9) bits 32-39 */
static uint64_t vcpu_base(void)
{
  return (uint64_t)ext40[9] << 32 | (uint64_t)(regs[0xF594 / 4] & 0xF) << 28 | ((uint64_t)regs[0xF4D8 / 4] << 3 & 0x0FFFFFFFu);
}

/* a message executed (Linux's radeon_uvd_cs_msg and the decode checks) */
static uint32_t handles[16];
static void run_msg(uint64_t a, uint64_t dpb, uint64_t bs, uint64_t dt, uint64_t fbk, int ncmd)
{
  struct ruvd_msg * m = (struct ruvd_msg *)at(a, sizeof *m);
  int i;
  if (!m) return;
  if (a & 0x3F) sim_fail("a message not 64-byte aligned\n");
  if ((a >> 28) != (vcpu_base() >> 28)) sim_fail("the message out of the VCPU's 256 MB segment\n");
  if (m->size != sizeof *m) sim_fail("a message's size %u\n", m->size);
  if (m->stream_handle == 0) sim_fail("a handle 0\n");
  switch (m->msg_type) {
  case RUVD_MSG_CREATE:
    if (ncmd != 1) sim_fail("a create with %d commands\n", ncmd);
    for (i = 0; i < 16 && handles[i] != m->stream_handle; i++) ;
    if (i < 16) sim_fail("handle %08x created twice\n", m->stream_handle);
    for (i = 0; i < 16 && handles[i]; i++) ;
    if (i < 16) handles[i] = m->stream_handle;
    break;
  case RUVD_MSG_DESTROY:
    for (i = 0; i < 16; i++) if (handles[i] == m->stream_handle) handles[i] = 0;
    break;
  case RUVD_MSG_DECODE: {
    unsigned int w = m->body.decode.width_in_samples, h = m->body.decode.height_in_samples, wmb = w / 16,
                 hmb = ((h / 16) + 1) & ~1u, image = w * h, min;
    image += image / 2;
    image = (image + 1023) & ~1023u;
    min = image * 17 + wmb * hmb * 17 * 192 + wmb * hmb * 32;
    for (i = 0; i < 16 && handles[i] != m->stream_handle; i++) ;
    if (i == 16) sim_fail("a decode of handle %08x, not created\n", m->stream_handle);
    if (m->body.decode.stream_type != RUVD_CODEC_H264) sim_fail("a stream type %u\n", m->body.decode.stream_type);
    if (m->body.decode.dpb_size < min) sim_fail("a DPB of %u bytes (Linux wants %u)\n", m->body.decode.dpb_size, min);
    if (w > m->body.decode.dt_pitch) sim_fail("the target's pitch %u under its width %u\n", m->body.decode.dt_pitch, w);
    if (m->body.decode.bsd_size % 128) sim_fail("a bitstream of %u bytes\n", m->body.decode.bsd_size);
    if (!dpb || !bs || !dt || !fbk) sim_fail("a decode without DPB, bitstream, target or feedback\n");
    if (fbk && (fbk >> 28) != (vcpu_base() >> 28)) sim_fail("the feedback out of the VCPU's segment\n");
    if (bs) {
      unsigned char * b = at(bs, m->body.decode.bsd_size);
      if (b && !(b[0] == 0 && b[1] == 0 && b[2] == 1)) sim_fail("a bitstream not starting with a start code\n");
    }
    if (dt) {                                  /* (the "picture": its frame number, for the copy to be seen) */
      unsigned char * t = at(dt, (size_t)m->body.decode.dt_chroma_top_offset + m->body.decode.dt_pitch * h / 2);
      if (t) { memset(t, (int)(m->status_report_feedback_number & 0xFF), 16); }
    }
    decodes++;
    break;
  }
  default:
    sim_fail("a message of type %u\n", m->msg_type);
  }
}

/* an indirect buffer (Linux's radeon_uvd_cs_parse) */
static void run_ib(uint64_t a, uint32_t ndw)
{
  uint32_t * p = (uint32_t *)at(a, (size_t)ndw * 4), i, d0 = 0, d1 = 0;
  uint64_t msg = 0, dpb = 0, bs = 0, dt = 0, fbk = 0;
  int ncmd = 0;
  ibs++;
  if (!p) return;
  if (ndw % 16) sim_fail("an indirect buffer of %u dwords\n", ndw);
  for (i = 0; i < ndw;) {
    uint32_t hdr = p[i];
    if (hdr >> 30 == 2) { i++; continue; }      /* (type 2: a no-op) */
    if (hdr >> 30 != 0 || ((hdr >> 16) & 0x3FFF) != 0) { sim_fail("a packet %08x in an indirect buffer\n", hdr); return; }
    switch ((hdr & 0xFFFF) << 2) {
    case 0xEF10: d0 = p[i + 1]; break;
    case 0xEF14: d1 = p[i + 1]; break;
    case 0xEF0C: {
      uint64_t addr = (uint64_t)d1 << 32 | d0;
      uint32_t cmd = p[i + 1] >> 1;
      ncmd++;
      if (cmd != RUVD_CMD_MSG_BUFFER && !msg) sim_fail("a command %x before the message\n", cmd);
      if (cmd == RUVD_CMD_MSG_BUFFER) { if (msg) sim_fail("two messages in an indirect buffer\n"); msg = addr; }
      else if (cmd == RUVD_CMD_DPB_BUFFER) dpb = addr;
      else if (cmd == RUVD_CMD_BITSTREAM_BUFFER) bs = addr;
      else if (cmd == RUVD_CMD_DECODING_TARGET_BUFFER) dt = addr;
      else if (cmd == RUVD_CMD_FEEDBACK_BUFFER) fbk = addr;
      else sim_fail("a command %x\n", cmd);
      break;
    }
    case 0xEF18: case 0xEFFC: break;          /* ENGINE_CNTL, NO_OP */
    default: sim_fail("a register %05x in an indirect buffer\n", (hdr & 0xFFFF) << 2);
    }
    i += 2;
  }
  if (!msg) sim_fail("an indirect buffer without a message\n");
  else run_msg(msg, dpb, bs, dt, fbk, ncmd);
}

/* the RBC: the ring from RPTR to WPTR */
static void rbc(void)
{
  uint64_t ring = (uint64_t)ext40[7] << 32 | regs[0xF68C / 4];
  uint32_t * r, rp = regs[0xF690 / 4], wp = regs[0xF694 / 4], d0 = 0, d1 = 0, ib_base = 0;
  if (!(r = (uint32_t *)at(ring, 4096))) return;
  if (vcpu_base() != vcpu_gpu) sim_fail("the VCPU's address from its registers %llx, its memory at %llx\n",
                                    (unsigned long long)vcpu_base(), (unsigned long long)vcpu_gpu);
  if (regs[0xF6A4 / 4] & (1u << 16)) return;                      /* (RB_NO_FETCH: the RBC idle, as uvd_stop leaves it) */
  while (rp != wp) {
    uint32_t hdr = r[rp % 1024], v = r[(rp + 1) % 1024], reg = (hdr & 0xFFFF) << 2;
    if (hdr >> 30 != 0) { sim_fail("a packet %08x in the ring\n", hdr); return; }
    rp = (rp + 2) % 1024;
    switch (reg) {
    case 0xF6F4: regs[0xF6F4 / 4] = v; break;                       /* CONTEXT_ID */
    case 0xEF10: d0 = v; break;
    case 0xEF14: d1 = v; break;
    case 0xEF0C:                                                    /* the fence (uvd_v2_2_fence_emit) */
      if (v == 0 && d0) {
        uint32_t * f = (uint32_t *)at((uint64_t)(d1 & 0xFF) << 32 | d0, 4);
        if (f) *f = regs[0xF6F4 / 4];
      }
      break;
    case 0xF684: ib_base = v; break;
    case 0xF688: run_ib((uint64_t)ext40[7] << 32 | ib_base, v); break;
    default: break;                                                 /* (NO_OP, the semaphores) */
    }
  }
  regs[0xF690 / 4] = rp;
}

unsigned int rc_rreg(unsigned int reg) { return regs[reg / 4]; }
static uint32_t found[0x10000 / 4];
static unsigned char seenreg[0x10000 / 4];
void rc_wreg_hot(unsigned int reg, unsigned int v)
{
  if (!seenreg[reg / 4]) { seenreg[reg / 4] = 1; found[reg / 4] = regs[reg / 4]; }
  regs[reg / 4] = v;
  if (reg == 0xF498) ext40[v >> 16 & 0x1F] = v & 0xFF;
  if (reg == 0xF680 && v == 0) regs[0xF6BC / 4] |= 2;           /* (the VCPU out of reset: up) */
  if (reg == 0x0618 || reg == 0x0610) regs[(reg + 4) / 4] |= 1;   /* (a divider set: its status) */
  if (reg == 0xF694) rbc();
}
void rc_wreg(unsigned int reg, unsigned int v) { rc_wreg_hot(reg, v); }
void rc_wreg_restore(unsigned int reg) { if (seenreg[reg / 4]) regs[reg / 4] = found[reg / 4]; }
void rc_wreg_pulse(unsigned int reg, unsigned int v) { regs[reg / 4] = v; }
void rc_lock(void) { }
void rc_unlock(void) { }
void rc_hdp_flush(void) { }
void rc_udelay(unsigned int us) { (void)us; }
long long rc_now_us(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (long long)t.tv_sec * 1000000 + t.tv_nsec / 1000; }
int rc_wait_mem(const volatile unsigned int * p, unsigned int seq_, unsigned int us) { (void)us; return (int)(*p - seq_) >= 0 ? 0 : -1; }
static struct rc_info sim_info = { 0x9806, 0, 0, 1, 0, "PALM", VRAM_BASE, VRAM_SIZE, 0, 0, 0, 0 };
const struct rc_info * rc_info(void) { return &sim_info; }

static size_t brk_at;
static int sim_alloc(unsigned long bytes, struct rc_mem * m)
{
  size_t a = (brk_at + 4095) & ~(size_t)4095;
  bytes = (bytes + 4095) & ~4095ul;
  if (a + bytes > VRAM_SIZE) return -1;
  m->cpu = vram + a;
  m->gpu = VRAM_BASE + a;
  m->phys = 0;
  m->bytes = bytes;
  memset(vram + a, 0, bytes);
  brk_at = a + bytes;
  if (!vcpu_gpu) vcpu_gpu = m->gpu;                                  /* (the first: the VCPU's) */
  return 0;
}
int rc_vram_alloc(unsigned long bytes, unsigned long align, const char * who, struct rc_mem * m) { (void)align; (void)who; return sim_alloc(bytes, m); }
int rc_sys_alloc(unsigned long bytes, const char * who, struct rc_mem * m) { (void)who; return sim_alloc(bytes, m); }
void rc_vram_free(struct rc_mem * m) { (void)m; }
void rc_sys_free(struct rc_mem * m) { (void)m; }
long rc_firmware(const char * name, void ** data)
{
  (void)name;
  *data = calloc(1, 205080);                                         /* (SUMO_uvd.bin's size) */
  return *data ? 205080 : -1;
}

/* (libmynos's, stubbed) */
const char * mynos_switch(const char * name, char * word, int size) { (void)name; if (word && size) word[0] = 0; return NULL; }
int mynos_sleep(unsigned long usec) { (void)usec; return 0; }
int mynos_threadName(const char * name) { (void)name; return 0; }

/* ---- decode/1's slots, stubbed ---- */

static unsigned char slot_mem[8][1920 * 1088 * 3 / 2 + 8192];
static int slot_used[8], outs;
static long long last_pts = -1;
static int last_seq = -1;
static long long out_order[100000];
int d1_take(unsigned char ** mem)
{
  int i;
  for (i = 0; i < 8; i++) if (!slot_used[i]) { slot_used[i] = 1; *mem = slot_mem[i]; return i; }
  return -1;
}
void d1_put(int slot) { slot_used[slot] = 0; }
/* (queued: the client takes them at its next request, as decode1srv's) */
static int queued[8], nq;
void d1_out(const struct d1_picture * p)
{
  if (outs < 100000) out_order[outs] = p->pts;
  outs++;
  if (nq < 8) queued[nq++] = p->slot;
  (void)last_pts; (void)last_seq;
}
static void client_takes(void) { while (nq) slot_used[queued[--nq]] = 0; }
int d1_slots(void) { return 8; }
int d1_profile_bit(int profile_idc) { return profile_idc == 66 ? 1 : profile_idc == 77 ? 2 : profile_idc == 100 ? 4 : 0; }
int d1_serve(const struct d1_backend * be, void * cookie) { (void)be; (void)cookie; return 0; }

/* ---- the test ---- */

int main(int argc, char ** argv)
{
  FILE * f;
  unsigned char * b;
  long n;
  size_t at_ = 0, st, len, au_start = 0;
  int first = 1, w = 0, h = 0, opened = 0, k;
  static struct h264_parser p;
  struct d1_stream s;
  /* the expected display order: (IDR sequence, POC) per access unit, its index as pts */
  static long long key[100000];
  int nau = 0;
  if (argc < 2) { fprintf(stderr, "usage: uvd-sim FILE.h264 [WIDTH HEIGHT]\n"); return 2; }
  if (!(f = fopen(argv[1], "rb"))) { perror(argv[1]); return 2; }
  fseek(f, 0, SEEK_END); n = ftell(f); fseek(f, 0, SEEK_SET);
  b = malloc((size_t)n + 1);
  if (!b || fread(b, 1, (size_t)n, f) != (size_t)n) return 2;
  fclose(f);
  vram = calloc(1, VRAM_SIZE);
  if (rc_module_uvd.up() < 0) { printf("uvd-sim: the module's up failed\n"); return 1; }
  if (argc >= 4) { w = atoi(argv[2]); h = atoi(argv[3]); }
  h264_parser_init(&p);
  for (;;) {
    int more = h264_next_nal(b, (size_t)n, &at_, &st, &len);
    int aud = more && len > 0 && (b[st] & 31) == 9;
    size_t end = more ? st - 3 : (size_t)n;
    if (!more || aud) {
      if (!first) {
        struct h264_picture pic;
        int r = h264_parse_au(&p, b + au_start, end - au_start, &pic);
        static int seq;
        const char * e;
        if (r < 0) { printf("uvd-sim: the parser: %s (refused: software then)\n", p.error); break; }
        if (r == 0 && !opened) goto next;            /* (parameter sets before the first picture) */
        if (r > 0) {
          if (!opened) {
            memset(&s, 0, sizeof s);
            strcpy(s.codec, "h264");
            s.width = w ? w : pic.sps->crop_w;
            s.height = h ? h : pic.sps->crop_h;
            s.profile = pic.sps->profile_idc;
            s.level = pic.sps->level_idc;
            s.layouts = 1 << D1_NV12;
            {
              size_t sb; int lay, sl;
              if ((e = uvd_backend.open(NULL, &s, &sb, &lay, &sl))) { printf("uvd-sim: open refused: %s\n", e); return bad; }
            }
            opened = 1;
          }
          if (pic.idr || pic.mmco5) seq++;
          key[nau] = (long long)seq << 32 | (unsigned int)((pic.mmco5 ? 0 : pic.poc) + 0x40000000);
        }
        client_takes();
        if ((e = uvd_backend.send(NULL, b + au_start, end - au_start, nau))) {
          printf("uvd-sim: send: %s\n", e);
          if (!strstr(e, "profile") && !strstr(e, "4:2:0")) bad = 1;
          break;
        }
        if (r > 0) nau++;
      }
    next:
      first = 0;
      au_start = more ? st - 3 : (size_t)n;
      if (!more) break;
    }
  }
  if (opened) {
    int before;
    client_takes();
    uvd_backend.flush(NULL);
    do { before = outs; client_takes(); uvd_backend.more(NULL); } while (outs != before);
    uvd_backend.close(NULL);
  }
  rc_module_uvd.down();
  /* the display order: each picture's key rising */
  for (k = 1; k < outs && k < 100000; k++)
    if (key[out_order[k]] <= key[out_order[k - 1]]) {
      sim_fail("picture %lld out after %lld: not in display order\n", out_order[k], out_order[k - 1]);
      break;
    }
  if (outs != nau && !bad && opened) sim_fail("%d pictures out of %d\n", outs, nau);
  for (k = 0; k < 16; k++) if (handles[k]) sim_fail("handle %08x not destroyed\n", handles[k]);
  if (!bad) printf("uvd-sim: ok, %d pictures in display order, %lld decode messages, %lld indirect buffers\n", outs, decodes, ibs);
  return bad;
}
