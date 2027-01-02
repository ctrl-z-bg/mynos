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
 * umsd: USB drives, sticks and card readers (mynos-sf5h; USB Mass Storage
 * Class, Bulk-Only Transport 1.0, SCSI commands; doc/decisions/usb.md).
 * No privilege: usbd (usb/1) moves its bytes on the drive's bulk
 * endpoints. Each medium found is served as a block service, "usb0",
 * "usb1", ... in the order found, protocol block/1, as ata0, vblk0 and
 * sd0: fatfs takes usb0 for /home/user when there is no other disk (a
 * Raspberry Pi started from a USB drive: sdhcid leaves its card's name,
 * sd0, free then).
 *
 * The main thread follows usbd's list of devices. Each drive has a
 * thread: its interface claimed, its logical units asked for (a card
 * reader has one a slot, most of them empty), each made ready (TEST UNIT
 * READY, until a unit with a medium answers or says it has none), its
 * size read; a unit with a medium gets a thread that serves it. A
 * command: its block (CBW) to the OUT endpoint, its data, its status
 * (CSW) from the IN endpoint; a failed command's reason asked for
 * (REQUEST SENSE) and the command tried again once; anything else wrong
 * (a status that is not one, a phase error, no answer): the reset
 * recovery of the specification (5.3.4), then once again. Units of the
 * same drive take turns. Sectors of 512 bytes only, for now.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <time.h>
#include <unistd.h>
#include <mynos.h>
#include <mynos_wire.h>

#define PROTOCOL "block/1"
#define SECTOR   512
#define MAXCOUNT 32
#define MAXLUN   8

struct unit;

struct drive {
  int id, iface, in, out;           /* the device at usbd, its interface, endpoints */
  int gone;                         /* unplugged (or reset): requests wait for it a while */
  int lent;                         /* gone since usbd lent it to a program: requests fail at once */
  time_t since;                     /* when */
  int vendor, product;              /* to know it again when it comes back */
  struct unit * units[MAXLUN];      /* its media served */
  unsigned int tag;
  pthread_mutex_t lock;             /* one command at a time */
  char name[64];
};

struct unit {
  struct drive * d;
  int lun;
  unsigned long long sectors;
  int ejected;                      /* let go (eject): no requests until plugged in again */
  char service[16];
};

static int usb;                     /* usbd's port */
#define MAXDRIVE 16
static struct drive * drives[MAXDRIVE];  /* (main's: those found, gone or not) */
static int ndrives;
static pthread_mutex_t names = PTHREAD_MUTEX_INITIALIZER;
static int next_name;               /* usbN */

/* ---- requests to usbd ---- */

static void begin(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, "usb/1");
  wire_put_int(w, kind);
}

/* a request (freed): 0, the reply in *r (its message in *m, to free), or
   -1, what usbd said in why (if not NULL) */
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

/* a request whose reply is nothing (or ignored): 0, or -1 */
static int call_unit(wire_writer * w, char * why)
{
  wire_reader r;
  mynos_msg_t * m;
  if (call(w, &r, &m, why) < 0) return -1;
  mynos_freeMsg(&m);
  return 0;
}

/* a bulk transfer: [out] sent, or up to [len] bytes read into [in]; the
   bytes that went, or -1 (why: usbd's words, "stalled" among them) */
static int bulk(struct drive * d, int ep, const void * out, int len, void * in, int limit, char * why)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  const char * s;
  unsigned int n;
  begin(&w, 8);
  wire_put_int(&w, d->id);
  wire_put_int(&w, d->iface);
  wire_put_int(&w, ep);
  wire_put_string(&w, out ? out : "", out ? (unsigned int)len : 0);
  wire_put_int(&w, out ? 0 : len);
  wire_put_int(&w, limit);
  if (call(&w, &r, &m, why) < 0) {
    if (!strcmp(why, "no such device")) d->gone = 1;
    return -1;
  }
  s = wire_get_string(&r, &n);
  if (r.error || n > (unsigned int)len) { mynos_freeMsg(&m); strcpy(why, "a malformed reply"); return -1; }
  if (in) memcpy(in, s, n);
  mynos_freeMsg(&m);
  return out ? len : (int)n;
}

static int clear(struct drive * d, int ep)
{
  wire_writer w;
  begin(&w, 9);
  wire_put_int(&w, d->id);
  wire_put_int(&w, d->iface);
  wire_put_int(&w, ep);
  return call_unit(&w, NULL);
}

/* a class request on endpoint 0 to the interface: up to [len] bytes read
   into [in] (type with 0x80) or none sent; the bytes read, or -1 */
static int control(struct drive * d, int type, int req, int len, unsigned char * in)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  const char * s;
  unsigned int n;
  begin(&w, 5);
  wire_put_int(&w, d->id);
  wire_put_int(&w, d->iface);
  wire_put_int(&w, type);
  wire_put_int(&w, req);
  wire_put_int(&w, 0);
  wire_put_int(&w, d->iface);
  wire_put_string(&w, "", 0);
  wire_put_int(&w, len);
  if (call(&w, &r, &m, NULL) < 0) return -1;
  s = wire_get_string(&r, &n);
  if (r.error || n > (unsigned int)len) n = 0;
  if (in && n) memcpy(in, s, n);
  mynos_freeMsg(&m);
  return (int)n;
}

/* ---- Bulk-Only Transport ---- */

static void put32(unsigned char * p, unsigned int v)
{
  p[0] = (unsigned char)v; p[1] = (unsigned char)(v >> 8);
  p[2] = (unsigned char)(v >> 16); p[3] = (unsigned char)(v >> 24);
}
static unsigned int get32(const unsigned char * p)
{
  return p[0] | p[1] << 8 | p[2] << 16 | (unsigned int)p[3] << 24;
}
static unsigned int be32(const unsigned char * p)
{
  return (unsigned int)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3];
}

/* the reset recovery (BOT 5.3.4): the class's reset, then both endpoints
   cleared */
static void reset_recovery(struct drive * d)
{
  control(d, 0x21, 0xFF, 0, NULL);
  clear(d, d->in);
  clear(d, d->out);
}

/* one command: [cb] (its [cblen] bytes) to unit [lun], its data [len]
   bytes, sent from [data] if [write], else read into it. 0 done, 1 the
   unit says it failed (REQUEST SENSE tells why), -1 the transfer went
   wrong (the drive was reset) */
static int command(struct drive * d, int lun, const unsigned char * cb, int cblen,
                   unsigned char * data, int len, int write, int limit)
{
  unsigned char cbw[31], csw[13];
  char why[80];
  int got, i;
  if (d->gone) return -1;
  memset(cbw, 0, sizeof cbw);
  put32(cbw, 0x43425355);                          /* "USBC" */
  put32(cbw + 4, ++d->tag);
  put32(cbw + 8, (unsigned int)len);
  cbw[12] = len && !write ? 0x80 : 0;
  cbw[13] = (unsigned char)lun;
  cbw[14] = (unsigned char)cblen;
  memcpy(cbw + 15, cb, cblen);
  if (bulk(d, d->out, cbw, 31, NULL, 5000, why) < 0) {
    if (!d->gone) reset_recovery(d);
    return -1;
  }
  if (len) {
    got = write ? bulk(d, d->out, data, len, NULL, limit, why)
                : bulk(d, d->in, NULL, len, data, limit, why);
    /* a stall: the endpoint cleared by usbd, the status follows */
    if (got < 0 && strcmp(why, "stalled")) {
      if (!d->gone) reset_recovery(d);
      return -1;
    }
  }
  /* the status; a stall the first time: cleared, asked once more */
  for (i = 0; i < 2; i++) {
    got = bulk(d, d->in, NULL, 13, csw, limit, why);
    if (got >= 0 || strcmp(why, "stalled")) break;
  }
  if (got != 13 || get32(csw) != 0x53425355 || get32(csw + 4) != d->tag || csw[12] > 1) {
    if (!d->gone) reset_recovery(d);
    return -1;
  }
  return csw[12];
}

/* the unit's sense (key, ASC) after a failed command: key << 8 | asc */
static int sense(struct drive * d, int lun)
{
  unsigned char cb[6] = { 0x03, 0, 0, 0, 18, 0 }, s[18];
  memset(s, 0, sizeof s);
  if (command(d, lun, cb, 6, s, 18, 0, 5000) != 0) return -1;
  return (s[2] & 0xF) << 8 | s[12];
}

/* a command, tried twice; the sense of a failure in *why_sense */
static int run(struct drive * d, int lun, const unsigned char * cb, int cblen,
               unsigned char * data, int len, int write, int * why_sense)
{
  int i, st = -1;
  *why_sense = 0;
  for (i = 0; i < 2 && !d->gone; i++) {
    st = command(d, lun, cb, cblen, data, len, write, 10000);
    if (st == 0) return 0;
    if (st == 1) *why_sense = sense(d, lun);
  }
  return -1;
}

/* the unit ready, its medium's size in *sectors: 0; 1 no medium; -1 */
static int last_sense, last_tries;                  /* (said with "no medium") */
static int prepare(struct drive * d, int lun, unsigned long long * sectors, char * what, int whatlen)
{
  unsigned char cb[16], b[36];
  int tries, s = 0, st;
  memset(cb, 0, sizeof cb);
  cb[0] = 0x12; cb[4] = 36;                        /* INQUIRY */
  memset(b, 0, sizeof b);
  if (command(d, lun, cb, 6, b, 36, 0, 5000) != 0) return -1;
  snprintf(what, whatlen, "%.8s %.16s", b + 8, b + 16);
  /* ready: a unit attention (a medium changed, a reset) asked again; not
     ready yet (becoming ready) waited for, up to 15 s */
  for (tries = 0; tries < 75; tries++) {
    memset(cb, 0, sizeof cb);                      /* TEST UNIT READY */
    st = command(d, lun, cb, 6, NULL, 0, 0, 5000);
    if (st == 0) break;
    if (st < 0) return -1;
    s = sense(d, lun);
    last_sense = s; last_tries = tries + 1;
    /* medium not present: believed after a second of it (a reader waking
       its card says so first) */
    if ((s & 0xFF) == 0x3A && tries >= 5) return 1;
    if ((s & 0xFF) != 0x3A && (s >> 8) != 6 && (s >> 8) != 2) return -1; /* neither unit attention nor not ready */
    mynos_sleep(200000);
  }
  if (tries == 75) return 1;
  memset(cb, 0, sizeof cb);
  cb[0] = 0x25;                                    /* READ CAPACITY (10) */
  if (run(d, lun, cb, 10, b, 8, 0, &s) < 0) return -1;
  if (be32(b) == 0xFFFFFFFF) {                     /* past 2 TB: (16) */
    memset(cb, 0, sizeof cb);
    cb[0] = 0x9E; cb[1] = 0x10; cb[13] = 32;
    memset(b, 0, sizeof b);
    if (run(d, lun, cb, 16, b, 32, 0, &s) < 0) return -1;
    *sectors = ((unsigned long long)be32(b) << 32 | be32(b + 4)) + 1;
    s = (int)be32(b + 8);
  } else {
    *sectors = (unsigned long long)be32(b) + 1;
    s = (int)be32(b + 4);
  }
  if (s != SECTOR) {
    mynos_log("umsd: %s: sectors of %d bytes: not yet (512 only)\n", what, s);
    return -1;
  }
  return 0;
}

static int transfer_once(struct unit * u, int write, unsigned long long lba, int count, unsigned char * data);

static time_t uptime(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec;
}

/* a drive gone for a moment (a reset: a Pi 400's USB power dips when a
   hub is plugged in): waited for, 15 s at most; whether it is back. A
   failure that is not yet known as gone is given a second to be. Not a
   lent one */
static int wait_back(struct drive * d, int failed)
{
  int i;
  for (i = 0; failed && i < 30 && !d->gone; i++) mynos_sleep(100000);
  if (!d->gone) return !failed;
  for (i = 0; i < 150 && d->gone && !d->lent; i++) mynos_sleep(100000);
  return !d->gone;
}

/* sectors read or written: 0, or -1. One that fails because the drive
   went is tried again once it is back */
static int transfer(struct unit * u, int write, unsigned long long lba, int count, unsigned char * data)
{
  int tries, s = -1;
  for (tries = 0; tries < 2; tries++) {
    s = transfer_once(u, write, lba, count, data);
    if (s == 0 || !wait_back(u->d, 1)) break;
    mynos_log("umsd: %s: the drive is back: %s again\n", u->service, write ? "the write" : "the read");
  }
  return s;
}

static int transfer_once(struct unit * u, int write, unsigned long long lba, int count, unsigned char * data)
{
  unsigned char cb[16];
  int s, n;
  memset(cb, 0, sizeof cb);
  if (lba + (unsigned long long)count > 0xFFFFFFFFULL) {
    cb[0] = write ? 0x8A : 0x88;                   /* WRITE (16), READ (16) */
    for (n = 0; n < 8; n++) cb[2 + n] = (unsigned char)(lba >> (56 - 8 * n));
    cb[13] = (unsigned char)count;
    n = 16;
  } else {
    cb[0] = write ? 0x2A : 0x28;                   /* WRITE (10), READ (10) */
    cb[2] = (unsigned char)(lba >> 24); cb[3] = (unsigned char)(lba >> 16);
    cb[4] = (unsigned char)(lba >> 8); cb[5] = (unsigned char)lba;
    cb[8] = (unsigned char)count;
    n = 10;
  }
  pthread_mutex_lock(&u->d->lock);
  s = run(u->d, u->lun, cb, n, data, count * SECTOR, write, &n);
  pthread_mutex_unlock(&u->d->lock);
  if (s < 0 && !u->d->gone)
    mynos_log("umsd: %s: %s of %d at %llu failed (sense %x)\n", u->service,
              write ? "a write" : "a read", count, lba, n);
  return s;
}

static void flush(struct unit * u)
{
  unsigned char cb[10] = { 0x35 };                 /* SYNCHRONIZE CACHE (10) */
  int s;
  pthread_mutex_lock(&u->d->lock);
  run(u->d, u->lun, cb, 10, NULL, 0, 0, &s);       /* (many drives have none to sync) */
  pthread_mutex_unlock(&u->d->lock);
}

/* the medium let go: its cache written, a disk's motor stopped (START STOP
   UNIT; a stick may not know it) */
static void eject(struct unit * u)
{
  unsigned char cb[6] = { 0x1B };
  int s;
  flush(u);
  pthread_mutex_lock(&u->d->lock);
  u->ejected = 1;
  run(u->d, u->lun, cb, 6, NULL, 0, 0, &s);
  pthread_mutex_unlock(&u->d->lock);
  mynos_log("umsd: %s: let go: it can be taken out\n", u->service);
}

/* ---- the block service ---- */

static const wire_request_doc docs[] = {
  { 1, "info", "U", "I", "The number of sectors of the medium." },
  { 1, "read", "(lba:I,count:I)", "S",
    "Read count sectors (1 to 32) from sector lba: their bytes." },
  { 0, "write", "(lba:I,bytes:S)", "U",
    "Write bytes (a whole number of sectors, up to 32) from sector lba." },
  { 0, "flush", "U", "U", "The drive's cache to its medium (SYNCHRONIZE CACHE)." },
  { 1, "model", "U", "S", "The drive's name, as its USB descriptor says it (\"a USB drive\" if none)." },
  { 0, "eject", "U", "U", "The drive let go, to be taken out: no requests until it is plugged in again." },
};

static void serve_one(struct unit * u, wire_reader * r, wire_writer * w, unsigned char * data)
{
  long long kind = wire_get_int(r), lba = 0, count = 0;
  const char * bytes = NULL;
  unsigned int blen = 0;
  if (kind == 1) { lba = wire_get_int(r); count = wire_get_int(r); }
  else if (kind == 2) { lba = wire_get_int(r); bytes = wire_get_string(r, &blen); }
  if (r->error || !wire_at_end(r) || kind < 0 || kind > 5) {
    wire_reply_error(w, "invalid: a USB drive speaks " PROTOCOL);
    return;
  }
  if (kind == 4) { wire_reply_ok(w); wire_put_cstring(w, u->d->name); return; }   /* (the imager's: mynos-36y6.2) */
  if (u->ejected || (u->d->gone && !wait_back(u->d, 0))) { wire_reply_error(w, "the drive was removed"); return; }
  if (kind == 0) { wire_reply_ok(w); wire_put_int(w, (long long)u->sectors); return; }
  if (kind == 3) { flush(u); wire_reply_ok(w); return; }
  if (kind == 5) { eject(u); wire_reply_ok(w); return; }
  if (kind == 2) {
    if (blen == 0 || blen % SECTOR) { wire_reply_error(w, "invalid: not a whole number of sectors"); return; }
    count = blen / SECTOR;
  }
  if (count < 1 || count > MAXCOUNT || lba < 0 || (unsigned long long)(lba + count) > u->sectors) {
    wire_reply_error(w, "invalid: sectors out of range");
    return;
  }
  if (kind == 2) memcpy(data, bytes, blen);
  if (transfer(u, kind == 2, (unsigned long long)lba, (int)count, data) < 0) {
    wire_reply_error(w, u->d->gone ? "the drive was removed" : "the drive failed");
    return;
  }
  wire_reply_ok(w);
  if (kind == 1) wire_put_string(w, (const char *)data, (unsigned int)count * SECTOR);
}

static void * unit_thread(void * arg)
{
  struct unit * u = arg;
  static unsigned char buffers[MAXLUN * 4][MAXCOUNT * SECTOR];
  unsigned char * data;
  int port, n;
  pthread_mutex_lock(&names);
  n = next_name++;
  pthread_mutex_unlock(&names);
  if (n >= MAXLUN * 4) return NULL;
  data = buffers[n];
  snprintf(u->service, sizeof u->service, "usb%d", n);
  port = mynos_registryRegister(u->service);
  if (port < 0) { mynos_log("umsd: cannot register %s (%d)\n", u->service, port); return NULL; }
  mynos_log("umsd: %s: %s, unit %d: %llu sectors (%llu MB)\n", u->service, u->d->name, u->lun,
            u->sectors, u->sectors / 2048);
  for (;;) {
    int channel = mynos_listenPort(port);
    mynos_msg_t * msg;
    wire_reader r;
    wire_writer w;
    const char * id;
    unsigned int idlen;
    if (channel < 0) continue;
    if (mynos_recv(channel, &msg, 0, 1000) < 0) { mynos_freeChannel(channel); continue; }
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    id = wire_get_string(&r, &idlen);
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen) && wire_at_end(&r))
      wire_reply_description(&w, PROTOCOL,
                             "A USB drive's medium: sectors of 512 bytes, numbered from 0 (LBA).",
                             docs, sizeof docs / sizeof docs[0]);
    else if (!mynos_fromSystem(channel))       /* (under the files: mynos-bn4n) */
      wire_reply_error(&w, "denied: a disk's sectors are not for a confined program");
    else if (!r.error && idlen == strlen(PROTOCOL) && !memcmp(id, PROTOCOL, idlen))
      serve_one(u, &r, &w, data);
    else
      wire_reply_error(&w, "invalid: a USB drive speaks " PROTOCOL);
    if (!w.error) mynos_send(channel, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
    mynos_freeChannel(channel);
  }
  return NULL;
}

/* ---- the drives ---- */

/* the interface's bulk endpoints, from the configuration: 0, or -1 */
static int endpoints(struct drive * d, const unsigned char * c, int len)
{
  int i, in = 0;
  d->in = d->out = 0;
  for (i = 0; i + 2 <= len && c[i] >= 2 && i + c[i] <= len; i += c[i]) {
    const unsigned char * p = c + i;
    if (p[1] == 4 && p[0] >= 9) in = p[2] == d->iface && p[3] == 0;
    else if (p[1] == 5 && p[0] >= 7 && in && (p[3] & 3) == 2) {
      if (p[2] & 0x80) { if (!d->in) d->in = p[2]; }
      else if (!d->out) d->out = p[2];
    }
  }
  return d->in && d->out ? 0 : -1;
}

static void * drive_thread(void * arg)
{
  struct drive * d = arg;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  const char * c;
  unsigned int n;
  unsigned char maxlun = 0;
  char why[80], what[40];
  int lun, nluns, st;
  begin(&w, 2);                                    /* configuration */
  wire_put_int(&w, d->id);
  if (call(&w, &r, &msg, NULL) < 0) return NULL;
  c = wire_get_string(&r, &n);
  st = r.error ? -1 : endpoints(d, (const unsigned char *)c, (int)n);
  mynos_freeMsg(&msg);
  if (st < 0) { mynos_log("umsd: %s: no bulk endpoints\n", d->name); return NULL; }
  begin(&w, 3);                                    /* claim */
  wire_put_int(&w, d->id);
  wire_put_int(&w, d->iface);
  if (call_unit(&w, why) < 0) { mynos_log("umsd: %s: not claimed: %s\n", d->name, why); return NULL; }
  /* a second for it to settle, as Linux's usb-storage gives (delay_use): a
     card reader just reset says its card is not there while it wakes it
     (the owner's microSD reader, 14cd:1212, on the N510's EHCI: "no
     medium", the card it had booted from) */
  mynos_sleep(1000000);
  /* its units: GET MAX LUN (a drive with one may stall it) */
  if (control(d, 0xA1, 0xFE, 1, &maxlun) < 1 || maxlun >= MAXLUN) maxlun = 0;
  nluns = maxlun + 1;
  for (lun = 0; lun < nluns; lun++) {
    struct unit * u;
    unsigned long long sectors = 0;
    pthread_t t;
    pthread_mutex_lock(&d->lock);
    st = prepare(d, lun, &sectors, what, sizeof what);
    pthread_mutex_unlock(&d->lock);
    if (st != 0) {
      if (nluns == 1 || st < 0)
        mynos_log("umsd: %s, unit %d: %s (sense %x/%02x, %d tries)\n", d->name, lun,
                  st > 0 ? "no medium" : d->gone ? "removed" : "does not answer",
                  (last_sense >> 8) & 0xF, last_sense & 0xFF, last_tries);
      if (d->gone) break;
      continue;
    }
    u = calloc(1, sizeof *u);
    if (!u) break;
    u->d = d;
    u->lun = lun;
    u->sectors = sectors;
    d->units[lun] = u;
    if (pthread_create(&t, NULL, unit_thread, u) != 0) free(u);
    else pthread_detach(t);
  }
  return NULL;                                     /* (the interface stays claimed) */
}

/* a drive that went and came back (the same maker, product and name):
   its new number at usbd, its interface claimed again, each of its media
   ready again and the same size; then its services carry on. A different
   medium (another card in the reader) is not served under the old name.
   One that was lent (usbd's borrow) may have been written meanwhile: it is
   back only once its filesystem has seen it gone (fatfs looks every two
   seconds, and is sure after 1.5 more) and ended, its FAT in memory with it */
#define LOAN 6
static void * revive_thread(void * arg)
{
  struct drive * d = arg;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  const char * c;
  unsigned int n;
  char why[80], what[40];
  int lun, st, ok = 1, id = d->id;
  while (d->lent && d->id == id && uptime() - d->since < LOAN) mynos_sleep(100000);
  if (d->id != id) return NULL;                    /* (went again meanwhile) */
  pthread_mutex_lock(&d->lock);
  begin(&w, 2);                                    /* configuration */
  wire_put_int(&w, d->id);
  if (call(&w, &r, &msg, NULL) < 0) { pthread_mutex_unlock(&d->lock); return NULL; }
  c = wire_get_string(&r, &n);
  st = r.error ? -1 : endpoints(d, (const unsigned char *)c, (int)n);
  mynos_freeMsg(&msg);
  begin(&w, 3);                                    /* claim */
  wire_put_int(&w, d->id);
  wire_put_int(&w, d->iface);
  if (st < 0 || call_unit(&w, why) < 0) ok = 0;
  d->gone = 0;                                     /* (its commands go to it again) */
  for (lun = 0; ok && lun < MAXLUN; lun++) {
    unsigned long long sectors = 0;
    if (!d->units[lun]) continue;
    /* (one that was ejected: nobody has anything of it in memory, so it may be another) */
    if (prepare(d, lun, &sectors, what, sizeof what) != 0 || (sectors != d->units[lun]->sectors && !d->units[lun]->ejected)) ok = 0;
    else d->units[lun]->sectors = sectors;
  }
  if (ok) for (lun = 0; lun < MAXLUN; lun++) if (d->units[lun]) d->units[lun]->ejected = 0;
  if (!ok) d->gone = 1;
  else d->lent = 0;
  pthread_mutex_unlock(&d->lock);
  mynos_log("umsd: %s: %s\n", d->name, ok ? "back: its media served again" : "back, but not the same medium: not served");
  return NULL;
}

/* a device new to us: a thread for each storage interface (class 8, SCSI
   commands 6, Bulk-Only 0x50); one that is a drive gone before, the same
   drive back */
static void look(int id, const char * name, int iface, int vendor, int product, int holder)
{
  struct drive * d;
  pthread_t t;
  int i;
  for (i = 0; i < ndrives; i++) {
    d = drives[i];
    if (d->gone && d->vendor == vendor && d->product == product && !strcmp(d->name, *name ? name : "a USB drive")) {
      d->id = id;
      d->iface = iface;
      if (holder) {                                /* another's now: lent */
        d->since = uptime();
        d->lent = 1;
        mynos_log("umsd: %s: lent to process %d\n", d->name, holder);
        return;
      }
      if (pthread_create(&t, NULL, revive_thread, d) == 0) pthread_detach(t);
      return;
    }
  }
  if (holder) return;                              /* (free again, it has another number) */
  d = calloc(1, sizeof *d);
  if (!d) return;
  d->id = id;
  d->iface = iface;
  d->vendor = vendor;
  d->product = product;
  pthread_mutex_init(&d->lock, NULL);
  snprintf(d->name, sizeof d->name, "%s", *name ? name : "a USB drive");
  if (ndrives < MAXDRIVE) drives[ndrives++] = d;
  if (pthread_create(&t, NULL, drive_thread, d) != 0) free(d);
  else pthread_detach(t);
}

int main(void)
{
  int i, k, n, changes, newest = 0;
  for (i = 0; (usb = mynos_registryLookUp("usb")) < 0; i++) {
    if (i == 20) return 0;                         /* no USB here: by choice */
    mynos_sleep(500000);
  }
  for (;;) {
    wire_writer w;
    wire_reader r;
    mynos_msg_t * m;
    struct { int id, iface, vendor, product, holder; char name[64]; } devs[32];
    begin(&w, 0);                                  /* devices */
    if (call(&w, &r, &m, NULL) < 0) return 1;      /* usbd ended */
    changes = (int)wire_get_int(&r);
    n = (int)wire_get_int(&r);
    for (i = 0; i < n && !r.error; i++) {
      int ifs, id = (int)wire_get_int(&r), storage = -1, held = 0, vendor, product;
      char text[64];
      unsigned int len;
      const char * s;
      wire_get_string(&r, &len);                   /* place */
      vendor = (int)wire_get_int(&r);
      product = (int)wire_get_int(&r);
      wire_get_int(&r);                            /* class */
      wire_get_string(&r, &len);                   /* speed */
      s = wire_get_string(&r, &len);
      snprintf(text, sizeof text, "%.*s", r.error ? 0 : (int)len, s ? s : "");
      ifs = (int)wire_get_int(&r);
      for (k = 0; k < ifs && !r.error; k++) {
        int num = (int)wire_get_int(&r), cls = (int)wire_get_int(&r),
            sub = (int)wire_get_int(&r), proto = (int)wire_get_int(&r);
        int by = (int)wire_get_int(&r);            /* its holder */
        if (cls == 8 && sub == 6 && proto == 0x50 && storage < 0) { storage = num; held = by; }
      }
      if (i < 32) {
        devs[i].id = id; devs[i].iface = storage; devs[i].vendor = vendor; devs[i].product = product;
        devs[i].holder = held > 0 && held != getpid() ? held : 0;
        strcpy(devs[i].name, text);
      }
    }
    if (n > 32) n = 32;
    k = r.error;
    mynos_freeMsg(&m);
    if (k) return 1;
    /* the drives no longer there: gone (their requests wait a while for them) */
    for (k = 0; k < ndrives; k++) {
      for (i = 0; i < n && devs[i].id != drives[k]->id; i++) ;
      if (i == n && !drives[k]->gone) {
        drives[k]->gone = 1;
        mynos_log("umsd: %s: gone\n", drives[k]->name);
      }
    }
    /* the new ones (usbd's numbers only grow) */
    for (i = 0, k = newest; i < n; i++) {
      if (devs[i].id > newest && devs[i].iface >= 0)
        look(devs[i].id, devs[i].name, devs[i].iface, devs[i].vendor, devs[i].product, devs[i].holder);
      if (devs[i].id > k) k = devs[i].id;
    }
    newest = k;
    begin(&w, 1);                                  /* changed */
    wire_put_int(&w, changes);
    if (call_unit(&w, NULL) < 0) return 1;
  }
}
