/* rtc_ring.h: the sound between rtcd and mediad, for a peer connection
   (doc/decisions/webrtc.md, choice 2): one block of memory, rtcd's, lent to
   mediad (shared, as mynos_sound.h's rings are); two rings in it of mono
   48 kHz 16-bit samples, each with one writer and one reader:
   - out: the microphone's, mediad writes (while rtcd wants them), rtcd reads;
   - in: the remote track's, rtcd writes (its jitter buffer's), mediad reads
     (a MediaStreamAudioSourceNode of the remote track).
   A position is a count of samples since the start, modulo 2^32. */
#ifndef RTC_RING_H
#define RTC_RING_H

#include <stdint.h>

#define RTC_RING_MAGIC 0x52544331u            /* "RTC1" */
#define RTC_RING_SAMPLES 24000                 /* half a second each */

struct rtc_half { uint32_t w, r; int16_t s[RTC_RING_SAMPLES]; };
struct rtc_ring {
  uint32_t magic, rate;
  uint32_t want_mic;                           /* rtcd: a track sends the microphone */
  uint32_t mic_muted;                          /* (rtcd's: the track disabled) */
  struct rtc_half out, in;
};

static inline uint32_t rtc_held(struct rtc_half * h)
{
  return __atomic_load_n(&h->w, __ATOMIC_ACQUIRE) - __atomic_load_n(&h->r, __ATOMIC_ACQUIRE);
}

/* (the writer's) up to n samples: how many fit */
static inline uint32_t rtc_write(struct rtc_half * h, const int16_t * pcm, uint32_t n)
{
  uint32_t w = h->w, room = RTC_RING_SAMPLES - (w - __atomic_load_n(&h->r, __ATOMIC_ACQUIRE)), i;
  if (n > room) n = room;
  for (i = 0; i < n; i++) h->s[(w + i) % RTC_RING_SAMPLES] = pcm[i];
  __atomic_store_n(&h->w, w + n, __ATOMIC_RELEASE);
  return n;
}

/* (the reader's) up to n samples: how many there were */
static inline uint32_t rtc_read(struct rtc_half * h, int16_t * pcm, uint32_t n)
{
  uint32_t r = h->r, held = __atomic_load_n(&h->w, __ATOMIC_ACQUIRE) - r, i;
  if (n > held) n = held;
  for (i = 0; i < n; i++) pcm[i] = h->s[(r + i) % RTC_RING_SAMPLES];
  __atomic_store_n(&h->r, r + n, __ATOMIC_RELEASE);
  return n;
}

#endif
