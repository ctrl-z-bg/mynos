/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* The event recorder: see trace.h. */

#include "arch.h"
#include "trace.h"
#include "process.h"
#include "kutils.h"
#include "pit.h"
#include "mem/mem.h"
#include "mem/dynalloc.h"
#include "mynos.h"
#include "kstat.h"

#define TRACE_EVENTS 8192

typedef struct {
  uint32_t seq, tsc_lo, tsc_hi;
  ushort16_t kind, pid;
  uint32_t tid;
  int32_t peer, channel;
  uint32_t size, arg;
  ushort16_t ndata, pad;
  ubyte_t data[TRACE_DATA];
} event_t;

int trace_on = 0;
static event_t * events = NULL;
static uint32_t first = 0, count = 0, seq = 0, dropped = 0;

/* One recording at a time, the process's that started it (mynos-kwe): it
   alone stops, reads and frees it, until it ends. Who may watch
   (process.c: the system, the administrators) records everybody; another
   user, the events of its own programs only (doc/decisions/users.md).
   What an ended process left is for who could have recorded it. */
#define EVERYBODY (-1)
static pid_t owner = 0;
static int32_t whose = EVERYBODY;       /* the user recorded */

static int someone_else_owns(void) {
  process_descriptor_t * p;
  if (owner == 0 || owner == CURRPID) return 0;
  p = proc(owner);
  return p != NULL && p->isAlive;
}

/* may the current process have what is recorded? (Asked each time: a
   program may have become another user's, or left the administrators) */
static int mine(void) {
  return events == NULL || mayWatch() || (whose != EVERYBODY && (uint32_t)whose == processTable[currProcess]->user);
}

static int of_user(int pid) {
  process_descriptor_t * p = pid > 0 ? proc(pid) : NULL;
  return p != NULL && p->user == (uint32_t)whose;
}
static uint32_t start_tsc_lo, start_tsc_hi, start_ticks;

extern uint32_t timerTicks;
extern process_descriptor_t * processTable[];
extern uint32_t numProcess;

#define rdtsc arch_cycles

void trace_event(int kind, int pid, int peer, int channel, uint32_t size,
		 uint32_t arg, const void * data, uint32_t n) {
  event_t * e;
  if (events == NULL) return;
  /* (one user's: what its programs do and what is done to them, whose they
     are now. The processes there at the start are what ps says to all. Not
     the interrupts: who was running is not who they are for, and their
     times are another's keys) */
  if (whose != EVERYBODY && kind != TRACE_PROCESS &&
      (kind == TRACE_IRQ || !(of_user(pid) || of_user(peer)))) return;
  if (count == TRACE_EVENTS) { dropped++; return; }
  e = &events[(first + count) % TRACE_EVENTS];
  count++;
  e->seq = seq++;
  rdtsc(&e->tsc_lo, &e->tsc_hi);
  e->kind = kind;
  e->pid = pid;
  e->tid = currThread ? currThread->tid : 0;
  e->peer = peer;
  e->channel = channel;
  e->size = size;
  e->arg = arg;
  if (n > TRACE_DATA) n = TRACE_DATA;
  if (data == NULL) n = 0;
  e->ndata = n;
  e->pad = 0;
  if (n) kmemcpy(e->data, (void *)data, n);
  /* (not what was there: another recording's, the kernel's) */
  if (n < TRACE_DATA) kbzero(e->data + n, TRACE_DATA - n);
}

void trace_setName(char * name, char ** argv) {
  const char * a, * base;
  uint32_t n;
  name[0] = 0;
  if (argv == NULL || argv[0] == NULL) return;
  a = argv[0];
  base = a;
  for (; *a; a++) if (*a == '/') base = a + 1;
  /* a bytecode program: its name */
  if (!kmemcmp((char *)base, "ocamlrun", 9) && argv[1] != NULL) {
    for (a = base = argv[1]; *a; a++) if (*a == '/') base = a + 1;
  }
  for (n = 0; base[n] && base[n] != '.' && n < 15; n++) name[n] = base[n];
  name[n] = 0;
}

static uint32_t strlen16(const char * s) {
  uint32_t n = 0;
  while (n < 16 && s[n]) n++;
  return n;
}

#ifdef __x86_64__
/* PROF (DEBUG, branch prof, mynos-5xe5: not to merge): at each timer tick
   (processor 0's PIT, 1 ms, without the lock; the others' local APIC,
   10 ms), where one process's thread running there was */
#define PROF_N 131072
struct prof { uint32_t tid; uint8_t cpu, user, src, pad; uint64_t rip; };
static struct prof * prof_buf;
static volatile uint32_t prof_n;
static volatile int32_t prof_pid;
#include "mem/regions.h"

void prof_sample(uint64_t rip, uint64_t cs, int src) {
  struct cpu * c = arch_cpu();
  tss_t * t = c->thread;
  uint32_t i;
  if (!prof_pid || !prof_buf || !t || t == c->idle || t->pid != prof_pid) return;
  i = __atomic_fetch_add(&prof_n, 1, __ATOMIC_RELAXED);
  if (i >= PROF_N) return;
  prof_buf[i].tid = t->tid;
  prof_buf[i].cpu = c->id;
  prof_buf[i].user = (cs & 3) == 3;
  prof_buf[i].src = src;
  prof_buf[i].pad = 0;
  prof_buf[i].rip = rip;
}

static int prof_start(int32_t pid) {
  if (!mayWatch()) return MYNOS_ERR_DENY;
  prof_pid = 0;
  if (pid == 0) {
    if (prof_buf) kfree(prof_buf);
    prof_buf = NULL;
    return 0;
  }
  if (!prof_buf) prof_buf = kmalloc(PROF_N * sizeof(struct prof));
  if (!prof_buf) return MYNOS_ERR_FULL;
  prof_n = 0;
  prof_pid = pid;
  return 0;
}

static int prof_read(vaddr_t buf, uint32_t size) {
  uint32_t n = prof_n;
  if (!prof_buf) return 0;
  if (n > PROF_N) n = PROF_N;
  if (n > size / sizeof(struct prof)) n = size / sizeof(struct prof);
  if (n && copy_to_user((void *)buf, prof_buf, n * sizeof(struct prof))) return MYNOS_ERR_INVALID;
  prof_n = 0;
  return n;
}

static int prof_maps(vaddr_t buf, uint32_t size) {
  process_descriptor_t * p = prof_pid ? proc(prof_pid) : NULL;
  region_t * r;
  uint32_t n = 0;
  if (!p || !p->isAlive) return MYNOS_ERR_INVALID;
  for (r = p->regions.first; r && (n + 1) * 12 <= size; r = r->next, n++) {
    uint32_t e[3];
    e[0] = r->bgn; e[1] = r->end; e[2] = r->state | ((uint32_t)r->prot << 16);
    if (copy_to_user((char *)buf + n * 12, e, 12)) return MYNOS_ERR_INVALID;
  }
  return n;
}

static int prof_threads(vaddr_t buf, uint32_t size) {
  process_descriptor_t * p = prof_pid ? proc(prof_pid) : NULL;
  tss_t * t;
  uint32_t n = 0;
  if (!p || !p->isAlive) return MYNOS_ERR_INVALID;
  for (t = p->tss; t && (n + 1) * 40 <= size; t = t->next, n++) {
    uint32_t e[10];
    e[0] = t->tid; e[1] = t->cpuTicks; e[2] = t->ks_enters; e[3] = t->ks_faults;
    kmemcpy(&e[4], &t->ks_lockcyc, 8);
    kmemcpy(&e[6], &t->ks_faultcyc, 8);
    e[8] = e[9] = 0;
    if (copy_to_user((char *)buf + n * 40, e, 40)) return MYNOS_ERR_INVALID;
  }
  return n;
}
#endif

int _mynos_syscall_trace(uint32_t op, vaddr_t arg1, uint32_t arg2) {
  uint32_t i;
  /* (not for who is in a fence) */
  if (op != TRACE_MARK_OP && processTable[currProcess]->confined) return MYNOS_ERR_DENY;
  switch (op) {
  case TRACE_START:
    /* (arg2: that user's only, for the system's recorder, which records
       for others) */
    if (arg2 != 0 && (processTable[currProcess]->user != 0 || arg2 > 0x7fffffff)) return MYNOS_ERR_DENY;
    /* (one user's recording gives way to everybody's, not the reverse) */
    if (someone_else_owns() && !(whose != EVERYBODY && arg2 == 0 && mayWatch())) return MYNOS_ERR_BUSY;
    if (events == NULL) {
      events = kmalloc(TRACE_EVENTS * sizeof(event_t));
      if (events == NULL) return MYNOS_ERR_FULL;
    }
    owner = CURRPID;
    whose = arg2 != 0 ? (int32_t)arg2 : mayWatch() ? EVERYBODY : (int32_t)processTable[currProcess]->user;
    first = count = seq = dropped = 0;
    rdtsc(&start_tsc_lo, &start_tsc_hi);
    start_ticks = timerTicks;
    trace_on = 1;
    /* who is there */
    for (i = 0; i < numProcess; i++) {
      process_descriptor_t * p = processTable[i];
      if (p && p->isAlive)
	trace_event(TRACE_PROCESS, p->pid, p->ppid, -1, 0, 0, p->name,
		    strlen16(p->name));
    }
    return 0;
  case TRACE_STOP:
    if (someone_else_owns() || !mine()) return MYNOS_ERR_DENY;
    trace_on = 0;
    return 0;
  case TRACE_READ: {
    uint32_t n = arg2 < count ? arg2 : count, k;
    if (someone_else_owns() || !mine()) return MYNOS_ERR_DENY;
    if (n == 0) return 0;
    if (!__mem_userArea((void *)arg1, n * sizeof(event_t)))
      return MYNOS_ERR_INVALID;
    for (k = 0; k < n; k++)
      kmemcpy((event_t *)arg1 + k, &events[(first + k) % TRACE_EVENTS],
	      sizeof(event_t));
    first = (first + n) % TRACE_EVENTS;
    count -= n;
    return n;
  }
  case TRACE_INFO: {
    uint32_t * w = (uint32_t *)arg1;
    /* (a program of before says 0: it has room for 9 words) */
    uint32_t words = arg2 >= 10 ? 10 : 9;
    if (!__mem_userArea(w, words * sizeof(uint32_t))) return MYNOS_ERR_INVALID;
    w[0] = trace_on;
    w[1] = mine() ? count : 0;          /* (how much others say to each other) */
    w[2] = mine() ? dropped : 0;
    w[3] = start_tsc_lo;
    w[4] = start_tsc_hi;
    w[5] = USER_TICKS(start_ticks);
    rdtsc(&w[6], &w[7]);
    w[8] = USER_TICKS(timerTicks);
    if (words == 10) w[9] = timer_cycles() * (PIT_FREQ / 100) / 10;   /* kHz */
    return 0;
  }
  case TRACE_MARK_OP: {
    char label[TRACE_DATA];
    if (!trace_on) return 0;
    if (arg2 > TRACE_DATA) arg2 = TRACE_DATA;
    if (copy_from_user(label, (void *)arg1, arg2)) return MYNOS_ERR_INVALID;
    trace_event(TRACE_MARK, processTable[currProcess]->pid, -1, -1, 0, 0, label, arg2);
    return 0;
  }
  case TRACE_COUNTERS: {
    static struct kstat k;              /* (under the big lock) */
    uint32_t n = arg2 < sizeof kstat ? arg2 : sizeof kstat;
    kstat.size = sizeof kstat;
    kstat.ncpus = ncpus;
    kstat.cycles = kstat_now();
    kstat.ticks = timerTicks;
    kmemcpy(&k, &kstat, sizeof k);
    /* the processors idling now: their idle time until now */
    for (i = 0; i < ncpus && i < KSTAT_CPUS; i++)
      if (cpus[i].thread == cpus[i].idle && k.cpu[i].idle_since)
        k.cpu[i].idle_cycles += k.cycles - k.cpu[i].idle_since;
    if (n && copy_to_user((void *)arg1, &k, n)) return MYNOS_ERR_INVALID;
    return sizeof kstat;
  }
#ifdef __x86_64__
  case TRACE_PROF_START:
    return prof_start(arg2);
  case TRACE_PROF_READ:
    return prof_read(arg1, arg2);
  case TRACE_PROF_MAPS:
    return prof_maps(arg1, arg2);
  case TRACE_PROF_THREADS:
    return prof_threads(arg1, arg2);
#endif
  case TRACE_FREE_BUFFER:
    if (someone_else_owns() || !mine()) return MYNOS_ERR_DENY;
    owner = 0;
    trace_on = 0;
    if (events) kfree(events);
    events = NULL;
    count = 0;
    return 0;
  }
  return MYNOS_ERR_INVALID;
}

/* the page faults resolved (native 36, mynos-0ho): a process's (pid), or
   the system's since boot (pid 0), as two words, allocated on use and
   copy-on-write */
extern uint32_t mem_faultsAlloc, mem_faultsCow;
int _mynos_syscall_faults(int32_t pid, vaddr_t buf) {
  uint32_t e[2];
  if (pid == 0) {
    e[0] = mem_faultsAlloc;
    e[1] = mem_faultsCow;
  } else {
    process_descriptor_t * p = pid > 0 ? processTable[PSLOT(pid)] : NULL;
    if (p == NULL || !p->isAlive || p->pid != (pid_t)pid) return MYNOS_ERR_INVALID;
    e[0] = p->faultsAlloc;
    e[1] = p->faultsCow;
  }
  if (copy_to_user((char *)buf, e, sizeof e)) return MYNOS_ERR_INVALID;
  return 0;
}

/* a process's statistics (native 38, sysmonitor): 6 words, its CPU
   ticks, page faults allocated on use and copy-on-write, pages in memory,
   threads, and the clock's ticks since boot. pid 0: the kernel, whose
   ticks are the idle time, and its pages are all those of the RAM. */
extern uint32_t __OS_residentPages(process_descriptor_t * p);
extern uint32_t __total_phy_pages;
int _mynos_syscall_procstat(int32_t pid, vaddr_t buf) {
  uint32_t e[6];
  process_descriptor_t * p = pid >= 0 ? processTable[PSLOT(pid)] : NULL;
  if (p == NULL || !p->isAlive || p->pid != (pid_t)pid) return MYNOS_ERR_INVALID;
  e[0] = USER_TICKS(p->cpuTicks);
  e[1] = p->faultsAlloc;
  e[2] = p->faultsCow;
  e[3] = pid == 0 ? __total_phy_pages : __OS_residentPages(p);
  e[4] = p->numThreads;
  e[5] = USER_TICKS(timerTicks);
  if (copy_to_user((char *)buf, e, sizeof e)) return MYNOS_ERR_INVALID;
  return 0;
}

/* a process's threads (native 41): their ids, their processor time (the
   timer's ticks that found them running, in ms) and their names */
int _mynos_syscall_threads(int32_t pid, vaddr_t buf, uint32_t max) {
  process_descriptor_t * p = pid >= 0 ? processTable[PSLOT(pid)] : NULL;
  tss_t * t;
  uint32_t n = 0;
  if (p == NULL || !p->isAlive || p->pid != (pid_t)pid) return MYNOS_ERR_INVALID;
  for (t = p->tss; t && n < max; t = t->next) {
    uint32_t e[THREAD_ENTRY / 4];
    e[0] = (uint32_t)t->tid;
    e[1] = t->cpuTicks * ONE_TICK_TIME;   /* (ms; no 64-bit division on the i386) */
    kmemcpy(&e[2], t->name, 16);
    if (copy_to_user((char *)buf + n * THREAD_ENTRY, e, THREAD_ENTRY))
      return MYNOS_ERR_INVALID;
    n++;
  }
  return n;
}

/* the caller's thread names itself (native 42): what threads, ps and a
   program's own measurements show (Linux's PR_SET_NAME, its 15 bytes) */
int _mynos_syscall_threadName(vaddr_t name, uint32_t len) {
  char b[16];
  kbzero(b, sizeof b);
  if (len > 15) len = 15;
  if (len && copy_from_user(b, (const void *)name, len)) return MYNOS_ERR_INVALID;
  b[len] = 0;
  kmemcpy(currThread->name, b, 16);
  return 0;
}

int _mynos_syscall_processes(vaddr_t buf, uint32_t max) {
  uint32_t i, n = 0;
  for (i = 0; i < numProcess && n < max; i++) {
    process_descriptor_t * p = processTable[i];
    uint32_t e[PROCESS_ENTRY / 4];
    if (p == NULL || !p->isAlive) continue;
    e[0] = p->pid;
    e[1] = p->ppid;
    e[2] = p->privileges | (p->bytecode ? MYNOS_PROC_BYTECODE : 0) |
      (p->stopped ? MYNOS_PROC_STOPPED : 0);
    e[3] = p->numThreads;
    kmemcpy(&e[4], p->name, 16);
    if (copy_to_user((char *)buf + n * PROCESS_ENTRY, e, PROCESS_ENTRY))
      return MYNOS_ERR_INVALID;
    n++;
  }
  return n;
}

