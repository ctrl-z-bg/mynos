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
 * ucdcd (mynos-gx3x.3): a USB Ethernet adapter of the standard class, CDC
 * Ethernet (ECM), as netd's card: a network on a PC whatever its own chip
 * (the BMAX Y11 has no Ethernet port, and its Intel Wi-Fi is out of
 * reach). No privilege: usbd (usb/1) moves its frames on the adapter's
 * bulk endpoints, as umsd's sectors.
 *
 * The adapter: a device with a configuration that has a communication
 * interface of the ECM subclass (2, 6) and its data interface (10); not
 * always its first (QEMU's usb-net: RNDIS first; Realtek's: their own
 * first), then chosen (usb/1's configure). Both interfaces claimed, the
 * data interface's setting with its bulk endpoints chosen, its MAC address
 * read (the string the Ethernet functional descriptor names), its packet
 * filter set (directed, broadcast, all multicast).
 *
 * To netd, as wifid's Wi-Fi (wifinet.c, wifi/1): on "usbnet" 0 the MAC
 * address, 1 send a frame, 2 the link (1, the adapter's name); on
 * "usbnetrx" 3 the frames received meanwhile, or within the time asked,
 * each a 16-bit length and its bytes. A thread reads the adapter's bulk IN
 * endpoint, 20 ms at a time (usbd holds its lock during a transfer: the
 * other devices' wait no longer), its frames queued.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

#define FRAME 1536
#define QLEN  64

static int usb;                               /* usbd's port */
static int dev_id, comm, data_if, data_alt, ep_in, ep_out;
static unsigned char mac[6];
static char name[64];

static unsigned char q[QLEN][FRAME];
static int qlen[QLEN], qhead, qn;
static pthread_mutex_t qlock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t qcond = PTHREAD_COND_INITIALIZER;

/* ---- requests to usbd (umsd's) ---- */

static void begin(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, "usb/1");
  wire_put_int(w, kind);
}

static int call(wire_writer * w, wire_reader * r, mynos_msg_t ** m, char * why)
{
  int ch = w->error ? -1 : mynos_connectToPort(usb), ret = -1;
  if (why) strcpy(why, "no answer");
  if (ch >= 0) {
    if (mynos_send(ch, w->buf, w->len, 0) >= 0 && mynos_recv(ch, m, 0, 0) >= 0) {
      wire_reader_init(r, (*m)->start, (*m)->size);
      if (wire_get_int(r) == 0) ret = 0;
      else {
        unsigned int n;
        const char * s = wire_get_string(r, &n);
        if (why) snprintf(why, 80, "%.*s", r->error ? 0 : (int)n, s ? s : "");
        mynos_freeMsg(m);
      }
    }
    mynos_freeChannel(ch);
  }
  wire_writer_free(w);
  return ret;
}

static int call_unit(wire_writer * w, char * why)
{
  wire_reader r;
  mynos_msg_t * m;
  if (call(w, &r, &m, why) < 0) return -1;
  mynos_freeMsg(&m);
  return 0;
}

/* a configuration's descriptors (index i; -1: the current one) into buf:
   their length, or -1 */
static int configuration(int i, unsigned char * buf, int max)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  const char * s;
  unsigned int n;
  begin(&w, i < 0 ? 2 : 10);
  wire_put_int(&w, dev_id);
  if (i >= 0) wire_put_int(&w, i);
  if (call(&w, &r, &m, NULL) < 0) return -1;
  s = wire_get_string(&r, &n);
  if (r.error || n > (unsigned int)max) { mynos_freeMsg(&m); return -1; }
  memcpy(buf, s, n);
  mynos_freeMsg(&m);
  return (int)n;
}

/* in a configuration: its value, ECM's interfaces, the data interface's
   setting with bulk endpoints and them, the MAC's string: 0, or -1 */
static int mac_string;
static int ecm_in(const unsigned char * c, int len)
{
  int i, cur_if = -1, cur_alt = 0, cur_class = -1, cur_sub = -1;
  comm = data_if = -1; ep_in = ep_out = 0; mac_string = 0;
  for (i = 0; i + 2 <= len && c[i] >= 2 && i + c[i] <= len; i += c[i]) {
    const unsigned char * p = c + i;
    if (p[1] == 4 && p[0] >= 9) {
      cur_if = p[2]; cur_alt = p[3]; cur_class = p[5]; cur_sub = p[6];
      if (cur_class == 2 && cur_sub == 6 && comm < 0) comm = cur_if;
    } else if (p[1] == 0x24 && p[0] >= 13 && p[2] == 0x0F && cur_if == comm)
      mac_string = p[3];                       /* the Ethernet functional descriptor */
    else if (p[1] == 5 && p[0] >= 7 && cur_class == 10 && comm >= 0 && (p[3] & 3) == 2 &&
             (data_if < 0 || (data_if == cur_if && data_alt == cur_alt))) {
      data_if = cur_if; data_alt = cur_alt;
      if (p[2] & 0x80) ep_in = p[2]; else ep_out = p[2];
    }
  }
  return comm >= 0 && data_if >= 0 && ep_in && ep_out ? 0 : -1;
}

/* a class request to the communication interface (no data) */
static int class_request(int req, int value)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  begin(&w, 5);
  wire_put_int(&w, dev_id);
  wire_put_int(&w, comm);
  wire_put_int(&w, 0x21);
  wire_put_int(&w, req);
  wire_put_int(&w, value);
  wire_put_int(&w, comm);
  wire_put_string(&w, "", 0);
  wire_put_int(&w, 0);
  if (call(&w, &r, &m, NULL) < 0) return -1;
  mynos_freeMsg(&m);
  return 0;
}

/* a bulk transfer: [out] sent, or up to [len] read into [in]; the bytes, or -1 */
static int bulk(int ep, const void * out, int len, void * in, int limit, char * why)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  const char * s;
  unsigned int n;
  begin(&w, 8);
  wire_put_int(&w, dev_id);
  wire_put_int(&w, data_if);
  wire_put_int(&w, ep);
  wire_put_string(&w, out ? out : "", out ? (unsigned int)len : 0);
  wire_put_int(&w, out ? 0 : len);
  wire_put_int(&w, limit);
  if (call(&w, &r, &m, why) < 0) return -1;
  s = wire_get_string(&r, &n);
  if (r.error || n > (unsigned int)len) { mynos_freeMsg(&m); return -1; }
  if (in) memcpy(in, s, n);
  mynos_freeMsg(&m);
  return out ? len : (int)n;
}

/* the adapter found, set up: 0, or -1 (none) */
static int setup(int id, const char * dname)
{
  static unsigned char c[4096];
  int len, i, value = -1;
  char why[80];
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  dev_id = id;
  if ((len = configuration(-1, c, sizeof c)) > 0 && ecm_in(c, len) == 0) value = 0;
  for (i = 0; value < 0 && i < 8 && (len = configuration(i, c, sizeof c)) > 0; i++)
    if (ecm_in(c, len) == 0) {
      value = c[5];
      begin(&w, 11);                                 /* configure */
      wire_put_int(&w, id);
      wire_put_int(&w, value);
      if (call_unit(&w, why) < 0) { mynos_log("ucdcd: %s: configuration %d refused: %s\n", dname, value, why); return -1; }
    }
  if (value < 0) return -1;                          /* not an ECM adapter */
  for (i = 0; i < 2; i++) {                          /* claim both */
    begin(&w, 3);
    wire_put_int(&w, id);
    wire_put_int(&w, i == 0 ? comm : data_if);
    if (call_unit(&w, why) < 0) { mynos_log("ucdcd: %s: not claimed: %s\n", dname, why); return -1; }
  }
  begin(&w, 6);                                      /* the data's setting */
  wire_put_int(&w, id);
  wire_put_int(&w, data_if);
  wire_put_int(&w, data_alt);
  if (data_alt && call_unit(&w, why) < 0) { mynos_log("ucdcd: %s: setting %d refused: %s\n", dname, data_alt, why); return -1; }
  if (!data_alt) wire_writer_free(&w);
  /* the MAC address: its string, 12 hexadecimal digits */
  memset(mac, 0, 6);
  if (mac_string) {
    begin(&w, 12);
    wire_put_int(&w, id);
    wire_put_int(&w, mac_string);
    if (call(&w, &r, &m, NULL) == 0) {
      char hex[32];
      wire_get_cstring(&r, hex, sizeof hex);
      mynos_freeMsg(&m);
      for (i = 0; i < 6 && strlen(hex) >= 12; i++) {
        unsigned int b;
        if (sscanf(hex + 2 * i, "%2x", &b) == 1) mac[i] = (unsigned char)b;
      }
    }
  }
  if (!(mac[0] | mac[1] | mac[2] | mac[3] | mac[4] | mac[5])) {
    mac[0] = 0x02; mac[1] = 0x4D; mac[2] = 0x59;       /* (locally administered: "MY") */
    mac[3] = (unsigned char)id; mac[4] = 0x4E; mac[5] = 0x53;
  }
  class_request(0x43, 0x0E);                         /* SET_ETHERNET_PACKET_FILTER */
  snprintf(name, sizeof name, "%s", dname);
  mynos_log("ucdcd: %s: CDC Ethernet, %02x:%02x:%02x:%02x:%02x:%02x (interfaces %d, %d, setting %d)\n",
            dname, mac[0], mac[1], mac[2], mac[3], mac[4], mac[5], comm, data_if, data_alt);
  return 0;
}

/* ---- the frames ---- */

static void * receiver(void * arg)
{
  static unsigned char buf[FRAME * 2];
  char why[80];
  (void)arg;
  int said = 0;
  char last[80] = "";
  for (;;) {
    int n = bulk(ep_in, NULL, sizeof buf, buf, 20, why);
    if (n < 0) {
      if (!strcmp(why, "no such device")) { mynos_log("ucdcd: %s: removed\n", name); exit(0); }
      if (said < 5 && strcmp(why, last)) {           /* (what goes wrong, once each) */
        mynos_log("ucdcd: receiving: %s\n", why);
        snprintf(last, sizeof last, "%s", why);
        said++;
      }
      continue;                                      /* (nothing within 20 ms) */
    }
    if (n < 14 || n > FRAME) continue;
    pthread_mutex_lock(&qlock);
    if (qn < QLEN) {
      int j = (qhead + qn) % QLEN;
      memcpy(q[j], buf, n);
      qlen[j] = n;
      qn++;
      pthread_cond_broadcast(&qcond);
    }
    pthread_mutex_unlock(&qlock);
  }
  return NULL;
}

static void serve(wire_reader * r, wire_writer * w, int rx)
{
  long long kind = wire_get_int(r);
  if (r->error) { wire_reply_error(w, "malformed request"); return; }
  if (!rx && kind == 0 && wire_at_end(r)) { wire_reply_ok(w); wire_put_string(w, mac, 6); return; }
  if (!rx && kind == 1) {
    unsigned int n;
    const char * f = wire_get_string(r, &n);
    char why[80];
    if (r->error || !wire_at_end(r) || n < 14 || n > FRAME) { wire_reply_error(w, "malformed frame"); return; }
    if (bulk(ep_out, f, (int)n, NULL, 1000, why) < 0) { wire_reply_error(w, why); return; }
    wire_reply_ok(w);
    return;
  }
  if (!rx && kind == 2 && wire_at_end(r)) {
    wire_reply_ok(w);
    wire_put_int(w, 1);
    wire_put_cstring(w, name);
    return;
  }
  if (rx && kind == 3) {
    long long ms = wire_get_int(r);
    unsigned char out[QLEN * (FRAME + 2)];
    int len = 0;
    if (r->error || !wire_at_end(r)) { wire_reply_error(w, "malformed request"); return; }
    pthread_mutex_lock(&qlock);
    if (!qn && ms > 0) {
      struct timespec t;
      clock_gettime(CLOCK_REALTIME, &t);
      t.tv_sec += ms / 1000;
      t.tv_nsec += (ms % 1000) * 1000000;
      if (t.tv_nsec >= 1000000000) { t.tv_sec++; t.tv_nsec -= 1000000000; }
      pthread_cond_timedwait(&qcond, &qlock, &t);
    }
    while (qn && len + qlen[qhead] + 2 <= (int)sizeof out) {
      out[len] = (unsigned char)qlen[qhead];
      out[len + 1] = (unsigned char)(qlen[qhead] >> 8);
      memcpy(out + len + 2, q[qhead], qlen[qhead]);
      len += qlen[qhead] + 2;
      qhead = (qhead + 1) % QLEN;
      qn--;
    }
    pthread_mutex_unlock(&qlock);
    wire_reply_ok(w);
    wire_put_string(w, out, (unsigned int)len);
    return;
  }
  wire_reply_error(w, "unknown request");
}

static void * listener(void * arg)
{
  int rx = arg != NULL, port = mynos_registryRegister(rx ? "usbnetrx" : "usbnet");
  if (port < 0) { mynos_log("ucdcd: cannot register\n"); exit(1); }
  for (;;) {
    int ch = mynos_listenPort(port);
    mynos_msg_t * msg;
    wire_reader r;
    wire_writer w;
    if (ch < 0) continue;
    if (mynos_recv(ch, &msg, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_check_protocol(&r, "wifi/1") != 0) wire_reply_error(&w, "expected wifi/1");
    else serve(&r, &w, rx);
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
    mynos_freeChannel(ch);
  }
  return NULL;
}

int main(void)
{
  int i, k, n, changes, found = 0, newest = 0;
  pthread_t t;
  for (i = 0; (usb = mynos_registryLookUp("usb")) < 0; i++) {
    if (i == 20) return 0;                           /* no USB here */
    mynos_sleep(500000);
  }
  /* the devices, until an adapter comes (a minute at most after the last
     change: then nothing to do) */
  while (!found) {
    wire_writer w;
    wire_reader r;
    mynos_msg_t * m;
    struct { int id, comm; char name[64]; } devs[32];
    begin(&w, 0);
    if (call(&w, &r, &m, NULL) < 0) return 1;
    changes = (int)wire_get_int(&r);
    n = (int)wire_get_int(&r);
    for (i = 0; i < n && !r.error; i++) {
      int ifs, id = (int)wire_get_int(&r), cdc = 0, cls;
      unsigned int len;
      const char * s;
      wire_get_string(&r, &len);
      wire_get_int(&r); wire_get_int(&r);
      cls = (int)wire_get_int(&r);
      wire_get_string(&r, &len);
      s = wire_get_string(&r, &len);
      if (i < 32) snprintf(devs[i].name, sizeof devs[i].name, "%.*s", r.error ? 0 : (int)len, s ? s : "");
      ifs = (int)wire_get_int(&r);
      for (k = 0; k < ifs && !r.error; k++) {
        int c;
        wire_get_int(&r);
        c = (int)wire_get_int(&r);
        wire_get_int(&r); wire_get_int(&r); wire_get_int(&r);
        if (c == 2 || c == 10 || c == 0xFF || c == 0xE0) cdc = 1;  /* (a vendor's first: its others looked at) */
      }
      if (cls == 2 || cls == 0xEF) cdc = 1;
      if (i < 32) { devs[i].id = id; devs[i].comm = cdc; }
    }
    if (n > 32) n = 32;
    k = r.error;
    mynos_freeMsg(&m);
    if (k) return 1;
    for (i = 0, k = newest; i < n && !found; i++) {
      if (devs[i].id > newest && devs[i].comm && setup(devs[i].id, devs[i].name) == 0) found = 1;
      if (devs[i].id > k) k = devs[i].id;
    }
    newest = k;
    if (found) break;
    begin(&w, 1);
    wire_put_int(&w, changes);
    if (call_unit(&w, NULL) < 0) return 1;
  }
  pthread_create(&t, NULL, receiver, NULL);
  pthread_create(&t, NULL, listener, (void *)1);
  listener(NULL);
  return 0;
}
