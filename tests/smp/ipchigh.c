/*
  ipchigh: messages sent from memory above 4 GB, across it and below it
  (mynos-85zk.13): the receiver gets their bytes where the message says they
  are. The kernel made the receiver's address with a page's address 32 bits
  wide: from above 4 GB it was as many times 4 GB too far, and the receiver
  was killed reading it. On the i386, from below only.

  Run by tools/run-tests.sh (sec_smp): "ipchigh: ok, N messages".
*/
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <mynos.h>

#define AREA (1UL << 20)
static const unsigned sizes[] = { 3, 2000, 4096, 5000, 300000 };
static const unsigned places[] = { 0, 1, 0x9E0, 4095 };

static unsigned char byte(unsigned long i, unsigned n) { return (unsigned char)(i * 31 + (i >> 8) + n); }

/* the receiver: each message looked at, how many bytes are wrong said back */
static void receiver(int port)
{
  unsigned n;
  for (n = 0; ; n++) {
    mynos_msg_t * m = NULL;
    unsigned i, wrong = 0;
    int ch = mynos_listenPort(port);
    if (ch < 0 || mynos_recv(ch, &m, 0, 10000) < 0) { printf("ipchigh: FAIL: nothing received\n"); fflush(stdout); for (;;) pause(); }
    for (i = 0; i < m->size; i++) if (((unsigned char *)m->start)[i] != byte(i, n)) wrong++;
    mynos_freeMsg(&m);
    mynos_send(ch, &wrong, sizeof wrong, 0);
    mynos_freeChannel(ch);
  }
}

int main(void)
{
  unsigned long at[4] = { 0 };
  unsigned a, s, p, n = 0, areas = 1;
  int port = mynos_allocPort(), bad = 0;
  if (fork() != 0) receiver(port);          /* (the port's owner listens) */
#if __SIZEOF_LONG__ == 8                    /* across 4 GB, above it, far above */
  at[1] = (1UL << 32) - AREA / 8;
  at[2] = (1UL << 32) + (7UL << 24);
  at[3] = (21UL << 32) + (5UL << 28);
  areas = 4;
#endif
  for (a = 0; a < areas && !bad; a++) {
    char * m = mmap((void *)at[a], AREA, PROT_READ | PROT_WRITE,
                    MAP_PRIVATE | MAP_ANONYMOUS | (at[a] ? MAP_FIXED_NOREPLACE : 0), -1, 0);
    if (m == MAP_FAILED || (at[a] && m != (char *)at[a])) { printf("ipchigh: no memory at %#lx\n", at[a]); bad = 1; break; }
    for (s = 0; s < sizeof sizes / sizeof *sizes && !bad; s++)
      for (p = 0; p < sizeof places / sizeof *places && !bad; p++, n++) {
        mynos_msg_t * r = NULL;
        unsigned i, wrong = ~0u;
        int ch;
        for (i = 0; i < sizes[s]; i++) m[places[p] + i] = byte(i, n);
        ch = mynos_connectToPort(port);
        if (ch < 0 || mynos_send(ch, m + places[p], sizes[s], 0) < 0 || mynos_recv(ch, &r, 0, 10000) < 0)
          { printf("ipchigh: FAIL: no answer to %u bytes from %p\n", sizes[s], (void *)(m + places[p])); bad = 1; break; }
        memcpy(&wrong, r->start, sizeof wrong);
        mynos_freeMsg(&r);
        mynos_freeChannel(ch);
        if (wrong) { printf("ipchigh: FAIL: %u bytes wrong of %u from %p\n", wrong, sizes[s], (void *)(m + places[p])); bad = 1; }
      }
    munmap(m, AREA);
  }
  if (!bad) printf("ipchigh: ok, %u messages\n", n);
  fflush(stdout);
  for (;;) pause();
}
