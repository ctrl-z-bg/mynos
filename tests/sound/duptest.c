/* duptest: soundd's duplex stream measured (sound.md's 9, mynos-nxp9.2):
   opened at a period, its input given back as its output (a loopback) for
   some seconds; then the periods, the xruns, the round trip, and how late
   the wakes came (the gap between two, against a period's time).

     duptest [PERIOD] [SECONDS]           (256, 10) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <mynos.h>
#include <mynos_sound.h>

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }

int main(int argc, char ** argv)
{
  int period = argc > 1 ? atoi(argv[1]) : 256, seconds = argc > 2 ? atoi(argv[2]) : 10;
  mynos_sound_duplex d;
  char why[128];
  double t0, last, worst = 0, sum = 0, rms = 0;
  unsigned int seen = 0, wakes = 0, late = 0, behind = 0, lost = 0;
  if (mynos_sound_duplex_open(&d, period, why, sizeof why) < 0) {
    printf("duptest: no duplex stream: %s\n", why[0] ? why : "refused");
    return 1;
  }
  double per = (double)period / d.h->rate;
  printf("duptest: period %d frames (%.2f ms) at %u Hz, round trip %u frames (%.1f ms)\n",
         period, per * 1e3, d.h->rate, d.h->round_trip, d.h->round_trip * 1e3 / d.h->rate);
  t0 = last = now();
  while (now() - t0 < seconds) {
    int k = mynos_sound_duplex_wait(&d);
    double t = now(), gap = t - last;
    if (k < 0) { printf("duptest: the stream ended\n"); break; }
    last = t;
    if (wakes > 4) { if (gap > worst) worst = gap; sum += gap; if (gap > 2 * per) late++; }
    wakes++;
    if ((unsigned int)k - seen > behind) behind = (unsigned int)k - seen;
    if ((unsigned int)k - seen > d.h->slots - d.h->lead - 1) {   /* (its slots written over: lost) */
      lost += (unsigned int)k - seen - (d.h->slots - d.h->lead - 1);
      seen = (unsigned int)k - (d.h->slots - d.h->lead - 1);
    }
    for (; seen < (unsigned int)k; seen++) {
      const float * in = mynos_sound_duplex_input(&d, seen);
      float * out = mynos_sound_duplex_output(&d, seen);
      for (int f = 0; f < 2 * period; f++) { out[f] = in[f]; rms += in[f] * in[f]; }
      mynos_sound_duplex_answer(&d, seen);
    }
  }
  printf("duptest: %u periods in %.1f s, %u wakes, %u xruns (lead %u: round trip %.1f ms), wake gap mean %.2f ms worst %.2f ms, %u late (> 2 periods), input rms %.4f; %u periods behind at most, %u lost\n",
         seen, now() - t0, wakes, d.h->xruns, d.h->lead, d.h->round_trip * 1e3 / d.h->rate, wakes > 5 ? sum / (wakes - 5) * 1e3 : 0., worst * 1e3, late,
         seen ? __builtin_sqrt(rms / (seen * 2.0 * period)) : 0., behind, lost);
  mynos_sound_duplex_close(&d);
  return 0;
}
