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
  return mynos_user(MYNOS_USER_OF, 0, &id) == 0 && id.pid == getpid() && id.user == user && id.ngroups == n &&
         getuid() == user && geteuid() == user && getgid() == user;
}

/* what a user may not: 1 to change who anybody is, 2 to have more groups,
   4 to be another by setuid, 8 the recorder, 16 the kernel's log */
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
  if (mynos_trace(MYNOS_TRACE_START, NULL, 0) != MYNOS_ERR_DENY) bad |= 8;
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

int main(int argc, char ** argv)
{
  const char * mode = argc > 1 ? argv[1] : "";
  long arg = argc > 2 ? atol(argv[2]) : 0;
  int pid, port, status, r;
  struct mynos_identity id;

  if (!strcmp(mode, "am")) return is(1001, arg) ? 0 : 1;
  if (!strcmp(mode, "sleep")) { for (;;) mynos_sleep(1000000); }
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
  mynos_log(failed ? "identity: SOME CHECKS FAILED\n" : "identity: all checks passed\n");
  for (;;) mynos_sleep(1000000);
}
