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
 * intel-hold-check: gpud's forcewake hold and clock (intel_core.c,
 * mynos-rawl.5) on a PC, over registers in memory: QEMU has no Intel GPU.
 *
 *   gcc -O2 -g -fsanitize=thread -Imynos-lib/include \
 *       -Wl,--unresolved-symbols=ignore-all -no-pie \
 *       tests/gpu/intel-hold-check.c -o /tmp/hold -lpthread && /tmp/hold
 *
 * (the rest of the core, not called here, lacks its PCI and MyNOS calls.)
 *
 * A thread plays the GT: it acknowledges forcewake 50 us after it changes.
 * Then: held after the last use and let go in time; the clock high while
 * held, as found after; four threads at it, the GT awake whenever one of
 * them holds it. Exit 0: all right.
 */
#include "../../services/gpud/intel_core.c"
#include <unistd.h>

void rc_say(const char * f, ...) { (void)f; }
void rc_trace(const char * f, ...) { (void)f; }
const char * mynos_switch(const char * n, char * w, int l) { (void)n; (void)w; (void)l; return NULL; }
int mynos_sleep(unsigned long us) { usleep((unsigned int)us); return 0; }
int mynos_threadName(const char * n) { (void)n; return 0; }

/* (the registers are shared with the "GT" as a device's are: no race) */
const char * __tsan_default_suppressions(void) { return "race:raw_r\nrace:raw_w\n"; }

static unsigned int regs[REG_LIMIT / 4];
static int over, bad, gen;                     /* (gen: set with no thread but the holder) */
#define RD(r) __atomic_load_n(&regs[(r) / 4], __ATOMIC_SEQ_CST)
#define WR(r, v) __atomic_store_n(&regs[(r) / 4], (v), __ATOMIC_SEQ_CST)
#define CHECK(c) do { if (!(c)) { __atomic_add_fetch(&bad, 1, __ATOMIC_SEQ_CST); printf("gen %d, line %d: %s: wrong\n", gen, __LINE__, #c); } } while (0)

/* a masked register's write is its value here: on 0x10001, off 0x10000 */
static void * gt(void * a)
{
  static const unsigned int p7[][2] = { { FORCEWAKE_MT, FORCEWAKE_MT_ACK } };
  static const unsigned int p9[][2] = { { FORCEWAKE_RENDER_GEN9, FORCEWAKE_ACK_RENDER_GEN9 }, { FORCEWAKE_MT, FORCEWAKE_ACK_GT_GEN9 },
                                        { FORCEWAKE_MEDIA_GEN9, FORCEWAKE_ACK_MEDIA_GEN9 } };
  (void)a;
  while (!__atomic_load_n(&over, __ATOMIC_SEQ_CST)) {
    int i, n = gen >= 9 ? 3 : 1;
    for (i = 0; i < n; i++) {
      const unsigned int * p = gen >= 9 ? p9[i] : p7[i];
      unsigned int v = RD(p[0]) & 1;
      if (RD(p[1]) != v) { usleep(50); WR(p[1], v); }
    }
    usleep(5);
  }
  return NULL;
}

static unsigned int ack(void) { return RD(gen >= 9 ? FORCEWAKE_ACK_GT_GEN9 : FORCEWAKE_MT_ACK); }

static void * user(void * a)
{
  unsigned int seed = (unsigned int)(long)a;
  int i;
  for (i = 0; i < 400; i++) {
    if (ig_fw_get() < 0) { CHECK(0); break; }
    ig_clock_up();
    if (!ack() || RD(GEN6_RPNSWREQ) == 0x0e000000) { CHECK(ack()); CHECK(RD(GEN6_RPNSWREQ) != 0x0e000000); }
    usleep(rand_r(&seed) % 300);
    if (!ack()) CHECK(ack());
    ig_fw_put();
    /* (now and then longer than the hold: the holder's race with a get) */
    usleep(i % 16 ? rand_r(&seed) % 300 : 24000 + rand_r(&seed) % 2500);
  }
  return NULL;
}

static void round_of(int g)
{
  pthread_t t, u[4];
  long i;
  unsigned int top;
  pthread_mutex_lock(&fw_lk);                  /* (the holder's thread lives from the round before) */
  gen = g; over = 0;
  memset(regs, 0, sizeof regs);
  mmio = regs;
  info.gen = g; info.lp = g >= 9;
  per_us = 0;
  { unsigned long long a = tsc(); usleep(20000); per_us = (tsc() - a) / 20000; }
  WR(ECOBUS, FORCEWAKE_MT_ENABLE);
  WR(GEN6_RPNSWREQ, 0x0e000000);
  WR(GEN6_RP_CONTROL, 0x592);
  WR(GEN6_RP_STATE_CAP, 0x070d14);
  WR(BXT_RP_STATE_CAP, 0x271e0c);
  top = g >= 9 ? 0x27u << 23 : 20u << 25;
  fw_mode = 0; clk_off = 0;
  pthread_mutex_unlock(&fw_lk);
  pthread_create(&t, NULL, gt, NULL);
  ig_fw_hold(1);
  CHECK(ig_fw_get() == 0); ig_clock_up();
  CHECK(ack() == 1); CHECK(RD(GEN6_RPNSWREQ) == top);
  ig_fw_put();
  usleep(8000);
  CHECK(ack() == 1); CHECK(RD(GEN6_RPNSWREQ) == top);           /* (held) */
  usleep(60000);
  CHECK(ack() == 0); CHECK(RD(GEN6_RPNSWREQ) == 0x0e000000);    /* (let go) */
  CHECK(ig_fw_get() == 0); ig_clock_up(); ig_fw_hold(0); ig_fw_put();
  usleep(2000);
  CHECK(ack() == 0); CHECK(RD(GEN6_RPNSWREQ) == 0x0e000000);    /* (no hold: at once) */
  ig_fw_hold(1);
  CHECK(ig_fw_get() == 0); ig_clock_up(); ig_fw_put(); fw_put_all();
  usleep(2000);
  CHECK(ack() == 0); CHECK(RD(GEN6_RPNSWREQ) == 0x0e000000);    /* (gpud's end) */
  for (i = 0; i < 120; i++) {                                   /* back as the hold ends, and kept a while */
    int k;
    CHECK(ig_fw_get() == 0); ig_clock_up();
    for (k = 0; k < 10; k++) { if (!ack() || RD(GEN6_RPNSWREQ) != top) { CHECK(!"let go while in use"); break; } usleep(300); }
    ig_fw_put();
    usleep(23000 + (unsigned)i * 20);
  }
  for (i = 0; i < 4; i++) pthread_create(&u[i], NULL, user, (void *)(i + 1));
  for (i = 0; i < 4; i++) pthread_join(u[i], NULL);
  usleep(60000);
  CHECK(ack() == 0); CHECK(RD(GEN6_RPNSWREQ) == 0x0e000000); CHECK(fw_count == 0);
  __atomic_store_n(&over, 1, __ATOMIC_SEQ_CST);
  pthread_join(t, NULL);
}

int main(void)
{
  round_of(7);
  round_of(9);
  printf("intel-hold-check: %s\n", bad ? "WRONG" : "right");
  return bad != 0;
}
