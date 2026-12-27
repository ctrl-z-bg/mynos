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
 * The users and the groups by name and by number, Unix's calls (getpwnam,
 * getgrgid and their kin; mynos-t6ra.5): from userd (users/1), which has
 * /etc/users, not from a passwd file; where there is one too (MyNOX's), its
 * lines come first, as they are. "root", 0, is the system. Each user has a
 * group with its own number and name. Nobody's password is told: "x".
 * One's own home is /home/user, where a session has it.
 */

#define _GNU_SOURCE
#include <errno.h>
#include <grp.h>
#include <pthread.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <mynos.h>
#include <mynos_wire.h>
#include "inside.h"

/* lines as /etc/passwd's and /etc/group's: name:x:uid:gid:gecos:home:shell and
   name:x:gid:members */
struct text { char * s; size_t len, cap; };
static struct text users, groups;
static long long read_at_ms = -1;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static int put(struct text * t, const char * s)
{
  size_t n = strlen(s);
  if (t->len + n + 1 > t->cap) {
    size_t cap = (t->len + n + 1) * 2 + 256;
    char * p = realloc(t->s, cap);
    if (!p) return -1;
    t->s = p; t->cap = cap;
  }
  memcpy(t->s + t->len, s, n + 1);
  t->len += n;
  return 0;
}

/* a request without arguments to userd: the reply's reader (the caller frees
   *msg), or -1 */
static int ask(int kind, wire_reader * r, mynos_msg_t ** msg)
{
  wire_writer w;
  int port = mynos_registryLookUp("users"), c, ok = -1;
  __mynos_inside_begin();               /* (the request, connection to end: inside.h) */
  if (port < 0 || (c = mynos_connectToPort(port)) < 0) { __mynos_inside_end(); return -1; }
  wire_writer_init(&w);
  wire_put_cstring(&w, "users/1");
  wire_put_int(&w, kind);
  if (!w.error && mynos_send(c, w.buf, w.len, 0) >= 0 && mynos_recv(c, msg, 0, 5000) >= 0) {
    wire_reader_init(r, (*msg)->start, (*msg)->size);
    if (wire_get_int(r) == 0) ok = 0;
    else mynos_freeMsg(msg);
  }
  wire_writer_free(&w);
  mynos_freeChannel(c);
  __mynos_inside_end();
  return ok;
}

static void add_file(struct text * t, const char * path)
{
  char line[512];
  FILE * f = fopen(path, "re");
  if (!f) return;
  while (fgets(line, sizeof line, f)) if (strchr(line, ':')) put(t, line);
  if (t->len && t->s[t->len - 1] != '\n') put(t, "\n");
  fclose(f);
}

#define GROUPS 128

/* the two lists, asked again after two seconds: ls -l asks for each file's.
   0 or an error of errno's (under the lock) */
static int load(void)
{
  struct timespec now;
  long long ms, n, k;
  wire_reader r;
  mynos_msg_t * msg;
  static struct { char name[64]; long long number; struct text members; } g[GROUPS];
  int ng = 0, i;
  char line[512];

  clock_gettime(CLOCK_MONOTONIC, &now);
  ms = (long long)now.tv_sec * 1000 + now.tv_nsec / 1000000;
  if (read_at_ms >= 0 && ms - read_at_ms < 2000) return 0;
  users.len = groups.len = 0;
  if (put(&users, "") < 0 || put(&groups, "") < 0) return ENOMEM;
  add_file(&users, "/etc/passwd");
  add_file(&groups, "/etc/group");
  put(&users, "root:x:0:0:the system:/:/bin/sh\n");
  put(&groups, "root:x:0:\n");
  if (ask(1, &r, &msg) == 0) {                       /* groups: L<(name:S,number:I)> */
    for (n = wire_get_int(&r); n > 0 && !r.error && ng < GROUPS; n--) {
      wire_get_cstring(&r, g[ng].name, sizeof g[ng].name);
      g[ng].number = wire_get_int(&r);
      g[ng].members.len = 0;
      if (!r.error && put(&g[ng].members, "") == 0) ng++;
    }
    mynos_freeMsg(&msg);
  }
  if (ask(0, &r, &msg) == 0) {                       /* list: L<((name,number,home),(groups,password))> */
    for (n = wire_get_int(&r); n > 0 && !r.error; n--) {
      char name[64], home[256], in[64];
      long long number;
      wire_get_cstring(&r, name, sizeof name);
      number = wire_get_int(&r);
      wire_get_cstring(&r, home, sizeof home);
      for (k = wire_get_int(&r); k > 0 && !r.error; k--) {
        wire_get_cstring(&r, in, sizeof in);
        for (i = 0; i < ng && !r.error; i++)
          if (!strcmp(g[i].name, in)) {
            if (g[i].members.len) put(&g[i].members, ",");
            put(&g[i].members, name);
          }
      }
      wire_get_bool(&r);
      if (r.error) break;
      snprintf(line, sizeof line, "%s:x:%lld:%lld::%s:/bin/sh\n", name, number, number,
               number == (long long)getuid() ? "/home/user" : home);
      put(&users, line);
      snprintf(line, sizeof line, "%s:x:%lld:\n", name, number);
      put(&groups, line);
    }
    mynos_freeMsg(&msg);
  }
  for (i = 0; i < ng; i++) {
    snprintf(line, sizeof line, "%s:x:%lld:", g[i].name, g[i].number);
    put(&groups, line);
    put(&groups, g[i].members.s);
    if (put(&groups, "\n") < 0) return ENOMEM;
  }
  read_at_ms = ms;
  return 0;
}

/* the line of t with that name, or, name NULL, that number in its third field;
   or, both without (id -1), the line at *at, which moves on. Copied to buf: its
   length, 0 none, -1 no room */
static long find(struct text * t, const char * name, long long id, size_t * at, char * buf, size_t size)
{
  char * p = t->s + (at ? *at : 0), * end;
  for (; *p; p = end + 1) {
    char * one, * two;
    if (!(end = strchr(p, '\n'))) break;
    one = memchr(p, ':', end - p);
    two = one ? memchr(one + 1, ':', end - one - 1) : NULL;
    if (!two) continue;
    if (name ? strlen(name) != (size_t)(one - p) || memcmp(p, name, one - p)
             : id >= 0 && strtoll(two + 1, NULL, 10) != id) continue;
    if ((size_t)(end - p) + 1 > size) return -1;
    memcpy(buf, p, end - p);
    buf[end - p] = 0;
    if (at) *at = end + 1 - t->s;
    return end - p;
  }
  return 0;
}

static char * field(char ** p)
{
  char * s = *p, * c = strchr(s, ':');
  if (c) { *c = 0; *p = c + 1; } else *p = s + strlen(s);
  return s;
}

static int passwd_of(const char * name, long long id, size_t * at, struct passwd * pw, char * buf, size_t size, struct passwd ** res)
{
  long n;
  int e;
  char * p = buf;
  *res = NULL;
  pthread_mutex_lock(&lock);
  e = at && *at ? 0 : load();                        /* (one that goes through the list: the same list) */
  n = e ? 0 : find(&users, name, id, at, buf, size);
  pthread_mutex_unlock(&lock);
  if (e || n < 0) return errno = e ? e : ERANGE;
  if (n == 0) return 0;
  pw->pw_name = field(&p);
  pw->pw_passwd = field(&p);
  pw->pw_uid = strtoul(field(&p), NULL, 10);
  pw->pw_gid = strtoul(field(&p), NULL, 10);
  pw->pw_gecos = field(&p);
  pw->pw_dir = field(&p);
  pw->pw_shell = field(&p);
  *res = pw;
  return 0;
}

/* (the members' pointers after the line, in the same memory) */
static int group_of(const char * name, long long id, size_t * at, struct group * gr, char * buf, size_t size, struct group ** res)
{
  long n;
  int e, k = 0;
  char * p = buf, * m, ** mem;
  size_t used;
  *res = NULL;
  pthread_mutex_lock(&lock);
  e = at && *at ? 0 : load();
  n = e ? 0 : find(&groups, name, id, at, buf, size);
  pthread_mutex_unlock(&lock);
  if (e || n < 0) return errno = e ? e : ERANGE;
  if (n == 0) return 0;
  gr->gr_name = field(&p);
  gr->gr_passwd = field(&p);
  gr->gr_gid = strtoul(field(&p), NULL, 10);
  m = field(&p);
  used = ((size_t)n + 1 + sizeof(char *) - 1 + ((size_t)buf % sizeof(char *))) / sizeof(char *) * sizeof(char *);
  mem = (char **)(((size_t)buf / sizeof(char *)) * sizeof(char *) + used);
  while (m && *m) {
    char * c = strchr(m, ',');
    if ((char *)(mem + k + 2) > buf + size) return errno = ERANGE;
    if (c) *c = 0;
    mem[k++] = m;
    m = c ? c + 1 : NULL;
  }
  if ((char *)(mem + k + 1) > buf + size) return errno = ERANGE;
  mem[k] = NULL;
  gr->gr_mem = mem;
  *res = gr;
  return 0;
}

int getpwnam_r(const char * name, struct passwd * pw, char * buf, size_t size, struct passwd ** res) { return passwd_of(name, -1, NULL, pw, buf, size, res); }
int getpwuid_r(uid_t uid, struct passwd * pw, char * buf, size_t size, struct passwd ** res) { return passwd_of(NULL, uid, NULL, pw, buf, size, res); }
int getgrnam_r(const char * name, struct group * gr, char * buf, size_t size, struct group ** res) { return group_of(name, -1, NULL, gr, buf, size, res); }
int getgrgid_r(gid_t gid, struct group * gr, char * buf, size_t size, struct group ** res) { return group_of(NULL, gid, NULL, gr, buf, size, res); }

static struct passwd one_user;
static char user_line[512];
static struct group one_group;
static char group_line[8192] __attribute__((aligned(16)));
static size_t user_at, group_at;

struct passwd * getpwnam(const char * name) { struct passwd * r; getpwnam_r(name, &one_user, user_line, sizeof user_line, &r); return r; }
struct passwd * getpwuid(uid_t uid) { struct passwd * r; getpwuid_r(uid, &one_user, user_line, sizeof user_line, &r); return r; }
struct group * getgrnam(const char * name) { struct group * r; getgrnam_r(name, &one_group, group_line, sizeof group_line, &r); return r; }
struct group * getgrgid(gid_t gid) { struct group * r; getgrgid_r(gid, &one_group, group_line, sizeof group_line, &r); return r; }

void setpwent(void) { user_at = 0; }
void endpwent(void) { user_at = 0; }
struct passwd * getpwent(void) { struct passwd * r; passwd_of(NULL, -1, &user_at, &one_user, user_line, sizeof user_line, &r); return r; }
void setgrent(void) { group_at = 0; }
void endgrent(void) { group_at = 0; }
struct group * getgrent(void) { struct group * r; group_of(NULL, -1, &group_at, &one_group, group_line, sizeof group_line, &r); return r; }

/* the groups a user is in, gid first */
int getgrouplist(const char * user, gid_t gid, gid_t * list, int * size)
{
  static pthread_mutex_t mine = PTHREAD_MUTEX_INITIALIZER;
  static char line[8192] __attribute__((aligned(16)));
  size_t at = 0;
  struct group g, * r;
  int n = 0, room = *size, i;
  if (n < room) list[n] = gid;
  n++;
  pthread_mutex_lock(&mine);
  while (group_of(NULL, -1, &at, &g, line, sizeof line, &r) == 0 && r)
    for (i = 0; g.gr_mem[i]; i++)
      if (!strcmp(g.gr_mem[i], user) && g.gr_gid != gid) {
        if (n < room) list[n] = g.gr_gid;
        n++;
        break;
      }
  pthread_mutex_unlock(&mine);
  *size = n;
  return n > room ? -1 : n;
}

int initgroups(const char * user, gid_t gid)
{
  gid_t l[MYNOS_GROUPS_MAX + 1];
  int n = MYNOS_GROUPS_MAX + 1;
  if (getgrouplist(user, gid, l, &n) < 0) { errno = EINVAL; return -1; }
  return setgroups(n, l);
}
