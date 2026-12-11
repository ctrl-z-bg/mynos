/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* mountd: the mount tables (mynos-ewyy.1, doc/decisions/filesystem.md).
   Where a path lives is a file service (fs/1) and the path inside it,
   looked up in the caller's namespace's table: a namespace is a number
   the kernel keeps for each process, its parent's at spawn and fork
   (mynos_namespace), and only mountd changes it (MYNOS_PRIV_NS: init
   starts it so, first). 0 is the system's, read from /etc/fstab at
   start:

     # SERVICE  PATH  [ro]          a service's root at PATH
     memrofs    /     ro
     bind FROM TO [ro]               TO is what FROM is

   Protocol mount/1 (mynos_mount.h): mount, umount, bind, list, resolve,
   unshare. After each change to a table the kernel's generation of that
   namespace moves on (MYNOS_NS_CHANGED): libmynos keeps its process's
   table and reads it again then. Requests are served one at a time, as the registry's. */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_mount.h>

struct entry {
  char path[MOUNT_PATHMAX];       /* clean, no leading "/": "" the root */
  char service[64];
  char root[MOUNT_PATHMAX];       /* inside the service: "" its root */
  int ro;
};

struct ns {
  int id, used, n;
  struct entry e[MOUNT_MAX];
};

#define NAMESPACES 32
static struct ns spaces[NAMESPACES];
static int next_id = 1;

/* ---- paths ---- */

/* a path cleaned, without its leading "/" (as libmynos's clean_path); -1
   if too long */
static int clean(const char * path, char * out, int size)
{
  int len = 0;
  while (*path) {
    const char * c;
    int n;
    while (*path == '/') path++;
    c = path;
    while (*path && *path != '/') path++;
    n = path - c;
    if (n == 0 || (n == 1 && c[0] == '.')) continue;
    if (n == 2 && c[0] == '.' && c[1] == '.') {
      while (len > 0 && out[len - 1] != '/') len--;
      if (len > 0) len--;
      continue;
    }
    if (len + (len > 0) + n >= size) return -1;
    if (len > 0) out[len++] = '/';
    memcpy(out + len, c, n);
    len += n;
  }
  out[len] = 0;
  return 0;
}

/* the entry of the longest path that holds p (a clean path), or NULL */
static struct entry * longest(struct ns * s, const char * p)
{
  struct entry * best = NULL;
  int i, bl = -1;
  for (i = 0; i < s->n; i++) {
    int l = strlen(s->e[i].path);
    if (l > bl && (l == 0 || (!strncmp(p, s->e[i].path, l) && (p[l] == 0 || p[l] == '/')))) {
      best = &s->e[i];
      bl = l;
    }
  }
  return best;
}

/* where p (clean) lives: its entry, the path inside the service in name */
static struct entry * resolve(struct ns * s, const char * p, char * name, int size)
{
  struct entry * e = longest(s, p);
  const char * rest;
  int l;
  if (!e) return NULL;
  l = strlen(e->path);
  rest = p + l + (l > 0 && p[l] == '/');
  if (strlen(e->root) + 1 + strlen(rest) >= (size_t)size) return NULL;
  strcpy(name, e->root);
  if (e->root[0] && rest[0]) strcat(name, "/");
  strcat(name, rest);
  return e;
}

/* ---- namespaces ---- */

static struct ns * find_ns(int id)
{
  int i;
  for (i = 0; i < NAMESPACES; i++)
    if (spaces[i].used && spaces[i].id == id) return &spaces[i];
  return NULL;
}

/* the namespace of a caller: its own, or the system's if mountd has none
   by that number (none should: only mountd gives them) */
static struct ns * ns_of(int pid)
{
  int id = mynos_namespace(MYNOS_NS_OF, pid, 0);
  struct ns * s = id > 0 ? find_ns(id) : NULL;
  return s ? s : &spaces[0];
}

/* the namespaces no live process is in, given back */
static void collect(void)
{
  static mynos_process_t ps[1024];
  int n = mynos_processes(ps, 1024), i, k;
  for (k = 1; k < NAMESPACES; k++) {
    if (!spaces[k].used) continue;
    for (i = 0; i < n; i++)
      if (mynos_namespace(MYNOS_NS_OF, ps[i].pid, 0) == spaces[k].id) break;
    if (i == n) spaces[k].used = 0;
  }
}

static struct ns * new_ns(struct ns * from)
{
  int k;
  for (k = 1; k < NAMESPACES && spaces[k].used; k++) ;
  if (k == NAMESPACES) {
    collect();
    for (k = 1; k < NAMESPACES && spaces[k].used; k++) ;
    if (k == NAMESPACES) return NULL;
  }
  spaces[k] = *from;
  spaces[k].id = next_id++;
  spaces[k].used = 1;
  return &spaces[k];
}

/* namespace s's table changed: its processes read it again */
static void changed(struct ns * s)
{
  mynos_namespace(MYNOS_NS_CHANGED, s->id, 0);
}

/* ---- the table's changes ---- */

/* path (clean) mounted as service's root (a folder of it): "" or an error */
static const char * add(struct ns * s, const char * path, const char * service,
                        const char * root, int ro)
{
  int i;
  struct entry * e = NULL;
  if (strlen(service) >= sizeof e->service || !service[0]) return "invalid: a service's name";
  for (i = 0; i < s->n; i++)
    if (!strcmp(s->e[i].path, path)) { e = &s->e[i]; break; }
  if (!e) {
    if (s->n == MOUNT_MAX) return "invalid: the table is full";
    e = &s->e[s->n++];
  }
  strcpy(e->path, path);
  strcpy(e->service, service);
  strcpy(e->root, root);
  e->ro = ro;
  return "";
}

static const char * do_mount(struct ns * s, const char * path, const char * service, int ro)
{
  char p[MOUNT_PATHMAX];
  if (clean(path, p, sizeof p) < 0) return "invalid: the path is too long";
  return add(s, p, service, "", ro);
}

static const char * do_bind(struct ns * s, const char * from, const char * to, int ro)
{
  char f[MOUNT_PATHMAX], t[MOUNT_PATHMAX], name[MOUNT_PATHMAX];
  struct entry * e;
  if (clean(from, f, sizeof f) < 0 || clean(to, t, sizeof t) < 0)
    return "invalid: the path is too long";
  if ((e = resolve(s, f, name, sizeof name)) == NULL) return "not_found: nothing mounted there";
  return add(s, t, e->service, name, ro || e->ro);
}

static const char * do_umount(struct ns * s, const char * path)
{
  char p[MOUNT_PATHMAX];
  int i;
  if (clean(path, p, sizeof p) < 0) return "invalid: the path is too long";
  for (i = 0; i < s->n; i++)
    if (!strcmp(s->e[i].path, p)) {
      s->e[i] = s->e[--s->n];
      return "";
    }
  return "not_found: nothing mounted there";
}

/* ---- /etc/fstab ---- */

static void read_fstab(void)
{
  FILE * f = fopen("/etc/fstab", "r");
  char line[600];
  int ln = 0;
  if (!f) {
    mynos_log("mountd: no /etc/fstab: / is the RAM disk only\n");
    do_mount(&spaces[0], "/", "memrofs", 1);
    return;
  }
  while (fgets(line, sizeof line, f)) {
    char * w[4];
    int n = 0;
    char * p = line;
    const char * err = "";
    ln++;
    while (n < 4) {
      while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
      if (!*p || *p == '#') break;
      w[n++] = p;
      while (*p && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') p++;
      if (*p) *p++ = 0;
    }
    if (n == 0) continue;
    if (!strcmp(w[0], "bind") && (n == 3 || (n == 4 && !strcmp(w[3], "ro"))))
      err = do_bind(&spaces[0], w[1], w[2], n == 4);
    else if (n >= 2 && w[1][0] == '/' && (n == 2 || (n == 3 && !strcmp(w[2], "ro"))))
      err = do_mount(&spaces[0], w[1], w[0], n == 3);
    else
      err = "cannot read it";
    if (err[0]) mynos_log("mountd: /etc/fstab, line %d: %s\n", ln, err);
  }
  fclose(f);
}

/* ---- mount/1 ---- */

static void send_reply(int channel, wire_writer * w)
{
  if (!w->error) mynos_send(channel, w->buf, w->len, 0);
  wire_writer_free(w);
}

static void reply_error(int channel, const char * m)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, m);
  send_reply(channel, &w);
}

/* "" (done: unit, and s's generation moves on) or an error */
static void reply_done(int channel, struct ns * s, const char * err)
{
  wire_writer w;
  if (err[0]) { reply_error(channel, err); return; }
  changed(s);
  wire_writer_init(&w);
  wire_reply_ok(&w);
  send_reply(channel, &w);
}

static const wire_request_doc requests[] = {
  { 0, "mount", "(path:S,service:S,ro:B)", "U",
    "Mount a file service (one that speaks fs/1) at a path, read-only if ro, in the "
    "caller's namespace (one there before is replaced)." },
  { 0, "umount", "path:S", "U", "Unmount what is at a path." },
  { 0, "bind", "(from:S,to:S,ro:B)", "U",
    "Make to what from is (a service's folder: the disk's etc at /etc)." },
  { 1, "list", "U", "L<((path:S,service:S),(root:S,ro:B))>",
    "The caller's table: each path, its service, the folder of it, read-only." },
  { 1, "resolve", "path:S", "(service:S,name:S,ro:B)",
    "Where a path lives: its service and the path inside it." },
  { 0, "unshare", "U", "I",
    "A namespace of the caller's own, a copy of the one it had (its children's too "
    "from now on): its number." },
};

static void describe(int channel)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, MOUNT_PROTOCOL,
    "The mount tables (mountd): where a path lives, a file service and the path inside "
    "it, in each namespace. A process has its parent's namespace; 0 is the system's, "
    "from /etc/fstab.",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(channel, &w);
}

static void list(int channel, struct ns * s)
{
  wire_writer w;
  int i;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, s->n);
  for (i = 0; i < s->n; i++) {
    char p[MOUNT_PATHMAX + 1];
    snprintf(p, sizeof p, "/%s", s->e[i].path);
    wire_put_cstring(&w, p);
    wire_put_cstring(&w, s->e[i].service);
    wire_put_cstring(&w, s->e[i].root);
    wire_put_bool(&w, s->e[i].ro);
  }
  send_reply(channel, &w);
}

static void serve(int channel)
{
  mynos_msg_t * msg;
  wire_reader r;
  const char * id;
  unsigned int n;
  long long kind;
  struct ns * s;
  char a[MOUNT_PATHMAX], b[MOUNT_PATHMAX];
  int peer;

  if (mynos_recv(channel, &msg, 0, 1000) < 0) { mynos_freeChannel(channel); return; }
  peer = mynos_channelPeer(channel);
  s = ns_of(peer);
  wire_reader_init(&r, msg->start, msg->size);
  id = wire_get_string(&r, &n);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n)) {
    describe(channel);
  } else if (r.error || n != strlen(MOUNT_PROTOCOL) || memcmp(id, MOUNT_PROTOCOL, n)) {
    reply_error(channel, "invalid: mountd speaks " MOUNT_PROTOCOL);
  } else switch ((kind = wire_get_int(&r))) {
  case MOUNT_MOUNT: case MOUNT_BIND: {
    int ro;
    wire_get_cstring(&r, a, sizeof a);
    wire_get_cstring(&r, b, sizeof b);
    ro = wire_get_bool(&r);
    if (r.error) { reply_error(channel, "invalid: (path, service, ro), names of 255 bytes at most"); break; }
    reply_done(channel, s, kind == MOUNT_MOUNT ? do_mount(s, a, b, ro) : do_bind(s, a, b, ro));
    break;
  }
  case MOUNT_UMOUNT:
    wire_get_cstring(&r, a, sizeof a);
    if (r.error) { reply_error(channel, "invalid: a path"); break; }
    reply_done(channel, s, do_umount(s, a));
    break;
  case MOUNT_LIST:
    list(channel, s);
    break;
  case MOUNT_RESOLVE: {
    char p[MOUNT_PATHMAX], name[MOUNT_PATHMAX];
    struct entry * e;
    wire_get_cstring(&r, a, sizeof a);
    if (r.error || clean(a, p, sizeof p) < 0) { reply_error(channel, "invalid: a path"); break; }
    if ((e = resolve(s, p, name, sizeof name)) == NULL) {
      reply_error(channel, "not_found: nothing mounted there");
    } else {
      wire_writer w;
      wire_writer_init(&w);
      wire_reply_ok(&w);
      wire_put_cstring(&w, e->service);
      wire_put_cstring(&w, name);
      wire_put_bool(&w, e->ro);
      send_reply(channel, &w);
    }
    break;
  }
  case MOUNT_UNSHARE: {
    struct ns * t = new_ns(s);
    if (!t) { reply_error(channel, "invalid: too many namespaces"); break; }
    if (mynos_namespace(MYNOS_NS_SET, peer, t->id) < 0) {
      t->used = 0;
      reply_error(channel, "denied: mountd cannot change namespaces (no MYNOS_PRIV_NS)");
      break;
    }
    changed(t);                  /* (a number used before: its old readers) */
    {
      wire_writer w;
      wire_writer_init(&w);
      wire_reply_ok(&w);
      wire_put_int(&w, t->id);
      send_reply(channel, &w);
    }
    break;
  }
  default:
    reply_error(channel, "invalid: a request of mount/1");
  }
  mynos_freeMsg(&msg);
  mynos_freeChannel(channel);
}

int main(void)
{
  int port, channel;

  spaces[0].used = 1;
  spaces[0].id = 0;
  /* the table first: until the name is registered, libmynos takes / for
     the RAM disk, where /etc/fstab is */
  read_fstab();
  if ((port = mynos_registryRegister(MOUNT_SERVICE)) < 0) {
    mynos_log("mountd: cannot register %s: %d\n", MOUNT_SERVICE, port);
    return 1;
  }
  changed(&spaces[0]);
  while (1) {
    channel = mynos_listenPort(port);
    if (channel >= 0) serve(channel);
  }
  return 0;
}
