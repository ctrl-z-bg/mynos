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
 * rtcd: the call service (registered as "rtc", protocol rtc/1;
 * doc/decisions/webrtc.md): a page's RTCPeerConnections, their calls
 * (pc.c: ICE, DTLS-SRTP, RTP, Opus), each with a UDP socket of its own
 * (netd's, through libmynos's BSD sockets) and its sound through mediad
 * (rtc_ring.h: the microphone's in, the remote track's out).
 *
 * One request, as mediad's webaudio/1 (and call_for: jsd says for whom): call (op:S, group:I, numbers:L<F>,
 * blobs:L<S>) -> (numbers:L<F>, blobs:L<S>); the group jsd's context (a
 * page's), its connections closed with it (forget). The operations:
 *   new                      -> [id, token]  (token: the remote track's
 *                               ring's, for mediad's node)
 *   gather [id, host]        the candidates (setLocalDescription's): the
 *                               host one's address if the page may tell
 *                               the machine's (webrtc.md, choice 6), else
 *                               a random name for it ("UUID.local", the
 *                               mDNS draft's), which rtcd resolves for its
 *                               own connections (one machine's calls)
 *   offer [id]               -> [] [sdp]
 *   answer [id]              -> [] [sdp]
 *   remote [id, is_offer] [sdp]
 *   candidate [id] [line]    (an a=candidate value; "": the end of them)
 *   send [id, on, muted]     (a track sends the microphone, or not)
 *   events [id]              -> [] [kind, value, kind, value...]
 *   stats [id]               -> [sent, received, lost, concealed, connected]
 *   vring [id]               -> [k, token]  (a received video stream: its
 *                               frames' ring lent to mediad, rtc_vring.h)
 *   vbind [id, k] [mid]      (stream k: the video m-line mid's)
 *   vsend [id, on] [mid]     (the video m-line mid sends the camera, or
 *                               not: its pictures' ring lent to mediad,
 *                               which fills it while on; webrtc.md, 13)
 *   vtstats [id] [mid]       -> [ssrc, packets, bytes, frames, keys, nacks,
 *                               plis, firs, retransmitted, width, height]
 *   vstats [id, k]           -> [ssrc, packets, bytes, frames, keys, lost
 *                               (frames), nacks, plis, firs, width, height,
 *                               dropped (the ring full), packets lost]
 *   close [id]
 *   forget                   (the group's connections, all closed)
 * Two threads: the requests (main), and the call's, which every 10 ms
 * takes the datagrams in, runs the timers, sends the microphone's 20 ms
 * frames and keeps the remote track's ring 60 ms ahead of mediad.
 */

#include <errno.h>
#include <stddef.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#include <time.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>
#include "pc.h"
#include "dtls.h"
#include "sctp.h"
#include "rtc_ring.h"
#include "rtc_vring.h"
#include "venc.h"
#include <mynos_camera.h>

#define SERVICE "rtc"
#define PROTOCOL "rtc/1"
#define MAXPC 64
#define MAXEVENTS 256                             /* events given a request */
#define QUEUED_EVENTS 4096                        /* events kept a connection (data channels' messages) */
#define PAGE 4096
#define AHEAD (48000 * 60 / 1000)                 /* the remote ring's 60 ms */

struct conn {
  int who, user, away;                 /* whose page it is, the process and its user (mynos_roomUser); another user is at the screen: silence and no pictures are sent */
  long long quiet;                     /* (ms) the next silence's time */
  int by;                              /* the process that made it */
  int used, id, group, fd, sending, port, gathered;
  double token;
  struct pc * pc;
  struct rtc_ring * ring;                         /* (lent to mediad) */
  size_t ring_size;
  int ring_lent;
  struct event { char * kind, * value; int len; } * ev;   /* (malloc'd, QUEUED_EVENTS at most) */
  int nev, evcap, dropped;
  char mdns[48];                                  /* (its host candidate's name, or "") */
  /* (the other received streams' rings: pc_bind_stream's 1 to 7, each a
     remote track's at mediad, its token) */
  struct { struct rtc_ring * ring; size_t size; double token; int lent; } xr[8];
  /* (the received video streams' rings: pc_bind_video's 0 to 7) */
  struct { struct rtc_vring * ring; size_t size; double token; int lent, live; unsigned seen; long long at; } vr[8];
  /* (the video lines that send the camera: the pictures' ring, mediad's
     to fill (mynos_camera.h's layout), its token) */
  struct { struct mynos_camera_ring * ring; size_t size; double token; int lent, on; char mid[33]; } vs[4];
  uint32_t mdns_ip;
};

static struct conn conns[MAXPC];
static int next_id = 1, call_running;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

/* ---- mediad: the rings lent, taken back ---- */

static int media_port = -1;

/* rtcring/1 to mediad: kind 0 attach (token, then the ring shared), 1
   detach (token), 2 the microphone wanted (token); 3 and 4 a video
   stream's ring (rtc_vring.h) attached, detached */
static int media_ring(int kind, double token, void * mem, size_t size)
{
  wire_writer w;
  mynos_msg_t * m = NULL;
  int ch, ok = -1;
  if (media_port < 0) media_port = mynos_registryLookUp("media");
  if (media_port < 0 || (ch = mynos_connectToPort(media_port)) < 0) { media_port = -1; return -1; }
  wire_writer_init(&w);
  wire_put_cstring(&w, "rtcring/1");
  wire_put_int(&w, kind);
  wire_put_float(&w, token);
  if (!w.error && mynos_send(ch, w.buf, w.len, 0) >= 0
      && (!mem || mynos_send(ch, mem, size, MYNOS_IPC_SHARED) >= 0)
      && mynos_recv(ch, &m, 0, 5000) >= 0) {
    wire_reader r;
    wire_reader_init(&r, m->start, m->size);
    ok = wire_get_int(&r) == 0 ? 0 : -1;
    mynos_freeMsg(&m);
  }
  wire_writer_free(&w);
  mynos_freeChannel(ch);
  return ok;
}

/* ---- the machine's address: netd's config ---- */

static uint32_t local_address(void)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m = NULL;
  char mac[32], ip[32] = "";
  struct in_addr a;
  int port = mynos_registryLookUp("net"), ch;
  if (port < 0 || (ch = mynos_connectToPort(port)) < 0) return 0;
  wire_writer_init(&w);
  wire_put_cstring(&w, "net/1");
  wire_put_int(&w, 0);                             /* config */
  if (!w.error && mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &m, 0, 5000) >= 0) {
    wire_reader_init(&r, m->start, m->size);
    if (wire_get_int(&r) == 0) { wire_get_cstring(&r, mac, sizeof mac); wire_get_cstring(&r, ip, sizeof ip); }
    mynos_freeMsg(&m);
  }
  wire_writer_free(&w);
  mynos_freeChannel(ch);
  if (!ip[0] || inet_aton(ip, &a) == 0) return 0;
  return ntohl(a.s_addr);
}

/* ---- a connection's events, kept for the page ---- */

static void on_send(void * arg, int local, uint32_t ip, int port, const uint8_t * data, int len)
{
  struct conn * c = arg;
  struct sockaddr_in to;
  (void)local;
  memset(&to, 0, sizeof to);
  to.sin_family = AF_INET;
  to.sin_addr.s_addr = htonl(ip);
  to.sin_port = htons((uint16_t)port);
  sendto(c->fd, data, (size_t)len, MSG_DONTWAIT, (struct sockaddr *)&to, sizeof to);
}

/* an event for the page: its kind, its value's bytes */
static void push_event(struct conn * c, const char * kind, const uint8_t * value, int len)
{
  char * k, * v;
  if (c->nev == c->evcap) {
    int cap = c->evcap ? 2 * c->evcap : 64;
    struct event * e;
    if (cap > QUEUED_EVENTS || !(e = realloc(c->ev, sizeof *e * (size_t)cap))) {
      if (!c->dropped++) fprintf(stderr, "rtcd: a page reads its connection's events too slowly: some dropped\n");
      return;
    }
    c->ev = e; c->evcap = cap;
  }
  if (!(k = strdup(kind)) || !(v = malloc((size_t)len + 1))) { free(k); return; }
  memcpy(v, value, (size_t)len); v[len] = 0;
  c->ev[c->nev].kind = k; c->ev[c->nev].value = v; c->ev[c->nev].len = len;
  c->nev++;
}

static void on_event(void * arg, const char * kind, const char * value)
{
  push_event(arg, kind, (const uint8_t *)value, (int)strlen(value));
}

/* a data channel's: its handle (4 bytes), then pc.h's data */
static void on_dc_event(void * arg, const char * kind, int handle, const uint8_t * data, int len)
{
  uint8_t * v = malloc((size_t)len + 4);
  if (!v) return;
  v[0] = (uint8_t)(handle >> 24); v[1] = (uint8_t)(handle >> 16); v[2] = (uint8_t)(handle >> 8); v[3] = (uint8_t)handle;
  if (len) memcpy(v + 4, data, (size_t)len);
  push_event(arg, kind, v, len + 4);
  free(v);
}

/* (a remote candidate's NAME.local: one of our connections' names; no
   mDNS on the network yet. The lock held) */
static int on_resolve(void * arg, const char * name, uint32_t * ip)
{
  int i;
  (void)arg;
  for (i = 0; i < MAXPC; i++)
    if (conns[i].used && conns[i].mdns[0] && strcasecmp(conns[i].mdns, name) == 0) { *ip = conns[i].mdns_ip; return 0; }
  return -1;
}

static const struct pc_callbacks callbacks = { on_send, on_event, on_resolve, on_dc_event };

static void * call_thread(void * arg);

/* a connection's UDP socket, any port, made when it gathers (a page's
   connections that never do take none of netd's): 0, or -1 */
static int conn_socket(struct conn * c)
{
  struct sockaddr_in a;
  int k;
  if (c->port) return 0;
  if (c->fd < 0 && (c->fd = socket(AF_INET, SOCK_DGRAM, 0)) < 0) return -1;
  /* (a port of the dynamic range, IANA's 49152 to 65535, at random: netd
     does not say which port 0 gave) */
  for (k = 0; k < 32 && !c->port; k++) {
    uint16_t r;
    dtls_random(&r, sizeof r);
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_port = htons((uint16_t)(49152 + r % 16384));
    if (bind(c->fd, (struct sockaddr *)&a, sizeof a) == 0) c->port = ntohs(a.sin_port);
  }
  if (!c->port) { close(c->fd); c->fd = -1; return -1; }
  /* (the call's thread, while a connection has a socket) */
  if (!call_running) {
    pthread_t t;
    call_running = 1;
    if (pthread_create(&t, NULL, call_thread, NULL) == 0) pthread_detach(t); else call_running = 0;
  }
  return 0;
}

static void conn_close(struct conn * c)
{
  int i;
  if (!c->used) return;
  if (c->ring_lent) media_ring(1, c->token, NULL, 0);
  for (i = 1; i < 8; i++) if (c->xr[i].ring) { if (c->xr[i].lent) media_ring(1, c->xr[i].token, NULL, 0); free(c->xr[i].ring); }
  for (i = 0; i < 8; i++) if (c->vr[i].ring) { if (c->vr[i].lent) media_ring(4, c->vr[i].token, NULL, 0); free(c->vr[i].ring); }
  for (i = 0; i < 4; i++) if (c->vs[i].ring) { if (c->vs[i].lent) media_ring(6, c->vs[i].token, NULL, 0); free(c->vs[i].ring); }
  pc_free(c->pc);
  if (c->fd >= 0) close(c->fd);
  for (i = 0; i < c->nev; i++) { free(c->ev[i].kind); free(c->ev[i].value); }
  free(c->ev);
  free(c->ring);
  memset(c, 0, sizeof *c);
  c->fd = -1;
}

/* ---- the call's thread ---- */

/* a connection's received video: its frames into their rings while
   mediad reads them (a frame that does not fit: dropped, a key frame
   asked for) */
static void video_out(struct conn * c)
{
  static uint8_t f[RTC_VRING_BYTES / 2];
  int k;
  for (k = 0; k < 8; k++) {
    struct rtc_vring * v = c->vr[k].ring;
    struct pc_vstats st;
    uint32_t ts;
    int n, key, reading;
    if (!v) continue;
    reading = (int)__atomic_load_n(&v->reading, __ATOMIC_ACQUIRE);
    pc_video_reader(c->pc, k, reading, reading && __atomic_exchange_n(&v->want_key, 0, __ATOMIC_ACQ_REL));
    while (reading && (n = pc_pull_video(c->pc, k, f, sizeof f, &ts, &key)) > 0)
      if (rtc_vwrite(v, f, (uint32_t)n, ts, key ? RTC_VKEY : 0) < 0) { v->dropped++; pc_video_reader(c->pc, k, 1, 1); break; }
    pc_video_stats(c->pc, k, &st);
    /* (its packets flowing, or none for 3 s: the remote track unmuted,
       muted) */
    {
      struct timespec now;
      long long ms;
      char kv[8];
      clock_gettime(CLOCK_MONOTONIC, &now);
      ms = (long long)now.tv_sec * 1000 + now.tv_nsec / 1000000;
      snprintf(kv, sizeof kv, "%d", k);
      if (st.packets != c->vr[k].seen) {
        c->vr[k].seen = st.packets; c->vr[k].at = ms;
        if (!c->vr[k].live) { c->vr[k].live = 1; push_event(c, "vlive", (const uint8_t *)kv, (int)strlen(kv)); }
      } else if (c->vr[k].live && ms - c->vr[k].at > 3000) {
        c->vr[k].live = 0;
        push_event(c, "vdead", (const uint8_t *)kv, (int)strlen(kv));
      }
    }
    v->frames = st.frames; v->keys = st.keys; v->width = st.width; v->height = st.height;
    v->key_requests = st.plis + st.firs;
  }
}

/* who is at the screen, as last known; a connection's microphone and camera asked of
   mediad, or given back while its user is not there (under the lock) */
static int at = -2;
static void at_screen(struct conn * c)
{
  uint32_t mic;
  int k;
  c->user = mynos_roomUser(c->who);
  c->away = mynos_isAway(c->user, at);
  mic = c->sending && !c->away;
  if (mic != c->ring->want_mic) {
    __atomic_store_n(&c->ring->want_mic, mic, __ATOMIC_RELEASE);
    if (mic && c->ring_lent) media_ring(2, c->token, NULL, 0);
  }
  for (k = 0; k < 4; k++)
    if (c->vs[k].ring) __atomic_store_n(&c->vs[k].ring->wanted, (uint32_t)(c->vs[k].on && !c->away), __ATOMIC_RELEASE);
}

static long long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static void * call_thread(void * arg)
{
  long long looked = 0;
  int look;
  static int16_t pcm[960];
  (void)arg;
  for (;;) {
    struct pollfd p[MAXPC];
    int ix[MAXPC], n = 0, i;
    pthread_mutex_lock(&lock);
    for (i = 0; i < MAXPC; i++)
      if (conns[i].used && conns[i].fd >= 0) { p[n].fd = conns[i].fd; p[n].events = POLLIN; p[n].revents = 0; ix[n++] = i; }
    if (n == 0) { call_running = 0; pthread_mutex_unlock(&lock); return NULL; }
    pthread_mutex_unlock(&lock);
    poll(p, (nfds_t)n, 10);
    look = 0;
    if (now_ms() >= looked + 500) {                /* who is at the screen, twice a second */
      int a = mynos_atScreen();
      looked = now_ms();
      if (a != -2) { at = a; look = 1; }
    }
    pthread_mutex_lock(&lock);
    for (i = 0; i < n; i++) {
      struct conn * c = &conns[ix[i]];
      if (!c->used || c->fd != p[i].fd) continue;
      if (p[i].revents & POLLIN) {
        uint8_t buf[1600];
        int k;
        for (k = 0; k < 32; k++) {
          struct sockaddr_in from;
          socklen_t fl = sizeof from;
          ssize_t got = recvfrom(c->fd, buf, sizeof buf, MSG_DONTWAIT, (struct sockaddr *)&from, &fl);
          if (got <= 0) break;
          pc_input(c->pc, 0, ntohl(from.sin_addr.s_addr), ntohs(from.sin_port), buf, (int)got);
        }
      }
    }
    for (i = 0; i < MAXPC; i++) {
      struct conn * c = &conns[i];
      if (!c->used) continue;
      if (look) at_screen(c);
      pc_tick(c->pc);
      if (c->sending && c->away) {
        long long t = now_ms();
        if (c->quiet < t - 200) c->quiet = t;
        for (memset(pcm, 0, sizeof pcm); c->quiet <= t; c->quiet += 20) pc_send_audio(c->pc, pcm, 960);
      }
      /* the microphone's frames out (mediad writes them while wanted) */
      while (rtc_held(&c->ring->out) >= 960) {
        rtc_read(&c->ring->out, pcm, 960);
        if (c->sending && !c->away) {
          if (c->ring->mic_muted) memset(pcm, 0, sizeof pcm);
          pc_send_audio(c->pc, pcm, 960);
        }
      }
      /* the remote tracks', ahead of mediad */
      while (rtc_held(&c->ring->in) < AHEAD) {
        pc_pull_audio(c->pc, pcm, 960);
        if (rtc_write(&c->ring->in, pcm, 960) < 960) break;
      }
      {
        int k;
        for (k = 1; k < 8; k++)
          while (c->xr[k].ring && rtc_held(&c->xr[k].ring->in) < AHEAD) {
            pc_pull_stream(c->pc, k, pcm, 960);
            if (rtc_write(&c->xr[k].ring->in, pcm, 960) < 960) break;
          }
      }
      video_out(c);
    }
    pthread_mutex_unlock(&lock);
  }
}

/* ---- the video sent: its encoder's thread ---- */

/* the pictures sent (the owner's choice: 640x360 at 15 a second) */
#define VS_W 640
#define VS_H 360
#define VS_FPS 15
#define VS_KBPS 500

/* each line's encoder (the thread's own: freed when its line is no
   more), the picture it last took */
static struct { int used, conn; double token; struct venc * v; uint32_t seen; } encs[MAXPC];
static int enc_running;

static void * enc_thread(void * arg)
{
  static uint8_t pic[VS_W * VS_H * 3 / 2], frame[512 * 1024];
  (void)arg;
  for (;;) {
    int i, k, j, work = 0;
    for (i = 0; i < MAXPC; i++)
      for (k = 0; k < 4; k++) {
        struct conn * c = &conns[i];
        struct mynos_camera_ring * r;
        uint32_t seen;
        uint64_t us;
        int key, len, got_key, id;
        char mid[33];
        double token;
        pthread_mutex_lock(&lock);
        r = c->used ? c->vs[k].ring : NULL;
        if (!r || c->away || !__atomic_load_n(&r->wanted, __ATOMIC_ACQUIRE)) { pthread_mutex_unlock(&lock); continue; }
        token = c->vs[k].token; id = c->id;
        for (j = 0; j < MAXPC && !(encs[j].used && encs[j].conn == id && encs[j].token == token); j++) ;
        if (j == MAXPC) {
          for (j = 0; j < MAXPC && encs[j].used; j++) ;
          if (j == MAXPC) { pthread_mutex_unlock(&lock); continue; }
          encs[j].used = 1; encs[j].conn = id; encs[j].token = token; encs[j].seen = 0;
          encs[j].v = venc_new(VS_W, VS_H, VS_FPS, VS_KBPS);
        }
        seen = encs[j].seen;
        if (!encs[j].v || r->width != VS_W || r->height != VS_H || !mynos_camera_take(r, pic, &seen, &us)) { pthread_mutex_unlock(&lock); continue; }
        encs[j].seen = seen;
        snprintf(mid, sizeof mid, "%s", c->vs[k].mid);
        key = pc_video_key_asked(c->pc, mid);
        pthread_mutex_unlock(&lock);
        /* (encoded outside the lock: the call's sound goes on meanwhile) */
        len = venc_encode(encs[j].v, pic, (long long)us, key, frame, sizeof frame, &got_key);
        work = 1;
        if (len <= 0) continue;
        pthread_mutex_lock(&lock);
        if (c->used && c->id == id && c->vs[k].ring && c->vs[k].token == token)
          pc_send_video(c->pc, mid, frame, len, (uint32_t)(us * 9 / 100), got_key);
        pthread_mutex_unlock(&lock);
      }
    /* (the encoders of lines gone) */
    pthread_mutex_lock(&lock);
    for (j = 0; j < MAXPC; j++)
      if (encs[j].used) {
        int alive = 0;
        for (i = 0; i < MAXPC && !alive; i++)
          if (conns[i].used && conns[i].id == encs[j].conn)
            for (k = 0; k < 4; k++) if (conns[i].vs[k].ring && conns[i].vs[k].token == encs[j].token) alive = 1;
        if (!alive) { venc_free(encs[j].v); memset(&encs[j], 0, sizeof encs[j]); }
      }
    pthread_mutex_unlock(&lock);
    if (!work) mynos_sleep(5000);
  }
  return NULL;
}

/* ---- the requests ---- */

static void send_reply(int ch, wire_writer * w)
{
  if (w->error) {
    wire_writer_free(w);
    wire_writer_init(w);
    wire_reply_error(w, "rtcd: out of memory");
  }
  mynos_send(ch, w->buf, w->len, 0);
  mynos_freeChannel(ch);
  wire_writer_free(w);
}

static void reply_error(int ch, const char * m)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, m);
  send_reply(ch, &w);
}

struct out { double n[32]; int nn; const char * b[2 * MAXEVENTS]; unsigned blen[2 * MAXEVENTS]; int nb; char * owned; };

/* (the connections of the process that calls: jsd's, whose groups are its pages') */
static int calls_from;
static struct conn * find(int group, double id)
{
  int i;
  for (i = 0; i < MAXPC; i++) if (conns[i].used && conns[i].by == calls_from && conns[i].group == group && conns[i].id == (int)id) return &conns[i];
  return NULL;
}

/* an operation: NULL, or its error */
static int asker;                      /* who the request being served is of (jsd's: the browser's process) */
static const char * call(int group, const char * op, const double * n, int nn, const char ** b, const unsigned * blen, int nb,
                         struct out * o)
{
  struct conn * c = NULL;
  int i;
  if (!strcmp(op, "forget")) {
    for (i = 0; i < MAXPC; i++) if (conns[i].used && conns[i].by == calls_from && conns[i].group == group) conn_close(&conns[i]);
    return NULL;
  }
  if (!strcmp(op, "new")) {
    /* (what a process that ended left) */
    for (i = 0; i < MAXPC; i++) if (conns[i].used && mynos_userOf(conns[i].by) < 0) conn_close(&conns[i]);
    for (i = 0; i < MAXPC && conns[i].used; i++) ;
    if (i == MAXPC) return "too many peer connections";
    c = &conns[i];
    memset(c, 0, sizeof *c);
    c->fd = -1;
    c->used = 1; c->id = next_id++; c->group = group; c->by = calls_from;
    c->who = asker;
    {
      uint64_t t;
      dtls_random(&t, sizeof t);
      c->token = (double)(t & ((1ULL << 52) - 1)) + 1;
    }
    c->ring_size = (sizeof *c->ring + PAGE - 1) / PAGE * PAGE;
    c->ring = aligned_alloc(PAGE, c->ring_size);
    if (!c->ring || !(c->pc = pc_new(&callbacks, c))) { conn_close(c); return "rtcd: out of memory"; }
    memset(c->ring, 0, c->ring_size);
    c->ring->magic = RTC_RING_MAGIC;
    c->ring->rate = 48000;
    if (media_ring(0, c->token, c->ring, c->ring_size) == 0) c->ring_lent = 1;
    o->n[0] = c->id; o->n[1] = c->token; o->nn = 2;
    return NULL;
  }
  if (nn < 1 || !(c = find(group, n[0]))) return "no such peer connection";
  if (!strcmp(op, "offer") || !strcmp(op, "answer")) {
    /* (the page's m-lines, its blob: "KIND MID DIRECTION" a line) */
    char * layout = NULL, * s;
    if (nb >= 1) {
      if (!(layout = malloc(blen[0] + 1))) return "rtcd: out of memory";
      memcpy(layout, b[0], blen[0]); layout[blen[0]] = 0;
    }
    s = op[0] == 'o' ? pc_create_offer(c->pc, layout) : pc_create_answer(c->pc, layout);
    free(layout);
    if (!s) return op[0] == 'o' ? "rtcd: out of memory" : "no remote offer to answer";
    o->owned = s; o->b[0] = s; o->blen[0] = (unsigned)strlen(s); o->nb = 1;
    return NULL;
  }
  if (!strcmp(op, "remote") || !strcmp(op, "candidate")) {
    char * s;
    int r;
    if (nb < 1 || (op[0] == 'r' && nn < 2)) return "rtcd: a description or a candidate wanted";
    if (!(s = malloc(blen[0] + 1))) return "rtcd: out of memory";
    memcpy(s, b[0], blen[0]); s[blen[0]] = 0;
    r = op[0] == 'r' ? pc_set_remote(c->pc, s, n[1] != 0) : pc_add_remote_candidate(c->pc, s);
    free(s);
    if (r < 0) {
      /* (the reason: the last error event) */
      for (i = c->nev - 1; i >= 0; i--) if (!strcmp(c->ev[i].kind, "error")) return c->ev[i].value;
      return op[0] == 'r' ? "the description could not be applied" : "not a candidate";
    }
    return NULL;
  }
  if (!strcmp(op, "gather")) {
    uint32_t ip;
    if (!c->gathered && conn_socket(c) < 0) on_event(c, "error", "no UDP port (netd)");
    else if (!c->gathered && (ip = local_address()) != 0) {
      if (nn > 1 && n[1] != 0) pc_add_local(c->pc, ip, c->port, NULL);
      else {
        /* (a version 4 UUID's name) */
        uint8_t u[16];
        dtls_random(u, sizeof u);
        u[6] = (uint8_t)((u[6] & 0x0f) | 0x40); u[8] = (uint8_t)((u[8] & 0x3f) | 0x80);
        snprintf(c->mdns, sizeof c->mdns, "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x.local",
                 u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]);
        c->mdns_ip = ip;
        pc_add_local(c->pc, ip, c->port, c->mdns);
      }
    }
    c->gathered = 1;
    on_event(c, "gathered", "");
    return NULL;
  }
  if (!strcmp(op, "send")) {
    int on = nn > 1 && n[1] != 0;
    c->sending = on;
    c->ring->mic_muted = nn > 2 && n[2] != 0;
    at_screen(c);
    return NULL;
  }
  if (!strcmp(op, "events")) {
    /* (taken: freed with the next request's reply) */
    /* (MAXEVENTS at most a request, the oldest; the rest the next's) */
    static struct event taken[MAXEVENTS];
    static int ntaken;
    int n = c->nev < MAXEVENTS ? c->nev : MAXEVENTS;
    for (i = 0; i < ntaken; i++) { free(taken[i].kind); free(taken[i].value); }
    ntaken = n;
    for (i = 0; i < n; i++) {
      taken[i] = c->ev[i];
      o->b[2 * i] = taken[i].kind; o->blen[2 * i] = (unsigned)strlen(taken[i].kind);
      o->b[2 * i + 1] = taken[i].value; o->blen[2 * i + 1] = (unsigned)taken[i].len;
    }
    o->nb = 2 * n;
    memmove(c->ev, c->ev + n, sizeof *c->ev * (size_t)(c->nev - n));
    c->nev -= n;
    o->n[0] = c->nev; o->nn = 1;                   /* (more waiting) */
    return NULL;
  }
  if (!strcmp(op, "stats")) {
    struct pc_stats s;
    pc_stats(c->pc, &s);
    o->n[0] = s.sent; o->n[1] = s.received; o->n[2] = s.lost; o->n[3] = s.concealed; o->n[4] = s.connected;
    /* (5 on: the transport's, pc.h's order) */
    o->n[5] = s.requests_sent; o->n[6] = s.responses_received; o->n[7] = s.consent_sent; o->n[8] = s.requests_received;
    o->n[9] = s.responses_sent; o->n[10] = (double)s.bytes_sent; o->n[11] = (double)s.bytes_received;
    o->n[12] = s.dgrams_sent; o->n[13] = s.dgrams_received; o->n[14] = s.rtt_total; o->n[15] = s.rtt_current;
    o->n[16] = s.rtt_count; o->n[17] = s.selected; o->n[18] = s.local_ip; o->n[19] = s.local_port; o->n[20] = s.local_type;
    o->n[21] = s.remote_ip; o->n[22] = s.remote_port; o->n[23] = s.remote_type; o->n[24] = s.srtp_profile; o->n[25] = s.dtls_role;
    o->nn = 26;
    return NULL;
  }
  /* data channels: dc.open [id, channel id (-1), ordered, max_rtx, max_ms,
     negotiated] [label, protocol] -> [handle]; dc.send [id, handle,
     binary] [data] -> [0 or -1, buffered]; dc.buffered [id, handle];
     dc.close [id, handle] */
  if (!strcmp(op, "dc.open")) {
    char label[256] = "", proto[256] = "";
    if (nn < 6) return "rtcd: dc.open's numbers";
    if (nb >= 1) { unsigned k = blen[0] < 255 ? blen[0] : 255; memcpy(label, b[0], k); label[k] = 0; }
    if (nb >= 2) { unsigned k = blen[1] < 255 ? blen[1] : 255; memcpy(proto, b[1], k); proto[k] = 0; }
    o->n[0] = pc_dc_open(c->pc, (int)n[1], label, proto, n[2] != 0, (int)n[3], (int)n[4], n[5] != 0); o->nn = 1;
    return NULL;
  }
  if (!strcmp(op, "dc.send")) {
    if (nn < 3 || nb < 1) return "rtcd: dc.send's arguments";
    o->n[0] = pc_dc_send(c->pc, (int)n[1], n[2] != 0, (const uint8_t *)b[0], (int)blen[0]);
    o->n[1] = (double)pc_dc_buffered(c->pc, (int)n[1]); o->nn = 2;
    return NULL;
  }
  if (!strcmp(op, "dc.buffered")) {
    if (nn < 2) return "rtcd: dc.buffered's handle";
    o->n[0] = (double)pc_dc_buffered(c->pc, (int)n[1]); o->nn = 1;
    return NULL;
  }
  if (!strcmp(op, "dc.close")) {
    if (nn < 2) return "rtcd: dc.close's handle";
    pc_dc_close(c->pc, (int)n[1]);
    return NULL;
  }
  /* another received stream: ring [id] -> [k, token] (its ring lent to
     mediad, the remote track's token); bind [id, k] [mid] */
  if (!strcmp(op, "ring")) {
    int k;
    uint64_t t;
    for (k = 1; k < 8 && c->xr[k].ring; k++) ;
    if (k == 8) return "rtcd: too many received streams";
    c->xr[k].size = (sizeof *c->ring + PAGE - 1) / PAGE * PAGE;
    if (!(c->xr[k].ring = aligned_alloc(PAGE, c->xr[k].size))) return "rtcd: out of memory";
    memset(c->xr[k].ring, 0, c->xr[k].size);
    c->xr[k].ring->magic = RTC_RING_MAGIC;
    c->xr[k].ring->rate = 48000;
    dtls_random(&t, sizeof t);
    c->xr[k].token = (double)(t & ((1ULL << 52) - 1)) + 1;
    if (media_ring(0, c->xr[k].token, c->xr[k].ring, c->xr[k].size) == 0) c->xr[k].lent = 1;
    o->n[0] = k; o->n[1] = c->xr[k].token; o->nn = 2;
    return NULL;
  }
  if (!strcmp(op, "bind")) {
    char mid[33];
    unsigned m;
    if (nn < 2 || nb < 1) return "rtcd: bind's arguments";
    m = blen[0] < 32 ? blen[0] : 32;
    memcpy(mid, b[0], m); mid[m] = 0;
    if (pc_bind_stream(c->pc, (int)n[1], mid) < 0) return "rtcd: no such stream";
    return NULL;
  }
  if (!strcmp(op, "vring")) {
    int k;
    uint64_t t;
    for (k = 0; k < 8 && c->vr[k].ring; k++) ;
    if (k == 8) return "rtcd: too many received video streams";
    c->vr[k].size = (sizeof *c->vr[k].ring + PAGE - 1) / PAGE * PAGE;
    if (!(c->vr[k].ring = aligned_alloc(PAGE, c->vr[k].size))) return "rtcd: out of memory";
    memset(c->vr[k].ring, 0, offsetof(struct rtc_vring, data));
    c->vr[k].ring->magic = RTC_VRING_MAGIC;
    c->vr[k].ring->size = RTC_VRING_BYTES;
    dtls_random(&t, sizeof t);
    c->vr[k].token = (double)(t & ((1ULL << 52) - 1)) + 1;
    if (media_ring(3, c->vr[k].token, c->vr[k].ring, c->vr[k].size) == 0) c->vr[k].lent = 1;
    o->n[0] = k; o->n[1] = c->vr[k].token; o->nn = 2;
    return NULL;
  }
  if (!strcmp(op, "vbind")) {
    char mid[33];
    unsigned m;
    if (nn < 2 || nb < 1) return "rtcd: vbind's arguments";
    m = blen[0] < 32 ? blen[0] : 32;
    memcpy(mid, b[0], m); mid[m] = 0;
    if ((int)n[1] < 0 || (int)n[1] >= 8 || !c->vr[(int)n[1]].ring || pc_bind_video(c->pc, (int)n[1], mid) < 0) return "rtcd: no such video stream";
    return NULL;
  }
  if (!strcmp(op, "vsend")) {
    char mid[33];
    unsigned m;
    int k, on = nn >= 2 && n[1] != 0;
    if (nn < 2 || nb < 1) return "rtcd: vsend's arguments";
    m = blen[0] < 32 ? blen[0] : 32;
    memcpy(mid, b[0], m); mid[m] = 0;
    for (k = 0; k < 4 && !(c->vs[k].ring && !strcmp(c->vs[k].mid, mid)); k++) ;
    if (k == 4) {
      uint64_t t;
      struct mynos_camera_ring * r;
      if (!on) return NULL;
      for (k = 0; k < 4 && c->vs[k].ring; k++) ;
      if (k == 4) return "rtcd: too many video lines sending";
      c->vs[k].size = mynos_camera_ring_bytes(VS_W, VS_H);
      if (!(r = aligned_alloc(PAGE, c->vs[k].size))) return "rtcd: out of memory";
      memset(r, 0, CAMERA_HEADER);
      r->magic = CAMERA_MAGIC;
      r->width = VS_W; r->height = VS_H; r->fps = VS_FPS;
      r->picture = VS_W * VS_H * 3 / 2;
      r->slot = mynos_camera_slot_bytes(VS_W, VS_H);
      c->vs[k].ring = r;
      snprintf(c->vs[k].mid, sizeof c->vs[k].mid, "%s", mid);
      dtls_random(&t, sizeof t);
      c->vs[k].token = (double)(t & ((1ULL << 52) - 1)) + 1;
      if (media_ring(5, c->vs[k].token, r, c->vs[k].size) == 0) c->vs[k].lent = 1;
    }
    c->vs[k].on = on;
    at_screen(c);
    if (on && !enc_running) {
      pthread_t t;
      pthread_attr_t attr;
      pthread_attr_init(&attr);
      pthread_attr_setstacksize(&attr, 1 << 20);
      pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
      if (pthread_create(&t, &attr, enc_thread, NULL) == 0) enc_running = 1;
      pthread_attr_destroy(&attr);
    }
    return NULL;
  }
  if (!strcmp(op, "vtstats")) {
    char mid[33];
    unsigned m;
    struct pc_vtstats st;
    if (nb < 1) return "rtcd: vtstats's arguments";
    m = blen[0] < 32 ? blen[0] : 32;
    memcpy(mid, b[0], m); mid[m] = 0;
    memset(&st, 0, sizeof st);
    if (pc_video_sent_stats(c->pc, mid, &st) < 0) return "rtcd: no such video line";
    o->n[0] = st.ssrc; o->n[1] = st.packets; o->n[2] = (double)st.bytes; o->n[3] = st.frames; o->n[4] = st.keys;
    o->n[5] = st.nacks; o->n[6] = st.plis; o->n[7] = st.firs; o->n[8] = st.retransmitted;
    o->n[9] = VS_W; o->n[10] = VS_H;
    o->nn = 11;
    return NULL;
  }
  if (!strcmp(op, "vstats")) {
    struct pc_vstats st;
    int k = nn >= 2 ? (int)n[1] : -1;
    pc_video_stats(c->pc, k, &st);
    o->n[0] = st.ssrc; o->n[1] = st.packets; o->n[2] = (double)st.bytes; o->n[3] = st.frames; o->n[4] = st.keys;
    o->n[5] = st.lost; o->n[6] = st.nacks; o->n[7] = st.plis; o->n[8] = st.firs; o->n[9] = st.width; o->n[10] = st.height;
    o->n[11] = k >= 0 && k < 8 && c->vr[k].ring ? c->vr[k].ring->dropped : 0;
    o->n[12] = st.packets_lost;
    o->nn = 13;
    return NULL;
  }
  if (!strcmp(op, "close")) { conn_close(c); return NULL; }
  return "unknown operation";
}

/* its description (Ipc.describe): the two requests above, so that a
   program that knows nothing of rtc/1 (the Python library, mynos-r0g0.1;
   a model's tools) can call it */
static const wire_request_doc requests[] = {
  { 0, "call", "(op:S,group:I,numbers:L<F>,blobs:L<S>)", "(numbers:L<F>,blobs:L<S>)",
    "An operation on the group's calls (a page's RTCPeerConnections): new, gather, offer, answer, "
    "remote, candidate, send, events, stats, vring, vbind, vsend, vtstats, vstats, dc.open, dc.send, "
    "dc.buffered, dc.close, close, forget; its numbers and blobs as rtcd.c's head says." },
  { 0, "call_for", "(op:S,group:I,numbers:L<F>,blobs:L<S>,pid:I)", "(numbers:L<F>,blobs:L<S>)",
    "As call, for the process pid (jsd's, for a page's program): taken from the system's only." },
};

static void describe(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, PROTOCOL,
    "Calls (rtcd, in C): WebRTC's peer connections, ICE, DTLS-SRTP, RTP and Opus, their sound "
    "through mediad, for a page's RTCPeerConnection.",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(ch, &w);
}

static void handle(int ch, const char * msg, unsigned int len)
{
  wire_reader r;
  wire_writer w;
  unsigned int n;
  const char * id, * err;
  char op[32];
  double nums[16];
  const char * blobs[4];
  unsigned blen[4];
  long long k, nn, nb;
  int group, i, request;
  struct out o;
  wire_reader_init(&r, msg, len);
  id = wire_get_string(&r, &n);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n) && wire_at_end(&r)) {
    describe(ch);
    return;
  }
  if (r.error || n != strlen(PROTOCOL) || memcmp(id, PROTOCOL, n)) { reply_error(ch, "protocol: rtcd speaks " PROTOCOL); return; }
  request = (int)wire_get_int(&r);                 /* 0 call; 1 call_for: the process it is for, last */
  wire_get_cstring(&r, op, sizeof op);
  group = (int)wire_get_int(&r);
  nn = wire_get_int(&r);
  if (nn < 0 || nn > 16) { reply_error(ch, "rtcd: too many numbers"); return; }
  for (k = 0; k < nn; k++) nums[k] = wire_get_float(&r);
  nb = wire_get_int(&r);
  if (nb < 0 || nb > 4) { reply_error(ch, "rtcd: too many blobs"); return; }
  for (k = 0; k < nb; k++) blobs[k] = wire_get_string(&r, &blen[k]);
  if (request == 1) {
    int who = (int)wire_get_int(&r);
    if (mynos_userOf(asker) == 0) asker = who;     /* (jsd's word is taken: the system's) */
  }
  if (r.error || !wire_at_end(&r)) { reply_error(ch, "malformed request"); return; }
  memset(&o, 0, sizeof o);
  if (!strcmp(op, "send") || !strcmp(op, "vsend")) { int a = mynos_atScreen(); if (a != -2) at = a; }
  pthread_mutex_lock(&lock);
  err = call(group, op, nums, (int)nn, blobs, blen, (int)nb, &o);
  if (err) {
    pthread_mutex_unlock(&lock);
    reply_error(ch, err);
    free(o.owned);
    return;
  }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, o.nn);
  for (i = 0; i < o.nn; i++) wire_put_float(&w, o.n[i]);
  wire_put_int(&w, o.nb);
  for (i = 0; i < o.nb; i++) wire_put_string(&w, o.b[i], o.blen[i]);
  pthread_mutex_unlock(&lock);
  send_reply(ch, &w);
  free(o.owned);
}

int main(void)
{
  int port = mynos_registryRegister(SERVICE), i;
  if (port < 0) {
    mynos_log("rtcd: cannot register (%d)\n", port);
    return 1;
  }
  for (i = 0; i < MAXPC; i++) conns[i].fd = -1;
  mynos_log("rtcd: calls (ICE, DTLS-SRTP, Opus); service %s\n", SERVICE);
  for (;;) {
    mynos_msg_t * m;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 5000) < 0) { mynos_freeChannel(ch); continue; }
    asker = calls_from = mynos_channelPeer(ch);
    handle(ch, m->start, m->size);
    mynos_freeMsg(&m);
  }
  return 0;
}
