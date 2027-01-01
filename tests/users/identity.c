/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* The kernel's users (native 52, mynos-t6ra.1): two users, 1001 and 1002,
   each trying what is the other's and the system's, and what a user may. A
   child waits to be made a user's, does its checks, and ends with a bit for
   each that failed. */

#define _GNU_SOURCE                    /* (getresuid, getresgid) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <grp.h>
#include <errno.h>
#include <sys/wait.h>
#include <mynos.h>

static int failed;
static void check(const char * what, int ok)
{
  mynos_log("identity: %s: %s\n", what, ok ? "ok" : "FAILED");
  if (!ok) failed++;
}

static int start(const char * mode, long arg, int privileges)
{
  char a[32];
  char * argv[] = { "identity", (char *)mode, a, NULL };
  snprintf(a, sizeof a, "%ld", arg);
  return mynos_spawnPriv("/identity", argv, NULL, privileges);
}

static int own(int pid, unsigned int user, int n, unsigned int g1, unsigned int g2)
{
  struct mynos_identity id = { 0 };
  id.user = user; id.ngroups = n; id.groups[0] = g1; id.groups[1] = g2;
  return mynos_user(MYNOS_USER_SET, pid, &id);
}

static int run(const char * mode, long arg, unsigned int user, int n, unsigned int g1, unsigned int g2)
{
  int status = -1, pid = start(mode, arg, 0);
  if (pid < 0 || own(pid, user, n, g1, g2) < 0) return -1;
  waitpid(pid, &status, 0);
  return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

static void wait_user(void) { while (getuid() == 0) mynos_sleep(1000); }

static int is(unsigned int user, unsigned int n)
{
  struct mynos_identity id;
  uid_t r = 99, e = 99, s = 99;
  gid_t gr = 99, ge = 99, gs = 99;
  return mynos_user(MYNOS_USER_OF, 0, &id) == 0 && id.pid == getpid() && id.user == user && id.ngroups == n &&
         getuid() == user && geteuid() == user && getgid() == user &&
         getresuid(&r, &e, &s) == 0 && r == user && e == user && s == user &&       /* (mynos-tu7x) */
         getresgid(&gr, &ge, &gs) == 0 && gr == user && ge == user && gs == user;
}

/* what a user may not: 1 to change who anybody is, 2 to have more groups,
   4 to be another by setuid, 8 another user's recording, 16 the kernel's log */
static int powers(void)
{
  struct mynos_identity id = { 0 };
  gid_t g[2] = { 100, 10 };
  int bad = 0;
  wait_user();
  if (mynos_user(MYNOS_USER_SET, getpid(), &id) != MYNOS_ERR_DENY || getuid() != 1001 ||
      mynos_revokeGroup(1002, 100) != MYNOS_ERR_DENY ||
      mynos_user(MYNOS_USER_WATCHERS, 100, NULL) != MYNOS_ERR_DENY) bad |= 1;
  if (setgroups(2, g) == 0 || !is(1001, 1)) bad |= 2;
  if (setuid(0) == 0 || setuid(1002) == 0 || setgid(0) == 0 || setuid(1001) != 0) bad |= 4;
  if (mynos_trace(MYNOS_TRACE_START, NULL, 1002) != MYNOS_ERR_DENY || mynos_trace(MYNOS_TRACE_START, NULL, 1001) != MYNOS_ERR_DENY) bad |= 8;
  if (mynos_klog(0, NULL, 0) != MYNOS_ERR_DENY) bad |= 16;
  return bad;
}

/* inherited: 1 by spawn, 2 by fork, 4 by exec; 8 fewer groups, and no way
   back, 16 the children have them fewer too */
static int inherit(void)
{
  gid_t one = 100, g[8];
  int bad = 0, status, pid;
  wait_user();
  if (!is(1001, 2) || getgroups(8, g) != 3 || g[0] != 1001 || g[1] != 100 || g[2] != 10) bad |= 64;
  pid = start("am", 2, 0);
  waitpid(pid, &status, 0);
  if (status != 0) bad |= 1;
  if ((pid = fork()) == 0) _exit(is(1001, 2) ? 0 : 1);
  waitpid(pid, &status, 0);
  if (status != 0) bad |= 2;
  if ((pid = fork()) == 0) { execl("/identity", "identity", "am", "2", (char *)NULL); _exit(1); }
  waitpid(pid, &status, 0);
  if (status != 0) bad |= 4;
  if (setgroups(1, &one) != 0 || !is(1001, 1)) bad |= 8;
  { gid_t ten = 10; if (setgroups(1, &ten) == 0 || !is(1001, 1)) bad |= 8; }
  pid = start("am", 1, 0);
  waitpid(pid, &status, 0);
  if (status != 0) bad |= 16;
  return bad;
}

/* signals to process `other` (another user's, or the system's): refused */
static int signals(long other)
{
  static const int sigs[] = { SIGTERM, SIGKILL, SIGSTOP, SIGCONT, SIGINT, SIGUSR1 };
  unsigned int i;
  int bad = 0, status, pid;
  wait_user();
  for (i = 0; i < sizeof sigs / sizeof sigs[0]; i++)
    if (mynos_signal(other, sigs[i]) != MYNOS_ERR_DENY) bad |= 1;
  if (mynos_kill(other) != MYNOS_ERR_DENY) bad |= 1;
  if (kill(other, SIGTERM) == 0 || errno != EPERM) bad |= 2;
  if (!(mynos_processInfo(other) & MYNOS_PROC_ALIVE) || (mynos_processInfo(other) & MYNOS_PROC_STOPPED)) bad |= 4;
  /* its own: yes */
  pid = start("sleep", 0, 0);
  if (pid < 0 || mynos_kill(pid) != 0) bad |= 8;
  waitpid(pid, &status, 0);
  return bad;
}

static volatile int served;
static int answer(int port)            /* one caller: who the kernel says it is */
{
  struct mynos_identity id;
  int ch = mynos_listenPort(port), r = -1;
  if (ch >= 0 && mynos_user(MYNOS_USER_CALLER, ch, &id) == 0) r = id.user;
  if (ch >= 0) { mynos_send(ch, &r, sizeof r, 0); mynos_freeChannel(ch); }
  return r;
}

static int call(int port)              /* what answer said, or the error */
{
  mynos_msg_t * m;
  int ch = mynos_connectToPort(port), r;
  if (ch < 0) return ch;
  if (mynos_recv(ch, &m, 0, 5000) < 0) return -100;
  r = *(int *)m->start;
  mynos_freeMsg(&m);
  mynos_freeChannel(ch);
  return r;
}

/* ---- puppets: a process of a user that does what the system's tells it, and
   says what came of it ---- */

enum { P_PING, P_ALLOC, P_OPEN, P_IS_OPEN, P_ANSWER, P_GIVE, P_CALL, P_START, P_STOP, P_FREE, P_READ, P_PENDING, P_COUNTERS };
struct order { int op, a, b; char text[64]; };
struct said { int r, n, of_a, of_b, foreign, irq, dirty; };

/* the events there are: how many of processes a and b, how many neither ours nor
   (as far as one can tell) of our user, the interrupts, and bytes past an
   event's own */
static struct said read_events(int a, int b)
{
  static unsigned char ev[256 * 96];
  struct said s = { 0 };
  int n, i, k;
  while ((n = mynos_trace(MYNOS_TRACE_READ, ev, 256)) > 0) {
    s.n += n;
    for (i = 0; i < n; i++) {
      unsigned char * e = ev + 96 * i;
      int kind = e[12] | e[13] << 8, pid = e[14] | e[15] << 8, peer = *(int *)(e + 20), len = e[36] | e[37] << 8;
      for (k = len; k < 56; k++) s.dirty += e[40 + k] != 0;
      if (kind == 1) continue;                    /* (who was there at the start) */
      s.irq += kind == 8;
      s.of_a += pid == a || peer == a;
      s.of_b += pid == b || peer == b;
      s.foreign += mynos_userOf(pid) != (int)getuid() && mynos_userOf(peer) != (int)getuid();
    }
  }
  s.r = n;
  return s;
}

static int puppet(int port)
{
  static unsigned long long counters[512];
  int ch;
  wait_user();
  if ((ch = mynos_connectToPort(port)) < 0) return 1;
  for (;;) {
    mynos_msg_t * m;
    struct order o;
    struct said s = { 0 };
    unsigned int w[10];
    if (mynos_recv(ch, &m, 0, 0) < 0) return 0;
    o = *(struct order *)m->start;
    mynos_freeMsg(&m);
    switch (o.op) {
    case P_ALLOC: s.r = mynos_allocPort(); break;
    case P_OPEN: s.r = mynos_openPort(o.a, o.b); break;
    case P_IS_OPEN: s.r = mynos_portOpen(o.a); break;
    case P_GIVE: s.r = mynos_changePortOwner(o.a, o.b); break;
    case P_CALL: s.r = call(o.a); break;
    case P_START: s.r = mynos_trace(MYNOS_TRACE_START, NULL, o.a); break;
    case P_STOP: s.r = mynos_trace(MYNOS_TRACE_STOP, NULL, 0); break;
    case P_FREE: s.r = mynos_trace(MYNOS_TRACE_FREE, NULL, 0); break;
    case P_READ: s = read_events(o.a, o.b); break;
    case P_PENDING: s.r = mynos_trace(MYNOS_TRACE_INFO, w, 10) < 0 ? -1 : (int)(w[1] + w[2]); break;
    case P_COUNTERS: s.r = mynos_trace(MYNOS_TRACE_COUNTERS, counters, sizeof counters); break;
    }
    mynos_send(ch, &s, sizeof s, 0);
    if (o.op == P_ANSWER) answer(o.a);
  }
}

static int strings;                    /* (the port the puppets come to) */
struct puppet { int pid, ch; };
static struct puppet puppet_of(unsigned int user, int n, unsigned int g1)
{
  struct puppet p;
  p.pid = start("puppet", strings, 0);
  own(p.pid, user, n, g1, 0);
  p.ch = mynos_listenPort(strings);
  return p;
}

static struct said tell(struct puppet p, int op, int a, int b)
{
  struct order o = { op, a, b, "" };
  struct said s = { -1000 };
  mynos_msg_t * m;
  memset(o.text, 'S', sizeof o.text);
  if (mynos_send(p.ch, &o, sizeof o, 0) < 0 || mynos_recv(p.ch, &m, 0, 10000) < 0) return s;
  s = *(struct said *)m->start;
  mynos_freeMsg(&m);
  return s;
}
static int does(struct puppet p, int op, int a, int b) { return tell(p, op, a, b).r; }

static void end(struct puppet p)
{
  int status;
  mynos_kill(p.pid);
  waitpid(p.pid, &status, 0);
  mynos_freeChannel(p.ch);
}

/* one calls that port of another's, which answers if it is reached */
static int reaches(struct puppet who, struct puppet whose, int port)
{
  int r;
  does(whose, P_ANSWER, port, 0);
  r = does(who, P_CALL, port, 0);
  if (r < 0) call(port);               /* (its answer used up: the system reaches it) */
  return r;
}

static void open_ports(void)
{
  struct puppet a = puppet_of(1001, 0, 0), a2 = puppet_of(1001, 0, 0), b = puppet_of(1002, 0, 0);
  int p = does(a, P_ALLOC, 0, 0), q = does(a, P_ALLOC, 0, 0);
  check("a port is closed until it is opened", does(b, P_IS_OPEN, p, 0) == 0 && reaches(b, a, p) == MYNOS_ERR_INVALID);
  check("only its owner opens it: not another user, nor another program of its user's, nor the system",
        does(b, P_OPEN, p, 1) == MYNOS_ERR_DENY && does(a2, P_OPEN, p, 1) == MYNOS_ERR_DENY &&
        mynos_openPort(p, 1) == MYNOS_ERR_DENY && reaches(b, a, p) == MYNOS_ERR_INVALID);
  check("opened, another user reaches it, and it is told who calls",
        does(a, P_OPEN, p, 1) == 0 && does(b, P_IS_OPEN, p, 0) == 1 && reaches(b, a, p) == 1002);
  check("its other port stays closed", does(b, P_IS_OPEN, q, 0) == 0 && reaches(b, a, q) == MYNOS_ERR_INVALID);
  { struct mynos_identity * two = (void *)2;
    check("closed and not there: the same answer", mynos_user(MYNOS_USER_OPEN, q, two) == 0 && mynos_user(MYNOS_USER_OPEN, 1 << 29, two) == 0); }
  check("another user does not close it", does(b, P_OPEN, p, 0) == MYNOS_ERR_DENY && reaches(b, a, p) == 1002);
  check("an open port is no way to signal its owner's", run("signals", a.pid, 1002, 0, 0, 0) == 0);
  check("closed again, it is not there", does(a, P_OPEN, p, 0) == 0 && reaches(b, a, p) == MYNOS_ERR_INVALID);
  does(a, P_OPEN, p, 1);
  check("given to another program, it is closed", does(a, P_GIVE, p, a2.pid) == 0 &&
        does(b, P_IS_OPEN, p, 0) == 0 && reaches(b, a2, p) == MYNOS_ERR_INVALID);
  does(a, P_OPEN, q, 1);
  check("(open)", reaches(b, a, q) == 1002);
  own(a.pid, 1003, 0, 0, 0);
  check("a program that becomes another user's leaves none open", does(b, P_IS_OPEN, q, 0) == 0 && reaches(b, a, q) == MYNOS_ERR_INVALID);
  p = does(a2, P_ALLOC, 0, 0);
  q = does(a2, P_ALLOC, 0, 0);
  does(a2, P_OPEN, p, 1);
  check("(in a fence)", reaches(b, a2, p) == 1002 && mynos_namespace(MYNOS_NS_CONFINE, a2.pid, 7001) >= 0);
  check("in a fence, what was open is closed, and nothing is opened",
        reaches(b, a2, p) == MYNOS_ERR_INVALID && does(a2, P_OPEN, q, 1) == MYNOS_ERR_DENY && reaches(b, a2, q) == MYNOS_ERR_INVALID);
  end(a2);
  /* the fence's own rule, for who calls */
  a2 = puppet_of(1001, 0, 0);
  p = does(a2, P_ALLOC, 0, 0);
  does(a2, P_OPEN, p, 1);
  mynos_namespace(MYNOS_NS_CONFINE, b.pid, 7002);
  check("who is in a fence does not reach an open port", reaches(b, a2, p) == MYNOS_ERR_INVALID);
  check("unless it was granted", mynos_namespace(MYNOS_NS_GRANT, 7002, p) >= 0 && reaches(b, a2, p) == 1002);
  end(a); end(a2); end(b);
}

static void recordings(void)
{
  struct puppet a = puppet_of(1001, 0, 0), a2 = puppet_of(1001, 0, 0), b = puppet_of(1002, 0, 0), w = puppet_of(1003, 1, 10);
  struct said s;
  int i;
  /* the bytes past an event's own: not those of the recording before */
  mynos_trace(MYNOS_TRACE_START, NULL, 0);
  for (i = 0; i < 100; i++) tell(b, P_PING, 0, 0);
  mynos_trace(MYNOS_TRACE_START, NULL, 0);
  for (i = 0; i < 100; i++) mynos_trace(MYNOS_TRACE_MARK, "x", 1);
  mynos_trace(MYNOS_TRACE_STOP, NULL, 0);
  s = read_events(0, 0);
  check("an event has nothing of the recording before it", s.n >= 100 && s.dirty == 0);
  mynos_trace(MYNOS_TRACE_FREE, NULL, 0);

  check("a user records", does(a, P_START, 0, 0) == 0);
  for (i = 0; i < 20; i++) { tell(a2, P_PING, 0, 0); tell(b, P_PING, 0, 0); mynos_sleep(2000); }
  check("another user does not stop, read or free it, nor begin one meanwhile",
        does(b, P_STOP, 0, 0) == MYNOS_ERR_DENY && does(b, P_READ, 0, 0) == MYNOS_ERR_DENY &&
        does(b, P_FREE, 0, 0) == MYNOS_ERR_DENY && does(b, P_START, 0, 0) == MYNOS_ERR_BUSY);
  check("nor learns how much there is", does(b, P_PENDING, 0, 0) == 0 && does(a, P_PENDING, 0, 0) > 40);
  s = tell(a, P_READ, a2.pid, b.pid);
  mynos_log("identity:   (%d events: %d, %d, %d foreign, %d interrupts)\n", s.n, s.of_a, s.of_b, s.foreign, s.irq);
  check("it has that user's programs", s.r == 0 && s.of_a >= 40);
  check("and nothing of another user's, nor the interrupts", s.of_b == 0 && s.foreign == 0 && s.irq == 0 && s.dirty == 0);
  own(a2.pid, 1002, 0, 0, 0);
  for (i = 0; i < 20; i++) tell(a2, P_PING, 0, 0);
  s = tell(a, P_READ, a2.pid, b.pid);
  check("a program that becomes another user's is no longer in it", s.r == 0 && s.of_a == 0);
  own(a2.pid, 1001, 0, 0, 0);
  for (i = 0; i < 20; i++) tell(a2, P_PING, 0, 0);
  check("(its user's again, it is)", tell(a, P_READ, a2.pid, 0).of_a >= 40);

  check("the system records for a user: not over another's recording", mynos_trace(MYNOS_TRACE_START, NULL, 1002) == MYNOS_ERR_BUSY);
  check("an administrator's recording takes a user's place", does(w, P_START, 0, 0) == 0);
  for (i = 0; i < 20; i++) { tell(a2, P_PING, 0, 0); tell(b, P_PING, 0, 0); }
  check("not the reverse", does(a, P_START, 0, 0) == MYNOS_ERR_BUSY && does(a, P_READ, 0, 0) == MYNOS_ERR_DENY &&
        does(a, P_STOP, 0, 0) == MYNOS_ERR_DENY);
  s = tell(w, P_READ, a2.pid, b.pid);
  check("it has everybody's", s.of_a >= 40 && s.of_b >= 40);
  for (i = 0; i < 20; i++) tell(b, P_PING, 0, 0);
  own(w.pid, 1003, 0, 0, 0);
  check("no administrator any more, it does not read on", does(w, P_READ, 0, 0) == MYNOS_ERR_DENY);
  end(w);
  check("what it left: no other user's", does(a, P_READ, 0, 0) == MYNOS_ERR_DENY && does(a, P_FREE, 0, 0) == MYNOS_ERR_DENY &&
        does(a, P_PENDING, 0, 0) == 0);
  check("a user may begin its own over it", does(a, P_START, 0, 0) == 0);
  for (i = 0; i < 20; i++) tell(b, P_PING, 0, 0);
  s = tell(a, P_READ, 0, b.pid);
  check("and finds nothing of it", s.r == 0 && s.n > 0 && s.of_b == 0 && s.foreign == 0 && s.dirty == 0);
  end(a);
  check("what a user left: not another's, but its other programs'", does(b, P_READ, 0, 0) == MYNOS_ERR_DENY && tell(a2, P_READ, 0, 0).r == 0 &&
        does(a2, P_FREE, 0, 0) == 0);

  check("the system records for one user", mynos_trace(MYNOS_TRACE_START, NULL, 1002) == 0);
  for (i = 0; i < 20; i++) { tell(a2, P_PING, 0, 0); tell(b, P_PING, 0, 0); }
  s = read_events(b.pid, a2.pid);
  check("only that user's", s.of_a >= 40 && s.of_b == 0 && s.irq == 0);
  check("that user's programs do not take it from the system's", does(b, P_READ, 0, 0) == MYNOS_ERR_DENY && does(b, P_START, 0, 0) == MYNOS_ERR_BUSY);
  mynos_trace(MYNOS_TRACE_FREE, NULL, 0);

  check("the kernel's counters: for all", does(b, P_COUNTERS, 0, 0) > 0);
  mynos_namespace(MYNOS_NS_CONFINE, a2.pid, 7003);
  check("in a fence neither recordings nor counters", does(a2, P_START, 0, 0) == MYNOS_ERR_DENY && does(a2, P_COUNTERS, 0, 0) == MYNOS_ERR_DENY &&
        does(a2, P_PENDING, 0, 0) == -1);
  end(a2); end(b);
}

int main(int argc, char ** argv)
{
  const char * mode = argc > 1 ? argv[1] : "";
  long arg = argc > 2 ? atol(argv[2]) : 0;
  int pid, port, status, r;
  struct mynos_identity id;

  if (!strcmp(mode, "am")) return is(1001, arg) ? 0 : 1;
  if (!strcmp(mode, "sleep")) { for (;;) mynos_sleep(1000000); }
  if (!strcmp(mode, "puppet")) return puppet(arg);
  if (!strcmp(mode, "powers")) return powers();
  if (!strcmp(mode, "inherit")) return inherit();
  if (!strcmp(mode, "signals")) return signals(arg);
  if (!strcmp(mode, "call")) { wait_user(); r = call(arg); return r == (int)getuid() ? 0 : r == MYNOS_ERR_INVALID ? 1 : 2; }
  if (!strcmp(mode, "watch")) {
    wait_user();
    if (mynos_klog(0, NULL, 0) < 0) return 1;
    if (mynos_trace(MYNOS_TRACE_START, NULL, 0) < 0) return 2;
    mynos_trace(MYNOS_TRACE_STOP, NULL, 0);
    mynos_trace(MYNOS_TRACE_FREE, NULL, 0);
    return 0;
  }
  if (!strcmp(mode, "port")) {         /* a user's own port, told to the system's */
    int mine;
    wait_user();
    mine = mynos_allocPort();
    { int ch = mynos_connectToPort(arg); mynos_send(ch, &mine, sizeof mine, 0); mynos_freeChannel(ch); }
    for (;;) answer(mine);
  }

  check("the system: user 0, no groups", mynos_user(MYNOS_USER_OF, 0, &id) == 0 && id.user == 0 && id.ngroups == 0 && getuid() == 0);

  pid = start("sleep", 0, MYNOS_PRIV_IO);
  own(pid, 1001, 1, 100, 0);
  check("made a user's, a process has no privilege left",
        mynos_user(MYNOS_USER_OF, pid, &id) == 0 && id.user == 1001 && id.ngroups == 1 && id.groups[0] == 100 &&
        id.flags == 0 && (mynos_processInfo(pid) & 0xFF) == 0);
  check("a group taken from another user's processes: not these",
        mynos_revokeGroup(1002, 100) == 0 && mynos_user(MYNOS_USER_OF, pid, &id) == 0 && id.ngroups == 1);
  check("a group taken from every process of a user",
        mynos_revokeGroup(1001, 100) == 0 && mynos_user(MYNOS_USER_OF, pid, &id) == 0 && id.ngroups == 0);
  check("no other process without the privilege, nor init",
        own(1, 1001, 0, 0, 0) == MYNOS_ERR_INVALID && own(999999, 1001, 0, 0, 0) == MYNOS_ERR_INVALID &&
        own(pid, 1001, 33, 0, 0) == MYNOS_ERR_INVALID);

  r = run("powers", 0, 1001, 1, 100, 0);
  check("a user cannot change who it is, nor watch the others", r == 0);
  if (r) mynos_log("identity:   (%d)\n", r);
  r = run("inherit", 0, 1001, 2, 100, 10);
  check("spawn, fork and exec keep user and groups; fewer groups, never more", r == 0);
  if (r) mynos_log("identity:   (%d)\n", r);
  r = run("signals", pid, 1002, 1, 100, 0);
  check("a user signals its own, not another user's", r == 0);
  if (r) mynos_log("identity:   (%d)\n", r);
  {
    int sys = start("sleep", 0, 0);
    r = run("signals", sys, 1002, 1, 100, 0);
    check("nor the system's", r == 0);
    check("the system signals all", mynos_kill(sys) == 0 && mynos_kill(pid) == 0);
    waitpid(sys, &status, 0); waitpid(pid, &status, 0);
  }

  port = mynos_allocPort();
  pid = start("call", port, 0);
  own(pid, 1002, 0, 0, 0);
  answer(port);
  waitpid(pid, &status, 0);
  check("a service is told its caller's user", status == 0);
  pid = start("port", port, 0);
  own(pid, 1001, 0, 0, 0);
  {
    mynos_msg_t * m;
    int ch = mynos_listenPort(port), theirs = -1;
    if (ch >= 0 && mynos_recv(ch, &m, 0, 5000) >= 0) { theirs = *(int *)m->start; mynos_freeMsg(&m); mynos_freeChannel(ch); }
    check("the system reaches a user's port", call(theirs) == 0);
    check("so does that user", run("call", theirs, 1001, 0, 0, 0) == 0);
    check("another user does not: it is not there", run("call", theirs, 1002, 0, 0, 0) == 1);
  }
  mynos_kill(pid); waitpid(pid, &status, 0);

  mynos_user(MYNOS_USER_WATCHERS, 10, NULL);
  check("the watchers' group reads the log and records", run("watch", 0, 1001, 1, 10, 0) == 0);
  check("who is not in it does not", run("watch", 0, 1002, 1, 100, 0) == 1);
  (void)served;
  strings = mynos_allocPort();
  open_ports();
  recordings();
  mynos_log(failed ? "identity: SOME CHECKS FAILED\n" : "identity: all checks passed\n");
  for (;;) mynos_sleep(1000000);
}
