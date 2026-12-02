/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* heap: malloc and IPC on several processors at once (mynos-m1hr: musl's
   malloc found its heap inconsistent, in Ariadne and netd, with four
   processors only). For a while, threads of one process
   - allocate blocks of every small size, fill them, check them and free
     them, some freed by another thread (through a list under a mutex);
   - send messages to a server (a child process), long ones from heap
     buffers (the kernel lends their pages, copy-on-write) and short
     ones, and check its short replies (a checksum);
   any block that changed under its owner, any reply that does not match,
   is a failure. On one processor the same runs pass.
     heap [SECONDS [WORKERS [CLIENTS [POOL [KINDS]]]]]   (20 4 2 1 0)
   POOL 0: no block freed by another thread; KINDS 1: short messages
   only (copied), 2: long ones only (pages lent), 0: both */

#include <mynos.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>

#define MAXW 8
#define MAXC 4
#define OWN 64
#define POOL 256

static volatile int stop;
static int port;
static int failures;
static int workers = 4, clients = 2, use_pool = 1, kinds = 0;
static long rounds[MAXW + MAXC];

static pthread_mutex_t pool_lock = PTHREAD_MUTEX_INITIALIZER;
static void * pool[POOL];
static int npool;

static unsigned rnd(unsigned * s) { *s = *s * 1103515245u + 12345u; return *s >> 8; }

struct blk { unsigned size, tag; unsigned char data[]; };

static struct blk * make(unsigned size, unsigned tag) {
  struct blk * b = malloc(sizeof *b + size);
  if (b == NULL) { printf("heap: FAIL out of memory\n"); exit(1); }
  b->size = size; b->tag = tag;
  memset(b->data, tag & 0xFF, size);
  return b;
}

static void bad(const char * what, const void * p, unsigned a, unsigned b) {
  printf("heap: FAIL %s (%p: %x, %x)\n", what, p, a, b);
  fflush(stdout);
  __atomic_add_fetch(&failures, 1, __ATOMIC_SEQ_CST);
}

/* musl's mallocng: a slot's header, the 4 bytes before it; free() makes
   p[-3] 255 (and the offset 0): a block in use with that header lost
   the header malloc wrote (mynos-m1hr). Reported, then freed: musl
   stops the process there, the kernel prints its last copy-on-write
   faults */
static void header(struct blk * b, const char * what) {
  unsigned char * p = (unsigned char *)b;
  if (p[-3] == 255) {
    printf("heap: FAIL %s: the header of %p reads freed (%02x %02x %02x %02x), its page %p\n",
           what, (void *)p, p[-4], p[-3], p[-2], p[-1], (void *)((unsigned long)p & ~0xFFFUL));
    fflush(stdout);
    __atomic_add_fetch(&failures, 1, __ATOMIC_SEQ_CST);
  }
}

static void check(struct blk * b, const char * what) {
  unsigned i;
  header(b, what);
  if (b->size >= 4096) { bad(what, b, b->size, b->tag); return; }
  for (i = 0; i < b->size; i++)
    if (b->data[i] != (b->tag & 0xFF)) { bad(what, b, i, b->data[i]); return; }
}

static void * worker(void * arg) {
  int id = (int)(long)arg;
  unsigned s = 7919u * (id + 1);
  struct blk * mine[OWN] = { 0 };
  int i;
  while (!stop) {
    i = rnd(&s) % OWN;
    if (mine[i]) {
      check(mine[i], "a block of its own changed");
      if (use_pool && rnd(&s) % 4 == 0) {  /* another thread frees it */
        pthread_mutex_lock(&pool_lock);
        if (npool < POOL) { pool[npool++] = mine[i]; mine[i] = NULL; }
        pthread_mutex_unlock(&pool_lock);
      }
      if (mine[i]) { free(mine[i]); mine[i] = NULL; }
    } else
      mine[i] = make(rnd(&s) % 120, ((unsigned)id << 24) | (rnd(&s) & 0xFFFFFF));
    if (rnd(&s) % 8 == 0) {
      struct blk * b = NULL;
      pthread_mutex_lock(&pool_lock);
      if (npool > 0) b = pool[--npool];
      pthread_mutex_unlock(&pool_lock);
      if (b) { check(b, "a block another thread gave changed"); free(b); }
    }
    rounds[id]++;
  }
  for (i = 0; i < OWN; i++) if (mine[i]) { check(mine[i], "a block of its own changed"); free(mine[i]); }
  return NULL;
}

static unsigned checksum(const unsigned char * p, unsigned n) {
  unsigned h = 2166136261u, i;
  for (i = 0; i < n; i++) h = (h ^ p[i]) * 16777619u;
  return h;
}

static void * client(void * arg) {
  int id = (int)(long)arg;
  unsigned s = 104729u * (id + 1);
  while (!stop) {
    /* a short message one time in four, else up to 5 pages */
    int shortmsg = kinds == 1 || (kinds == 0 && rnd(&s) % 4 == 0);
    unsigned len = shortmsg ? 1 + rnd(&s) % MYNOS_SHORT_MESSAGE_SIZE : MYNOS_SHORT_MESSAGE_SIZE + 1 + rnd(&s) % 20000;
    unsigned char * buf = malloc(len);
    unsigned i, sum, got;
    mynos_msg_t * m;
    int ch;
    if (buf == NULL) { printf("heap: FAIL out of memory\n"); exit(1); }
    for (i = 0; i < len; i++) buf[i] = (unsigned char)rnd(&s);
    sum = checksum(buf, len);
    ch = mynos_connectToPort(port);
    if (ch < 0) { free(buf); mynos_sleep(1000); continue; }
    if (mynos_send(ch, buf, len, 0) < 0) { bad("send", buf, len, 0); free(buf); mynos_freeChannel(ch); continue; }
    free(buf);
    if (mynos_recv(ch, &m, 0, 5000) < 0) { bad("no reply", NULL, len, 0); mynos_freeChannel(ch); continue; }
    if (m->size != 4) bad("a reply's size", m->start, m->size, 4);
    else { memcpy(&got, m->start, 4); if (got != sum) bad("a reply's checksum", m->start, got, sum); }
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
    rounds[MAXW + id]++;
  }
  return NULL;
}

/* the child: each message's checksum, as a short reply */
static void serve(void) {
  for (;;) {
    mynos_msg_t * m;
    unsigned sum;
    int ch = mynos_listenPort(port);
    if (ch < 0) { mynos_sleep(1000); continue; }
    if (mynos_recv(ch, &m, 0, 0) < 0) { mynos_freeChannel(ch); continue; }
    sum = checksum(m->start, m->size);
    mynos_send(ch, &sum, 4, 0);
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
  }
}

int main(int argc, char ** argv) {
  int seconds = argc > 1 ? atoi(argv[1]) : 20;
  pthread_t t[MAXW + MAXC];
  long total = 0, sent = 0;
  int i, child = 0;
  if (argc > 2) workers = atoi(argv[2]);
  if (argc > 3) clients = atoi(argv[3]);
  if (argc > 4) use_pool = atoi(argv[4]);
  if (argc > 5) kinds = atoi(argv[5]);
  if (workers > MAXW) workers = MAXW;
  if (clients > MAXC) clients = MAXC;
  printf("heap: %d workers%s, %d clients, %d s\n", workers, use_pool ? " (blocks freed by others too)" : "", clients, seconds);
  fflush(stdout);
  if (clients > 0) {
    port = mynos_allocPort();
    if (port < 0) { printf("heap: FAIL no port (%d)\n", port); return 1; }
    child = fork();
    if (child == 0) { serve(); return 0; }
    if (child < 0 || mynos_changePortOwner(port, child) < 0) { printf("heap: FAIL no server\n"); return 1; }
  }
  for (i = 0; i < workers; i++) pthread_create(&t[i], NULL, worker, (void *)(long)i);
  for (i = 0; i < clients; i++) pthread_create(&t[MAXW + i], NULL, client, (void *)(long)i);
  mynos_sleep((unsigned long)seconds * 1000 * 1000);
  stop = 1;
  for (i = 0; i < workers; i++) { pthread_join(t[i], NULL); total += rounds[i]; }
  for (i = 0; i < clients; i++) { pthread_join(t[MAXW + i], NULL); sent += rounds[MAXW + i]; }
  if (child > 0) kill(child, 9);
  printf("heap: %ld rounds, %ld messages in %d s\n", total, sent, seconds);
  if (failures == 0 && (clients == 0 || sent > 0)) printf("heap: all checks passed\n");
  else printf("heap: %d failures\n", failures);
  fflush(stdout);
  return failures != 0;
}
