/* rtc_vring.h: a received video track's frames between rtcd and mediad
   (doc/decisions/webrtc.md, choice 12): one block of memory, rtcd's, lent
   to mediad (shared, as rtc_ring.h's), a ring of whole encoded frames
   (VP8's, rebuilt from their RTP packets), one writer (rtcd) and one
   reader (mediad's session that shows them, a <video>'s).

   A frame: a header of three words (its length in bytes, its RTP
   timestamp, its flags: RTC_VKEY a key frame), then its bytes, padded to
   a multiple of 4. One that would not fit before the ring's end: a word
   RTC_VSKIP there, the frame from the start. w and r count bytes since
   the start, modulo 2^32.

   rtcd writes only while mediad reads (reading), from a key frame: when
   reading starts (want_key) or a frame is lost (a packet not recovered,
   the ring full), it asks the sender for one (FIR, PLI) and drops the
   frames until it comes. */
#ifndef RTC_VRING_H
#define RTC_VRING_H

#include <stdint.h>
#include <string.h>

#define RTC_VRING_MAGIC 0x52545631u            /* "RTV1" */
#define RTC_VRING_BYTES (1u << 20)             /* a megabyte: key frames of 1080p */
#define RTC_VKEY 1u
#define RTC_VSKIP 0xFFFFFFFFu

struct rtc_vring {
  uint32_t magic, size;
  uint32_t w, r;
  uint32_t reading;                            /* (mediad's) a session reads it */
  uint32_t want_key;                           /* (mediad's) from a key frame, please */
  /* (rtcd's, for getStats and the trace) */
  uint32_t frames, keys, dropped, width, height, key_requests;
  uint8_t data[RTC_VRING_BYTES];
};

static inline uint32_t rtc_vpad(uint32_t n) { return (n + 3) & ~3u; }

/* (the writer's) a frame: 0, or -1 if it does not fit (dropped) */
static inline int rtc_vwrite(struct rtc_vring * v, const uint8_t * f, uint32_t n, uint32_t ts, uint32_t flags)
{
  uint32_t w = v->w, r = __atomic_load_n(&v->r, __ATOMIC_ACQUIRE), at = w % RTC_VRING_BYTES;
  uint32_t need = 12 + rtc_vpad(n), tail = RTC_VRING_BYTES - at, skip = tail < need ? tail : 0;
  uint32_t h[3];
  if (need > RTC_VRING_BYTES / 2 || RTC_VRING_BYTES - (w - r) < skip + need) return -1;
  if (skip) { h[0] = RTC_VSKIP; memcpy(v->data + at, h, 4); w += skip; at = 0; }
  h[0] = n; h[1] = ts; h[2] = flags;
  memcpy(v->data + at, h, 12);
  memcpy(v->data + at + 12, f, n);
  __atomic_store_n(&v->w, w + need, __ATOMIC_RELEASE);
  return 0;
}

/* (the reader's) the next frame: its length (*f in the ring, valid until
   rtc_vnext), or -1 if none */
static inline int rtc_vpeek(struct rtc_vring * v, const uint8_t ** f, uint32_t * ts, uint32_t * flags)
{
  uint32_t r = v->r, w = __atomic_load_n(&v->w, __ATOMIC_ACQUIRE), at, h[3];
  if (r == w) return -1;
  at = r % RTC_VRING_BYTES;
  memcpy(h, v->data + at, 4);
  if (h[0] == RTC_VSKIP) {
    r += RTC_VRING_BYTES - at;
    __atomic_store_n(&v->r, r, __ATOMIC_RELEASE);
    if (r == w) return -1;
    at = 0;
  }
  memcpy(h, v->data + at, 12);
  if (h[0] > RTC_VRING_BYTES / 2) return -1;
  *f = v->data + at + 12;
  *ts = h[1];
  *flags = h[2];
  return (int)h[0];
}

static inline void rtc_vnext(struct rtc_vring * v, uint32_t n)
{
  __atomic_store_n(&v->r, v->r + 12 + rtc_vpad(n), __ATOMIC_RELEASE);
}

/* (the reader's) all frames held dropped */
static inline void rtc_vflush(struct rtc_vring * v)
{
  __atomic_store_n(&v->r, __atomic_load_n(&v->w, __ATOMIC_ACQUIRE), __ATOMIC_RELEASE);
}

#endif
