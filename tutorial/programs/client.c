/*
 * client: the client of step 8. It records the kernel's trace while it
 * connects to echo's port 5, sends a short message and a long one, and
 * leaves; then it reads the recording and prints it as a timeline.
 *
 * build: -lmynos
 */

#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <mynos.h>

#define PORT 5

/* the kernel's event (trace.c), 96 bytes */
typedef struct {
  unsigned int seq, tsc_lo, tsc_hi;
  unsigned short kind, pid;
  unsigned int tid;
  int peer, channel;
  unsigned int size, arg;
  unsigned short ndata, pad;
  unsigned char data[56];
} event_t;

static const char * kinds[] = { "?", "is there", "spawns", "exits",
  "connects to", "sends to", "receives from", "frees, with", "irq",
  "mark", "fault", "page" };

static char names[64][16];
static event_t ev[256];
static char big[3 * 4096];

static const char * name(int pid) {
  return pid > 0 && pid < 64 && names[pid][0] ? names[pid] : "?";
}

static void nap(int ms) {
  struct timespec t = { 0, ms * 1000000 };
  nanosleep(&t, NULL);
}

static void timeline(void) {
  unsigned int info[9];
  unsigned long long t0, cycles;
  int n, i, k;

  mynos_trace(MYNOS_TRACE_INFO, info, 0);
  t0 = ((unsigned long long)info[4] << 32) | info[3];
  /* the time stamp counter's cycles per ms, from the ticks (10 ms each) */
  cycles = ((((unsigned long long)info[7] << 32) | info[6]) - t0) /
    ((info[8] - info[5]) * 10 + 1);
  n = mynos_trace(MYNOS_TRACE_READ, ev, 256);
  for (i = 0; i < n; i++)
    if (ev[i].kind == 1 && ev[i].pid < 64)
      memcpy(names[ev[i].pid], ev[i].data, ev[i].ndata < 15 ? ev[i].ndata : 15);

  printf("client: the recording, %d events\n", n);
  for (i = 0; i < n; i++) {
    event_t * e = &ev[i];
    unsigned long long t = (((unsigned long long)e->tsc_hi << 32) | e->tsc_lo) - t0;
    if (e->kind == 1) continue;
    printf("%8llu us  %-7s %-14s", t * 1000 / cycles, name(e->pid),
           e->kind < 12 ? kinds[e->kind] : "?");
    if (e->peer > 0) printf(" %-7s", name(e->peer));
    if (e->kind == 4) printf(" port %u, end %d", e->arg, e->channel);
    else if (e->channel >= 0) printf(" end %d", e->channel);
    if (e->kind == 5 || e->kind == 6) printf(", %u bytes", e->size);
    if (e->kind == 5 && e->ndata) {
      printf(": \"");
      for (k = 0; k < e->ndata && k < 12; k++) putchar(e->data[k]);
      printf("%s\"", e->ndata > 12 ? "..." : "");
    }
    if (e->kind == 3) printf(" status %u", e->arg);
    printf("\n");
  }
}

int main(void) {
  mynos_msg_t * m;
  int c;

  mynos_trace(MYNOS_TRACE_START, 0, 0);
  while ((c = mynos_connectToPort(PORT)) < 0)   /* echo not there yet */
    nap(1);
  printf("client: pid %d, connected to port %d: my end is %d\n",
         getpid(), PORT, c);

  mynos_send(c, "hello", 5, 0);                 /* short: copied */
  mynos_recv(c, &m, 0, 0);
  printf("client: echo said \"%.*s\"\n", (int)m->size, (char *)m->start);
  mynos_freeMsg(&m);

  memset(big, 'x', sizeof big);                 /* long: pages mapped */
  memcpy(big, "a long one", 10);
  mynos_send(c, big, sizeof big, 0);
  mynos_recv(c, &m, 0, 0);
  printf("client: echo sent back %u bytes at 0x%x: \"%.10s...\"\n",
         m->size, (unsigned)m->start, (char *)m->start);
  mynos_freeMsg(&m);

  mynos_freeChannel(c);
  nap(20);                                      /* echo's end, recorded */
  mynos_trace(MYNOS_TRACE_STOP, 0, 0);
  timeline();
  return 0;
}
