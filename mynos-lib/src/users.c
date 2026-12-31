/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

/*
 * Whose a process is (native 52, doc/decisions/users.md): its user, a
 * number, and the groups that user is in. The kernel has them; only userd
 * changes them. Unix's calls about one's own are answered from there
 * (getuid is the kernel's own, Linux's number): to become the user one is
 * already is done, any other is refused, for there is no setuid program
 * here (su and sudo ask userd).
 */

#define _GNU_SOURCE
#include <errno.h>
#include <grp.h>
#include <string.h>
#include <unistd.h>
#include <mynos.h>
#include <mynos_wire.h>
#include "syscall.h"
#include "inside.h"

int mynos_user(int op, int a, struct mynos_identity * id)
{
  return (int)__mynos_syscall(52, op, a, (long)id, 0, 0);
}

int mynos_revokeGroup(int user, unsigned int group)
{
  return (int)__mynos_syscall(52, MYNOS_USER_REVOKE, user, (long)group, 0, 0);
}

int mynos_openPort(int port, int on)
{
  return (int)__mynos_syscall(52, MYNOS_USER_OPEN, port, on ? 1 : 0, 0, 0);
}

int mynos_portOpen(int port)
{
  return (int)__mynos_syscall(52, MYNOS_USER_OPEN, port, 2, 0, 0) == 1;
}

int mynos_inGroup(const struct mynos_identity * id, unsigned int group)
{
  unsigned int i;
  if (id->user == 0) return 1;
  for (i = 0; i < id->ngroups; i++) if (id->groups[i] == group) return 1;
  return 0;
}

/* musl's setuid and the like go to every thread by a signal of its own (34),
   which here ended the program: X.Org's server reading its cookies
   (mynos-seas). (-1: left as it is) */
/* The system's programs become any user, for good, as Unix's root: login, su and
   the like of another Unix, a test's. They say the groups first (setgroups,
   setgid), kept here until setuid, which has userd do it all at once: the kernel
   changes nobody for anybody else. A user has the group of its own number; another
   given with setgid is one more of its groups. */
static struct { int set, n; unsigned int g[MYNOS_GROUPS_MAX]; long gid; } to_be = { 0, 0, { 0 }, -1 };

static int become(uid_t u)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int port = mynos_registryLookUp("users"), c, i, n = 0, ok = -1;
  unsigned int g[MYNOS_GROUPS_MAX + 1];
  if (to_be.gid > 0 && (uid_t)to_be.gid != u) g[n++] = to_be.gid;
  for (i = 0; i < to_be.n; i++) if (to_be.g[i] != u && to_be.g[i] != 0 && (long)to_be.g[i] != to_be.gid) g[n++] = to_be.g[i];
  if (n > MYNOS_GROUPS_MAX) { errno = EINVAL; return -1; }
  __mynos_inside_begin();               /* (the request, connection to end: inside.h) */
  if (port < 0 || (c = mynos_connectToPort(port)) < 0) { __mynos_inside_end(); errno = EINVAL; return -1; }   /* (one user only) */
  wire_writer_init(&w);
  wire_put_cstring(&w, "users/1");
  wire_put_int(&w, 16);                        /* identity */
  wire_put_int(&w, u);
  wire_put_int(&w, n);
  for (i = 0; i < n; i++) wire_put_int(&w, g[i]);
  if (!w.error && mynos_send(c, w.buf, w.len, 0) >= 0 && mynos_recv(c, &msg, 0, 5000) >= 0) {
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0 && getuid() == u) ok = 0;
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  mynos_freeChannel(c);
  __mynos_inside_end();
  if (ok < 0) errno = EPERM;
  return ok;
}

static int ours(uid_t a, uid_t b, uid_t c)
{
  uid_t me = getuid();
  if ((a == me || a == (uid_t)-1) && (b == me || b == (uid_t)-1) && (c == me || c == (uid_t)-1)) return 0;
  errno = me == 0 ? EINVAL : EPERM;
  return -1;
}

static int all_of(uid_t a, uid_t b, uid_t c)
{
  return getuid() == 0 && a != 0 && a != (uid_t)-1 && a == b && b == c ? become(a) : ours(a, b, c);
}

static int all_of_group(gid_t a, gid_t b, gid_t c)
{
  if (getuid() == 0 && a != (gid_t)-1 && a == b && b == c) { to_be.gid = a; return 0; }
  return ours(a, b, c);
}

int setuid(uid_t u) { return all_of(u, u, u); }
int setgid(gid_t g) { return all_of_group(g, g, g); }
int seteuid(uid_t u) { return ours(u, u, u); }
/* (kept for the setuid that follows, as setgid's: until then what we make is still the
   system's) */
int setegid(gid_t g) { return all_of_group(g, g, g); }
int setreuid(uid_t r, uid_t e) { return all_of(r, e, e); }
int setregid(gid_t r, gid_t e) { return all_of_group(r, e, e); }
int setresuid(uid_t r, uid_t e, uid_t s) { return all_of(r, e, s); }
int setresgid(gid_t r, gid_t e, gid_t s) { return all_of_group(r, e, s); }

/* and one's own, all three alike (no setuid programs: the real, effective
   and saved are one): musl's own make Linux's calls 118 and 120, which the
   kernel has not (mynos-tu7x: bash said so at each start) */
int getresuid(uid_t * r, uid_t * e, uid_t * s) { *r = *e = *s = getuid(); return 0; }
int getresgid(gid_t * r, gid_t * e, gid_t * s) { *r = *e = *s = getgid(); return 0; }

/* the groups of the process: its user's own, which has the user's number,
   and those the kernel keeps */
int getgroups(int size, gid_t list[])
{
  struct mynos_identity id;
  int n;
  unsigned int i;
  if (size < 0) { errno = EINVAL; return -1; }
  if (mynos_user(MYNOS_USER_OF, 0, &id) < 0) id.user = id.ngroups = 0;
  if (id.user == 0 && to_be.set) { id.ngroups = to_be.n; memcpy(id.groups, to_be.g, to_be.n * sizeof id.groups[0]); }
  n = 1 + (int)id.ngroups;
  if (size == 0) return n;
  if (size < n) { errno = EINVAL; return -1; }
  list[0] = id.user;
  for (i = 0; i < id.ngroups; i++) list[i + 1] = id.groups[i];
  return n;
}

/* fewer groups, for good: the kernel checks that they are among ours. (The
   user's own is not in its list: it goes without saying) */
int setgroups(size_t n, const gid_t * list)
{
  struct mynos_identity id = { 0 };
  uid_t me = getuid();
  size_t i;
  if (me == 0) {                       /* (for who it will be: setuid) */
    if (n > MYNOS_GROUPS_MAX) { errno = EINVAL; return -1; }
    for (i = 0; i < n; i++) to_be.g[i] = list[i];
    to_be.n = (int)n;
    to_be.set = 1;
    return 0;
  }
  for (i = 0; i < n; i++) {
    if (list[i] == me) continue;
    if (id.ngroups == MYNOS_GROUPS_MAX) { errno = EINVAL; return -1; }
    id.groups[id.ngroups++] = list[i];
  }
  if (mynos_user(MYNOS_USER_DROP, 0, &id) < 0) { errno = me == 0 ? EINVAL : EPERM; return -1; }
  return 0;
}

int mynos_firstUser(void)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int port = mynos_registryLookUp("users"), c, n = -1;
  __mynos_inside_begin();               /* (the request, connection to end: inside.h) */
  if (port < 0 || (c = mynos_connectToPort(port)) < 0) { __mynos_inside_end(); return -1; }
  wire_writer_init(&w);
  wire_put_cstring(&w, "users/1");
  wire_put_int(&w, 14);                        /* first */
  if (!w.error && mynos_send(c, w.buf, w.len, 0) >= 0 && mynos_recv(c, &msg, 0, 5000) >= 0) {
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0) n = (int)wire_get_int(&r);
    if (r.error) n = -1;
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  mynos_freeChannel(c);
  __mynos_inside_end();
  return n;
}

/* who sits at the screen, a user's number (displayd's "sitter"): the first
   user where there is no graphical session; -1 nobody (the gate is shown),
   -2 not known (displayd does not answer in time) */
static int sitter(void)
{
  static int first = -1;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int port = mynos_registryLookUp("display"), c, n = -2;
  __mynos_inside_begin();               /* (the request, connection to end: inside.h) */
  if (port >= 0 && (c = mynos_connectToPort(port)) >= 0) {
    wire_writer_init(&w);
    wire_put_cstring(&w, "display/1");
    wire_put_int(&w, 64);
    if (!w.error && mynos_send(c, w.buf, w.len, 0) >= 0 && mynos_recv(c, &msg, 0, 500) >= 0) {
      wire_reader_init(&r, msg->start, msg->size);
      if (wire_get_int(&r) == 0) n = (int)wire_get_int(&r);
      if (r.error) n = -2;
      mynos_freeMsg(&msg);
    }
    wire_writer_free(&w);
    mynos_freeChannel(c);
    __mynos_inside_end();
    if (n != 0) return n;
  } else __mynos_inside_end();
  /* (0, or no displayd: no graphical session) */
  if (first < 0) first = mynos_firstUser();
  return first < 0 ? -2 : first;
}

int mynos_atScreen(void) { return sitter(); }

int mynos_userOf(int pid)
{
  struct mynos_identity id;
  return mynos_user(MYNOS_USER_OF, pid, &id) < 0 ? -1 : (int)id.user;
}

int mynos_roomUser(int pid)
{
  struct mynos_identity id;
  if (mynos_user(MYNOS_USER_OF, pid, &id) < 0) return -1;
  if (!(id.flags & MYNOS_IDENTITY_CONFINED) && mynos_inGroup(&id, MYNOS_GROUP_ROOM)) return 0;
  return (int)id.user;
}

/* whether that process may hear and see the room (the microphone, the
   camera): the system's, those of who sits here, and those of who has the
   permission to from anywhere (the group room): 1, 0, or -1 if it is not known
   now */
int mynos_inFront(int pid)
{
  int who, user = mynos_roomUser(pid);
  if (user <= 0) return user == 0;
  who = sitter();
  return who == -2 ? -1 : who >= 0 && user == who;
}

/* whether who calls on this channel may change the machine's settings (its
   networks): the system's and the administrators' programs, not confined */
int mynos_mayManage(int channel)
{
  struct mynos_identity id;
  return mynos_user(MYNOS_USER_CALLER, channel, &id) == 0 && !(id.flags & MYNOS_IDENTITY_CONFINED) &&
         mynos_inGroup(&id, MYNOS_GROUP_ADMIN);
}
