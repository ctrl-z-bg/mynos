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
 */

#include <stdio.h>
#include <string.h>
#include <mynos.h>
#include <mynos_wire.h>

#define SERVICE "pistat"
#define PROTOCOL "pistat/1"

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
    if (ch < 0) continue;
    if (mynos_recv(ch, &msg, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    id = wire_get_string(&r, &idlen);
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen) && wire_at_end(&r))
      wire_reply_description(&w, PROTOCOL, "A Raspberry Pi's clock, temperature and throttling (pistatd).",
                             docs, sizeof docs / sizeof docs[0]);
    else if (!r.error && idlen == strlen(PROTOCOL) && !memcmp(id, PROTOCOL, idlen) &&
             wire_get_int(&r) == 0 && wire_at_end(&r) && !r.error) {
      struct status s;
      read_status(&s);
      wire_reply_ok(&w);
      wire_put_int(&w, s.hz);
      wire_put_int(&w, s.max_hz);
      wire_put_int(&w, s.measured_hz);
      wire_put_int(&w, s.mc);
      wire_put_int(&w, s.max_mc);
      wire_put_int(&w, s.throttled);
    } else
      wire_reply_error(&w, "invalid: " SERVICE " speaks " PROTOCOL);
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
    mynos_freeChannel(ch);
  }
}

/* pistatd show: asks the service (no privilege needed) */
static int show(void)
{
  int port = mynos_registryLookUp(SERVICE), ch;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  long long v[6];
  int i;
  if (port < 0) { fprintf(stderr, "pistatd: no pistat service (not a Raspberry Pi?)\n"); return 1; }
  wire_writer_init(&w);
  wire_put_cstring(&w, PROTOCOL);
  wire_put_int(&w, 0);
  ch = mynos_connectToPort(port);
  if (ch < 0 || mynos_send(ch, w.buf, w.len, 0) < 0 || mynos_recv(ch, &m, 0, 2000) < 0) {
    fprintf(stderr, "pistatd: no answer\n");
    return 1;
  }
  mynos_freeChannel(ch);
  wire_writer_free(&w);
  wire_reader_init(&r, m->start, m->size);
  if (wire_get_int(&r) != 0) { fprintf(stderr, "pistatd: refused\n"); return 1; }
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
  return 0;
}

int main(int argc, char ** argv)
{
  int port;
  if (argc > 1 && !strcmp(argv[1], "show")) return show();
  if (tag(0x00030002, 3) <= 0) return 0;     /* not a Pi (or no answer): by choice */
  port = mynos_registryRegister(SERVICE);
  if (port < 0) { mynos_log("pistatd: cannot register (%d)\n", port); return 1; }
  serve(port);
  return 0;
}
