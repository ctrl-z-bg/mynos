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
 * usage.h: what a service that owns an engine of the GPU's says of it: does
 * it work, how busy, for whom, and who was refused (mynos-64qu;
 * doc/decisions/gpu.md, "gputop"). One answer for all of them, so that
 * gputop knows no hardware: gpu/1's request 8 (gpud: 3D, copies) and
 * decode/1's request 9 (the video decoders: gpud's, vchiqd, hevcd):
 *
 *   usage U -> (now_us:I, device:S,
 *     engines:L<(name:S, state:I, note:S, busy_us:I)>,
 *     users:L<(pid:I, for:I, engine:I, what:S, busy_us:I, jobs:I, lost:I, memory:I)>,
 *     refused:L<(ago_s:I, pid:I, for:I, name:S, why:S)>)
 *
 * The times only grow: a share is the difference of two answers, over
 * now_us's. busy_us -1: not known (a firmware's engine). A user is a
 * process that has the engine open now (engine: its place in the list);
 * for: the process it works for (mediad's client), 0: itself. jobs: drawings,
 * or pictures.
 *
 * Included by each service's file that answers: its refusals are its own.
 */
#ifndef USAGE_H
#define USAGE_H

#include <stdio.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>

#define USAGE_SHAPE "(now_us:I,device:S,engines:L<(name:S,state:I,note:S,busy_us:I)>," \
  "users:L<(pid:I,for:I,engine:I,what:S,busy_us:I,jobs:I,lost:I,memory:I)>," \
  "refused:L<(ago_s:I,pid:I,for:I,name:S,why:S)>)"
#define USAGE_DOC "The engines (state: 0 works, 1 off, 2 does not work, 3 not tried yet; busy_us: its time at work so " \
  "far, -1 not known), the processes that have one open (for: whom it works for, 0 itself), and those refused lately."

enum { USAGE_WORKS, USAGE_OFF, USAGE_BROKEN, USAGE_UNTRIED };

#define USAGE_REFUSALS 8
static struct { long long at; int pid, whom; char name[32], why[120]; } usage_no[USAGE_REFUSALS];
static int usage_nno;                     /* (so far; the last ones are kept) */
static pthread_mutex_t usage_lk = PTHREAD_MUTEX_INITIALIZER;

static inline long long usage_now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

/* a process's name, or "" (it may be gone when somebody asks: taken now) */
static inline void usage_name(int pid, char * out, size_t n)
{
  static mynos_process_t p[256];            /* (usage_lk held) */
  int i, k = mynos_processes(p, 256);
  *out = 0;
  for (i = 0; i < k && i < 256; i++) if ((int)p[i].pid == pid) { snprintf(out, n, "%.*s", (int)sizeof p[i].name, p[i].name); return; }
}

/* pid (for whom, or 0) refused the engine, why; the same again: once */
static inline void usage_refused(int pid, int whom, const char * why)
{
  int k;
  pthread_mutex_lock(&usage_lk);
  k = (usage_nno + USAGE_REFUSALS - 1) % USAGE_REFUSALS;
  if (!usage_nno || usage_no[k].pid != pid || usage_no[k].whom != whom || strncmp(usage_no[k].why, why, sizeof usage_no[k].why - 1)) {
    k = usage_nno++ % USAGE_REFUSALS;
    usage_no[k].pid = pid; usage_no[k].whom = whom;
    usage_name(whom > 0 ? whom : pid, usage_no[k].name, sizeof usage_no[k].name);
    snprintf(usage_no[k].why, sizeof usage_no[k].why, "%s", why);
  }
  usage_no[k].at = usage_now();
  pthread_mutex_unlock(&usage_lk);
}

/* the answer's parts, in order: begin, then a count (wire_put_int) and the
   engines, a count and the users, the refusals */
static inline void usage_begin(wire_writer * w, const char * device)
{
  wire_reply_ok(w);
  wire_put_int(w, usage_now());
  wire_put_cstring(w, device);
}

static inline void usage_engine(wire_writer * w, const char * name, int state, const char * note, long long busy)
{
  wire_put_cstring(w, name);
  wire_put_int(w, state);
  wire_put_cstring(w, note);
  wire_put_int(w, busy);
}

static inline void usage_user(wire_writer * w, int pid, int whom, int engine, const char * what, long long busy, long long jobs,
                              long long lost, long long memory)
{
  wire_put_int(w, pid);
  wire_put_int(w, whom);
  wire_put_int(w, engine);
  wire_put_cstring(w, what);
  wire_put_int(w, busy);
  wire_put_int(w, jobs);
  wire_put_int(w, lost);
  wire_put_int(w, memory);
}

static inline void usage_refusals(wire_writer * w)
{
  int i, n;
  long long now = usage_now();
  pthread_mutex_lock(&usage_lk);
  n = usage_nno < USAGE_REFUSALS ? usage_nno : USAGE_REFUSALS;
  wire_put_int(w, n);
  for (i = 0; i < n; i++) {                  /* (the last first) */
    int k = (usage_nno - 1 - i) % USAGE_REFUSALS;
    wire_put_int(w, (now - usage_no[k].at) / 1000000);
    wire_put_int(w, usage_no[k].pid);
    wire_put_int(w, usage_no[k].whom);
    wire_put_cstring(w, usage_no[k].name);
    wire_put_cstring(w, usage_no[k].why);
  }
  pthread_mutex_unlock(&usage_lk);
}

#endif
