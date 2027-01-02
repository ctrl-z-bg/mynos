/*
 * usbdev: usb/1 with a device made for it, tests/usb/fakedev.py, borrowed
 * whole (doc/decisions/usb.md, choice 10): its HID's interrupt OUT
 * endpoint (mynos-z9hq), the reports that come back, and, on a controller
 * that has streams (xHCI, EHCI), its microphone's framed stream, whose samples
 * count, and its speaker's. A line for each: "usbdev 1: ... ok" or what
 * went wrong. Given a number: which of several such devices (1); and a
 * product: the first with it (fakedev.py's high-speed one is 2: EHCI's).
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>
#include <mynos_usb.h>

static int port, id, which = 1, product = 1;
static char why[96];

static void begin(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, "usb/1");
  wire_put_int(w, kind);
}

/* a request, with a ring shared after it if given: its answer past its ok, or NULL (why) */
static mynos_msg_t * call(wire_writer * w, wire_reader * r, void * ring, unsigned int size)
{
  mynos_msg_t * m = NULL;
  int ch = mynos_connectToPort(port);
  strcpy(why, "no answer");
  if (ch >= 0 && mynos_send(ch, w->buf, w->len, 0) >= 0 &&
      (!ring || mynos_send(ch, ring, size, MYNOS_IPC_SHARED) >= 0) && mynos_recv(ch, &m, 0, 0) >= 0) {
    wire_reader_init(r, m->start, m->size);
    if (wire_get_int(r) != 0) { wire_get_cstring(r, why, sizeof why); mynos_freeMsg(&m); m = NULL; }
  } else m = NULL;
  if (ch >= 0) mynos_freeChannel(ch);
  wire_writer_free(w);
  return m;
}

static int unit(wire_writer * w, void * ring, unsigned int size)
{
  wire_reader r;
  mynos_msg_t * m = call(w, &r, ring, size);
  if (!m) return -1;
  mynos_freeMsg(&m);
  return 0;
}

static int find(int nth)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  char s[96];
  int n, k, found = 0;
  begin(&w, 0);
  if (!(m = call(&w, &r, NULL, 0))) return 0;
  wire_get_int(&r);
  for (n = wire_get_int(&r); n > 0 && !r.error; n--) {
    int i = wire_get_int(&r), v, p;
    wire_get_cstring(&r, s, sizeof s);
    v = wire_get_int(&r); p = wire_get_int(&r); wire_get_int(&r);
    wire_get_cstring(&r, s, sizeof s); wire_get_cstring(&r, s, sizeof s);
    for (k = 5 * wire_get_int(&r); k > 0; k--) wire_get_int(&r);
    if (v == 0x1209 && p == product && --nth == 0) found = i;
  }
  mynos_freeMsg(&m);
  return found;
}

#define RING 65536
static struct mynos_usb_ring_header * ring(void)
{
  struct mynos_usb_ring_header * h = NULL;
  if (posix_memalign((void **)&h, 4096, RING + 4096)) exit(1);
  memset(h, 0, RING + 4096);
  h->size = RING;
  return h;
}
#define DATA(h) ((unsigned char *)(h) + MYNOS_USB_RING_HEADER)
static unsigned int held(struct mynos_usb_ring_header * h)
{
  return __atomic_load_n(&h->written, __ATOMIC_ACQUIRE) - h->read;
}

static int setting(int iface, int alt)
{
  wire_writer w;
  begin(&w, 6); wire_put_int(&w, id); wire_put_int(&w, iface); wire_put_int(&w, alt);
  return unit(&w, NULL, 0);
}

static int stream(int iface, struct mynos_usb_ring_header * h)
{
  wire_writer w;
  begin(&w, 7); wire_put_int(&w, id); wire_put_int(&w, iface); wire_put_int(&w, -1); wire_put_int(&w, RING);
  return unit(&w, h, RING + MYNOS_USB_RING_HEADER);
}

/* 40 reports sent, each back with every byte one more */
static void reports(void)
{
  struct mynos_usb_ring_header * h = ring();
  wire_writer w;
  unsigned char o[64];
  int n, i, ms, ok = 0;
  begin(&w, 10); wire_put_int(&w, id); wire_put_int(&w, 3); wire_put_int(&w, RING);
  if (unit(&w, h, RING + MYNOS_USB_RING_HEADER) < 0) { printf("usbdev %d: reports: %s\n", which, why); return; }
  for (n = 0; n < 40; n++) {
    int same = 1;
    for (i = 0; i < 64; i++) o[i] = (unsigned char)(n * 5 + i);
    begin(&w, 8); wire_put_int(&w, id); wire_put_int(&w, 3); wire_put_int(&w, 4);
    wire_put_string(&w, (char *)o, 64); wire_put_int(&w, 64); wire_put_int(&w, 2000);
    if (unit(&w, NULL, 0) < 0) { printf("usbdev %d: report %d out: %s\n", which, n, why); return; }
    for (ms = 0; ms < 2000 && held(h) < 65; ms++) mynos_sleep(1000);
    if (held(h) < 65) { printf("usbdev %d: report %d: nothing came back\n", which, n); return; }
    if (DATA(h)[h->read & (RING - 1)] != 64) same = 0;
    for (i = 0; i < 64; i++) if (DATA(h)[(h->read + 1 + i) & (RING - 1)] != (unsigned char)(o[i] + 1)) same = 0;
    __atomic_store_n(&h->read, h->read + 65, __ATOMIC_RELEASE);
    ok += same;
  }
  printf("usbdev %d: interrupt OUT and back: %d of 40%s\n", which, ok, ok == 40 ? " ok" : "");
}

/* 1.5 s of the microphone: 48 samples a packet, that count; the packets
   usbd says were lost, and jumps, told */
static void microphone(void)
{
  struct mynos_usb_ring_header * h = ring();
  int packets = 0, lost = 0, jumps = 0, want = -1, ms;
  unsigned int i, n, at;
  if (setting(1, 1) < 0) { printf("usbdev %d: no streams: %s\n", which, why); return; }
  if (stream(1, h) < 0) { printf("usbdev %d: microphone: %s\n", which, why); return; }
  for (ms = 0; ms < 6000 && packets < 1500; ms += 5) {
    mynos_sleep(5000);
    while (held(h) >= 4) {
      for (n = 0, i = 0; i < 4; i++) n |= (unsigned int)DATA(h)[(h->read + i) & (RING - 1)] << (8 * i);
      if (n & MYNOS_USB_PACKET_LOST) lost++;
      n &= 0xFFFF;
      at = h->read + 4;
      for (i = 0; i + 1 < n; i += 2) {
        int s = DATA(h)[(at + i) & (RING - 1)] | DATA(h)[(at + i + 1) & (RING - 1)] << 8;
        if (want >= 0 && s != want) jumps++;
        want = (s + 1) & 0xFFFF;
      }
      __atomic_store_n(&h->read, at + n, __ATOMIC_RELEASE);
      if (n) packets++;
    }
  }
  setting(1, 0);
  printf("usbdev %d: microphone: %d packets, %d lost, %d jumps%s\n", which, packets, lost, jumps,
         packets >= 1500 && jumps <= 2 ? " ok" : "");
}

/* 1 s to the speaker, counting (fakedev.py says how it came), its feedback */
static void speaker(void)
{
  struct mynos_usb_ring_header * h = ring();
  unsigned int v = 1, n, i, w, ms = 0;
  if (setting(2, 1) < 0 || stream(2, h) < 0) { printf("usbdev %d: speaker: %s\n", which, why); return; }
  for (n = 0; n < 1000; n++) {
    while (held(h) > RING / 2 && ms < 3000) { mynos_sleep(2000); ms += 2; }
    w = h->written;
    DATA(h)[w++ & (RING - 1)] = 192; for (i = 0; i < 3; i++) DATA(h)[w++ & (RING - 1)] = 0;
    for (i = 0; i < 96; i++) {
      DATA(h)[w++ & (RING - 1)] = (unsigned char)v; DATA(h)[w++ & (RING - 1)] = (unsigned char)(v >> 8);
      if (i & 1) v++;
    }
    __atomic_store_n(&h->written, w, __ATOMIC_RELEASE);
  }
  for (ms = 0; ms < 3000 && held(h); ms += 5) mynos_sleep(5000);
  mynos_sleep(100000);                 /* (what usbd has queued) */
  printf("usbdev %d: speaker: feedback %u.%03u frames a ms%s\n", which, h->feedback >> 14,
         (h->feedback & 0x3FFF) * 1000 / 0x4000, !held(h) && h->feedback == 48u << 14 ? " ok" : "");
  setting(2, 0);
}

int main(int argc, char ** argv)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  if (argc > 1) which = atoi(argv[1]);
  if (argc > 2) product = atoi(argv[2]);
  port = mynos_registryLookUp("usb");
  id = port < 0 ? 0 : find(argc > 3 ? atoi(argv[3]) : argc > 2 ? 1 : which);      /* (N PRODUCT WHICH-OF-THEM) */
  if (!id) { printf("usbdev %d: no such device\n", which); return 1; }
  begin(&w, 15); wire_put_int(&w, id);
  if (!(m = call(&w, &r, NULL, 0))) { printf("usbdev %d: %s\n", which, why); return 1; }
  id = wire_get_int(&r);
  mynos_freeMsg(&m);
  reports();
  microphone();
  speaker();
  printf("usbdev %d: done\n", which);
  return 0;
}
