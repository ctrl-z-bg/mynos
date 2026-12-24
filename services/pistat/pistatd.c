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
 * pistatd: a Raspberry Pi's clock, temperature and throttling while MyNOS
 * runs (mynos-sk1y), from its firmware (the mailbox's property channel,
 * mynos_piFirmware: drivers only), served as "pistat" (protocol pistat/1)
 * for System Monitor and the command
 *
 *   pistatd show       the figures now, in one line
 *
 * Elsewhere (no Pi firmware) it ends at once. The throttling flags are the
 * firmware's (GET_THROTTLED): bit 0 under-voltage, 1 the ARM's clock
 * capped, 2 throttled, 3 the soft temperature limit; bits 16-19 the same,
 * since boot.
 *
 *   pistatd tryboot    the next restart once from tryboot.txt
 *
 * A Pi 5's real-time clock too (mynos-lm9z.13; the firmware's RTC
 * registers, as Linux's rtc-rpi: 0x00030087 to read, 0x00038087 to write,
 * register 0 the seconds since 1970): read by timed at boot, and the clock
 * saved into it by timed once NTP set it. Saved is the clock now, never a
 * number a program gives: any program may ask. A Pi 4 has none (-1).
 */

#include <stdio.h>
#include <string.h>
#include <time.h>
#include <mynos.h>
#include <mynos_wire.h>

#define SERVICE "pistat"
#define PROTOCOL "pistat/1"

/* the next restart once from tryboot.txt (the firmware's SET_REBOOT_FLAGS,
   0x00038064, flag 1, as Linux's reboot "0 tryboot"): a new system tried
   once, the one before back at the restart after (the Pi 500, reached
   over Wi-Fi only: a system that does not come up is not kept). 0, or -1 */
static int tryboot(void)
{
  unsigned int b[8] __attribute__((aligned(16)));
  b[0] = sizeof b; b[1] = 0;
  b[2] = 0x00038064; b[3] = 4; b[4] = 0;
  b[5] = 1;
  b[6] = 0; b[7] = 0;
  return mynos_piFirmware(b, sizeof b) == 0 && (b[4] & 0x80000000u) ? 0 : -1;
}

/* one property tag of one value (and an id): its answer, or -1 */
static long long tag(unsigned int code, unsigned int id)
{
  unsigned int b[8] __attribute__((aligned(16)));
  b[0] = sizeof b; b[1] = 0;
  b[2] = code; b[3] = 8; b[4] = 0;
  b[5] = id; b[6] = 0;
  b[7] = 0;
  if (mynos_piFirmware(b, sizeof b) != 0 || !(b[4] & 0x80000000u)) return -1;
  return code == 0x00030046 ? (long long)b[5] : (long long)b[6];
}

/* one property tag that sets one value (an id, a value): 0, or -1 */
static int set_tag(unsigned int code, unsigned int id, unsigned int v)
{
  unsigned int b[8] __attribute__((aligned(16)));
  b[0] = sizeof b; b[1] = 0;
  b[2] = code; b[3] = 8; b[4] = 0;
  b[5] = id; b[6] = v;
  b[7] = 0;
  return mynos_piFirmware(b, sizeof b) == 0 && (b[4] & 0x80000000u) ? 0 : -1;
}

#define RTC_GET 0x00030087
#define RTC_SET 0x00038087
#define RTC_TIME 0

/* the real-time clock's seconds since 1970, or -1 (none: a Pi 4) */
static long long rtc(void)
{
  return tag(RTC_GET, RTC_TIME);
}

/* the clock now into the real-time clock: 0, or -1 */
static int save_clock(void)
{
  time_t now = time(NULL);
  if (rtc() < 0 || now <= 0) return -1;
  return set_tag(RTC_SET, RTC_TIME, (unsigned int)now);
}

struct status { long long hz, max_hz, measured_hz, mc, max_mc, throttled; };

static void read_status(struct status * s)
{
  s->hz = tag(0x00030002, 3);               /* the ARM's clock */
  s->max_hz = tag(0x00030004, 3);
  s->measured_hz = tag(0x00030047, 3);
  s->mc = tag(0x00030006, 0);               /* millidegrees */
  s->max_mc = tag(0x0003000a, 0);
  s->throttled = tag(0x00030046, 0);
}

static const wire_request_doc docs[] = {
  { 1, "status", "U", "(hz:I,max_hz:I,measured_hz:I,millidegrees:I,max_millidegrees:I,throttled:I)",
    "The ARM's clock now (the firmware's setting, its maximum, as measured), the temperature "
    "and its limit (thousandths of a degree C), the throttling flags (bit 0 under-voltage, 1 "
    "the clock capped, 2 throttled, 3 the soft temperature limit; 16-19 the same since boot); "
    "-1 for what the firmware does not tell." },
  { 1, "rtc", "U", "I",
    "The real-time clock (a Pi 5's), in seconds since 1970; -1 without one." },
  { 0, "save_clock", "U", "B",
    "The clock now saved into the real-time clock (timed, once NTP set it): whether it was." },
  { 0, "tryboot", "U", "B",
    "The next restart once from the firmware's tryboot.txt (a Pi's one-shot boot: a new system tried, the one before back at the restart after): whether the firmware took it." },
  { 1, "on_trial", "U", "B",
    "Whether this boot is the firmware's tryboot (tryboot.txt, once): a system on trial (probation)." },
};

static void serve(int port)
{
  for (;;) {
    int ch = mynos_listenPort(port);
    mynos_msg_t * msg;
    wire_reader r;
    wire_writer w;
    const char * id;
    unsigned int idlen;
    long long n;
    if (ch < 0) continue;
    if (mynos_recv(ch, &msg, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    id = wire_get_string(&r, &idlen);
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen) && wire_at_end(&r))
      wire_reply_description(&w, PROTOCOL, "A Raspberry Pi's clock, temperature and throttling (pistatd).",
                             docs, sizeof docs / sizeof docs[0]);
    else if (!r.error && idlen == strlen(PROTOCOL) && !memcmp(id, PROTOCOL, idlen) &&
             (n = wire_get_int(&r)) >= 0 && n <= 4 && wire_at_end(&r) && !r.error) {
      wire_reply_ok(&w);
      if (n == 0) {
        struct status s;
        read_status(&s);
        wire_put_int(&w, s.hz);
        wire_put_int(&w, s.max_hz);
        wire_put_int(&w, s.measured_hz);
        wire_put_int(&w, s.mc);
        wire_put_int(&w, s.max_mc);
        wire_put_int(&w, s.throttled);
      } else if (n == 1)
        wire_put_int(&w, rtc());
      else if (n == 2)
        wire_put_bool(&w, save_clock() == 0);
      else if (n == 4)
        wire_put_bool(&w, (mynos_piDevices() & MYNOS_PI_TRYBOOT) != 0);
      else {
        int ok = tryboot() == 0;
        mynos_log("pistatd: the next restart once from tryboot.txt%s\n", ok ? "" : ": refused by the firmware");
        wire_put_bool(&w, ok);
      }
    } else
      wire_reply_error(&w, "invalid: " SERVICE " speaks " PROTOCOL);
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
    mynos_freeChannel(ch);
  }
}

/* one request (n) to the service: its reply after the Ok, or NULL */
static mynos_msg_t * ask(int port, int n, wire_reader * r)
{
  wire_writer w;
  mynos_msg_t * m;
  int ch;
  wire_writer_init(&w);
  wire_put_cstring(&w, PROTOCOL);
  wire_put_int(&w, n);
  ch = mynos_connectToPort(port);
  if (ch < 0 || mynos_send(ch, w.buf, w.len, 0) < 0 || mynos_recv(ch, &m, 0, 2000) < 0) {
    if (ch >= 0) mynos_freeChannel(ch);
    wire_writer_free(&w);
    return NULL;
  }
  mynos_freeChannel(ch);
  wire_writer_free(&w);
  wire_reader_init(r, m->start, m->size);
  if (wire_get_int(r) != 0) { mynos_freeMsg(&m); return NULL; }
  return m;
}

/* pistatd show: asks the service (no privilege needed) */
static int show(void)
{
  int port = mynos_registryLookUp(SERVICE);
  wire_reader r;
  mynos_msg_t * m;
  long long v[6], t;
  int i;
  if (port < 0) { fprintf(stderr, "pistatd: no pistat service (not a Raspberry Pi?)\n"); return 1; }
  if (!(m = ask(port, 0, &r))) { fprintf(stderr, "pistatd: no answer\n"); return 1; }
  for (i = 0; i < 6; i++) v[i] = wire_get_int(&r);
  mynos_freeMsg(&m);
  printf("ARM %lld MHz of %lld (measured %lld), %.1f C (limit %.1f), throttling %05llx",
         v[0] / 1000000, v[1] / 1000000, v[2] / 1000000, v[3] / 1000., v[4] / 1000., v[5] & 0xFFFFF);
  if (v[5] >= 0) {
    static const char * what[4] = { "under-voltage", "clock capped", "throttled", "temperature limit" };
    for (i = 0; i < 4; i++) {
      if (v[5] & (1 << i)) printf(", %s now", what[i]);
      else if (v[5] & (1 << (16 + i))) printf(", %s since boot", what[i]);
    }
  }
  printf("\n");
  if ((m = ask(port, 1, &r))) {
    t = wire_get_int(&r);
    mynos_freeMsg(&m);
    if (t >= 0) {
      time_t tt = (time_t)t;
      char buf[32];
      strftime(buf, sizeof buf, "%Y-%m-%d %H:%M:%S", gmtime(&tt));
      printf("real-time clock %s UTC (%lld s from the clock)\n", buf, t - (long long)time(NULL));
    }
  }
  return 0;
}

int main(int argc, char ** argv)
{
  int port;
  if (argc > 1 && !strcmp(argv[1], "show")) return show();
  if (argc > 1 && !strcmp(argv[1], "tryboot")) {     /* (asks the service) */
    int p = mynos_registryLookUp(SERVICE);
    wire_reader r;
    mynos_msg_t * m;
    int ok;
    if (p < 0) { fprintf(stderr, "pistatd: no pistat service (not a Raspberry Pi?)\n"); return 1; }
    if (!(m = ask(p, 3, &r))) { fprintf(stderr, "pistatd: no answer\n"); return 1; }
    ok = wire_get_bool(&r);
    mynos_freeMsg(&m);
    printf(ok ? "pistatd: the next restart once from tryboot.txt; the one after from config.txt\n"
              : "pistatd: the firmware refused tryboot\n");
    return ok ? 0 : 1;
  }
  if (tag(0x00030002, 3) <= 0) return MYNOS_EXIT_NO_DEVICE;   /* not a Pi (or no answer): by choice */
  port = mynos_registryRegister(SERVICE);
  if (port < 0) { mynos_log("pistatd: cannot register (%d)\n", port); return 1; }
  serve(port);
  return 0;
}
