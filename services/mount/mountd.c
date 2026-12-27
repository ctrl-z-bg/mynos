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
#include <dirent.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_mount.h>

struct entry {
  char path[MOUNT_PATHMAX];       /* clean, no leading "/": "" the root */
  char service[64];
  char root[MOUNT_PATHMAX];       /* inside the service: "" its root */
  int ro;
  int hidden;                     /* nothing there (a profile's hide):
                                     service and root say what it hides */
};

/* a namespace; confined: made from a profile (mynos-ewyy.4: an agent's
   task), the file services let its processes reach only what its table
   shows (view), and a mount or a bind in it is asked of a person
   (approvalsd) */
#define SERVICES 24
struct ns {
  int id, used, n;
  int confined;
  int user;                       /* that user's session (0: nobody's) */
  char profile[32];
  struct entry e[MOUNT_MAX];
  /* the services its processes may connect to, besides those of its table
     (the profile's "service NAME"): the registry has the list, and the
     kernel refuses the rest (mynos-belk, doc/decisions/fence-services.md) */
  int nservices;
  char service[SERVICES][64];
};

/* the requests are served one at a time; an approval waited for in a
   thread of its own, which takes this to change the tables */
static pthread_mutex_t tables = PTHREAD_MUTEX_INITIALIZER;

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
  if (!e || e->hidden) return NULL;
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

/* a fence with nothing in it */
static struct ns nothing = { .id = -1, .used = 1, .confined = 1 };

/* the namespace of a caller: its own. One that mountd does not know (it
   ended, and was started again: the tables are lost): the system's, but
   for who is confined, who has nothing then; nor has a process that has
   ended (a service that asked about it keeps the answer for all its
   namespace: "not confined" opened the fence; mynos-belk) */
static struct ns * ns_of(int pid)
{
  int id = mynos_namespace(MYNOS_NS_OF, pid, 0);
  struct ns * s = id > 0 ? find_ns(id) : NULL;
  if (s) return s;
  return id < 0 || (id > 0 && mynos_namespace(MYNOS_NS_CONFINED, pid, 0) != 0) ? &nothing : &spaces[0];
}

/* the first number no process is in: after a mountd that ended, its
   namespaces' numbers are not given again */
static int first_id(void)
{
  static mynos_process_t ps[1024];
  int n = mynos_processes(ps, 1024), i, top = 0;
  for (i = 0; i < n; i++) {
    int id = mynos_namespace(MYNOS_NS_OF, ps[i].pid, 0);
    if (id > top) top = id;
  }
  return top + 1;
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
  spaces[k].user = 0;
  spaces[k].used = 1;
  return &spaces[k];
}

static int names_service(struct ns * s, const char * name)
{
  int i;
  for (i = 0; i < s->nservices; i++) if (!strcmp(s->service[i], name)) return 1;
  return 0;
}

/* the registry told what is in a fence: 0, or -1 (then nothing is) */
static int publish(struct ns * s)
{
  const char * names[SERVICES + MOUNT_MAX];
  wire_writer w;
  mynos_msg_t * msg;
  int i, k, n = 0, c, ok = -1;
  for (i = 0; i < s->nservices; i++) names[n++] = s->service[i];
  for (i = 0; i < s->n; i++) {
    if (s->e[i].hidden) continue;
    for (k = 0; k < n && strcmp(names[k], s->e[i].service); k++) ;
    if (k == n) names[n++] = s->e[i].service;
  }
  if ((c = mynos_connectToPort(MYNOS_PORT_REGISTRY)) < 0) return -1;
  wire_writer_init(&w);
  wire_put_cstring(&w, REGISTRY_PROTOCOL);
  wire_put_int(&w, REGISTRY_ALLOW);
  wire_put_int(&w, s->id);
  wire_put_int(&w, n);
  for (i = 0; i < n; i++) wire_put_cstring(&w, names[i]);
  if (!w.error && mynos_send(c, w.buf, w.len, 0) >= 0 && mynos_recv(c, &msg, 0, 0) >= 0) {
    wire_reader r;
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0) ok = 0;
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  mynos_freeChannel(c);
  if (ok < 0) mynos_log("mountd: namespace %d: the registry did not take its services\n", s->id);
  return ok;
}

/* process pid in namespace s; confined, it is so for good (the kernel's) */
static int enter(int pid, struct ns * s)
{
  if (s->confined && publish(s) < 0) return -1;
  return mynos_namespace(s->confined ? MYNOS_NS_CONFINE : MYNOS_NS_SET, pid, s->id);
}

/* namespace s's table changed: its processes read it again */
static void changed(struct ns * s)
{
  if (s->confined) publish(s);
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
  e->hidden = 0;
  return "";
}

/* nothing at path (clean) any more: what it was is kept, for view */
static const char * hide(struct ns * s, const char * path)
{
  char name[MOUNT_PATHMAX];
  struct entry * e = resolve(s, path, name, sizeof name);
  char service[64], root[MOUNT_PATHMAX];
  const char * err;
  if (!e) return "";                      /* nothing there already */
  strcpy(service, e->service);
  strcpy(root, name);
  if ((err = add(s, path, service, root, 1))[0]) return err;
  longest(s, path)->hidden = 1;
  return "";
}

/* "disk" in /etc/fstab: the service that has the system's disk, not known
   when the table is read (fatfs or ext2, which looks for it). It mounts
   itself where the table says "disk", and the name goes everywhere: what was
   bound from there, in every namespace. ro: a disk it cannot write */
#define THE_DISK "disk"
static void the_disk_is(const char * service, int ro)
{
  int i, k;
  for (k = 0; k < NAMESPACES; k++) {
    int n = 0;
    if (!spaces[k].used) continue;
    for (i = 0; i < spaces[k].n; i++)
      if (!strcmp(spaces[k].e[i].service, THE_DISK)) {
        strcpy(spaces[k].e[i].service, service);
        spaces[k].e[i].ro |= ro;
        n++;
      }
    if (n) changed(&spaces[k]);
  }
  mynos_log("mountd: the system's disk is %s's%s\n", service, ro ? ", read only" : "");
}

static const char * do_mount(struct ns * s, const char * path, const char * service, int ro)
{
  char p[MOUNT_PATHMAX];
  struct entry * e;
  if (clean(path, p, sizeof p) < 0) return "invalid: the path is too long";
  e = longest(s, p);
  if (s == &spaces[0] && e && !strcmp(e->path, p) && !strcmp(e->service, THE_DISK) &&
      service[0] && strcmp(service, THE_DISK) && strlen(service) < sizeof e->service) {
    the_disk_is(service, ro);
    return "";
  }
  return add(s, p, service, "", ro);
}

/* to, in s, is what from is in src (s itself, or the system's table for
   a bind a person allowed in a confined namespace: what it could not see
   yet) */
static const char * bind_from(struct ns * src, struct ns * s, const char * from, const char * to, int ro)
{
  char f[MOUNT_PATHMAX], t[MOUNT_PATHMAX], name[MOUNT_PATHMAX];
  struct entry * e;
  if (clean(from, f, sizeof f) < 0 || clean(to, t, sizeof t) < 0)
    return "invalid: the path is too long";
  if ((e = resolve(src, f, name, sizeof name)) == NULL) return "not_found: nothing mounted there";
  return add(s, t, e->service, name, ro || e->ro);
}

static const char * do_bind(struct ns * s, const char * from, const char * to, int ro)
{
  return bind_from(s, s, from, to, ro);
}

static const char * do_umount(struct ns * s, const char * path)
{
  char p[MOUNT_PATHMAX];
  int i;
  if (clean(path, p, sizeof p) < 0) return "invalid: the path is too long";
  for (i = 0; i < s->n; i++)
    if (!strcmp(s->e[i].path, p)) {
      /* a confined namespace's hide stays: without it, what it hides
         would show (/etc/secrets under /etc) */
      struct entry was = s->e[i], * under;
      if (s->confined && s->e[i].hidden) return "denied: hidden by the namespace's profile";
      s->e[i] = s->e[--s->n];
      /* nor does what is read-only uncover a folder it may write */
      if (s->confined && was.ro && (under = longest(s, p)) != NULL && !under->ro && !under->hidden) {
        s->e[s->n++] = was;
        return "denied: read-only by the namespace's profile";
      }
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

/* ---- profiles (mynos-ewyy.4) ----

   /etc/profiles/NAME on the RAM disk, read at start: a confined
   namespace's table, in fstab's words (SERVICE PATH [ro], bind FROM TO
   [ro]) and one more, hide PATH (nothing there: /etc/secrets for an
   agent's task). $NAME in a line is a variable the request gives
   (PROJECT, TASK). A bind's FROM is looked up in the asker's table: a
   confined namespace confines further only. A line with a $NAME the
   request does not give is left out.
   And "service NAME...": the services, other than those mounted, that its
   programs may connect to (fence-services.md); $CONSOLE is the asker's
   console, $SERVICES those /etc/fences adds, with commas (both ns -p's).
   What is not named is not there for them. */

#define PROFILES 16
#define PROFILE_MAX 2048
static struct { char name[32]; char text[PROFILE_MAX]; } profiles[PROFILES];
static int nprofiles;

static void read_profiles(void)
{
  DIR * d = opendir("/etc/profiles");
  struct dirent * de;
  if (!d) return;
  while ((de = readdir(d)) != NULL && nprofiles < PROFILES) {
    char path[300];
    FILE * f;
    size_t n;
    if (de->d_name[0] == '.' || strlen(de->d_name) >= sizeof profiles[0].name) continue;
    snprintf(path, sizeof path, "/etc/profiles/%s", de->d_name);
    if ((f = fopen(path, "r")) == NULL) continue;
    n = fread(profiles[nprofiles].text, 1, PROFILE_MAX - 1, f);
    fclose(f);
    profiles[nprofiles].text[n] = 0;
    strcpy(profiles[nprofiles].name, de->d_name);
    nprofiles++;
  }
  closedir(d);
}

struct var { char name[32]; char value[MOUNT_PATHMAX]; };

/* a word with its $NAMEs replaced; -1 if a variable is not given */
static int expand(const char * w, char * out, int size, struct var * v, int nv)
{
  int len = 0;
  while (*w) {
    if (*w == '$') {
      int k, n = 0;
      w++;
      while (w[n] == '_' || (w[n] >= 'A' && w[n] <= 'Z') || (w[n] >= 'a' && w[n] <= 'z') ||
             (w[n] >= '0' && w[n] <= '9')) n++;
      for (k = 0; k < nv; k++)
        if ((int)strlen(v[k].name) == n && !strncmp(v[k].name, w, n)) break;
      if (k == nv) return -1;
      if (len + (int)strlen(v[k].value) >= size) return -1;
      strcpy(out + len, v[k].value);
      len += strlen(v[k].value);
      w += n;
    } else {
      if (len + 1 >= size) return -1;
      out[len++] = *w++;
    }
  }
  out[len] = 0;
  return 0;
}

/* namespace t made from profile name, its binds from s's table: "" or
   an error */
static const char * build(struct ns * t, struct ns * s, const char * name, struct var * v, int nv)
{
  static char text[PROFILE_MAX];
  char * line, * save;
  int k;
  for (k = 0; k < nprofiles && strcmp(profiles[k].name, name); k++) ;
  if (k == nprofiles) return "not_found: no such profile (/etc/profiles)";
  strcpy(text, profiles[k].text);
  t->n = 0;
  t->nservices = 0;
  t->confined = 1;
  snprintf(t->profile, sizeof t->profile, "%s", name);
  for (line = strtok_r(text, "\n", &save); line; line = strtok_r(NULL, "\n", &save)) {
    char * w[8], x[8][MOUNT_PATHMAX];
    int n = 0, i;
    const char * err = "";
    char * p = line;
    while (n < 8) {
      while (*p == ' ' || *p == '\t' || *p == '\r') p++;
      if (!*p || *p == '#') break;
      w[n++] = p;
      while (*p && *p != ' ' && *p != '\t' && *p != '\r') p++;
      if (*p) *p++ = 0;
    }
    if (n == 0) continue;
    /* a line with a variable not given: left out (an optional one:
       task's /tmp/$TASK, else the profile's /tmp before it stays) */
    for (i = 0; i < n; i++)
      if (expand(w[i], x[i], MOUNT_PATHMAX, v, nv) < 0) break;
    if (i < n) continue;
    if (!strcmp(x[0], "bind") && (n == 3 || (n == 4 && !strcmp(x[3], "ro")))) {
      char f[MOUNT_PATHMAX], to[MOUNT_PATHMAX], inside[MOUNT_PATHMAX];
      struct entry * e;
      if (clean(x[1], f, sizeof f) < 0 || clean(x[2], to, sizeof to) < 0) return "invalid: a path too long";
      if ((e = resolve(s, f, inside, sizeof inside)) == NULL) continue;   /* not there: nothing */
      err = add(t, to, e->service, inside, n == 4 || e->ro);
    } else if (!strcmp(x[0], "hide") && n == 2) {
      char h[MOUNT_PATHMAX];
      if (clean(x[1], h, sizeof h) < 0) return "invalid: a path too long";
      err = hide(t, h);
    } else if (!strcmp(x[0], "service") && n >= 2) {
      for (i = 1; i < n; i++) {
        /* (a word may be more names, with commas: $SERVICES) */
        char * one, * rest;
        for (one = strtok_r(x[i], ",", &rest); one; one = strtok_r(NULL, ",", &rest)) {
          if (names_service(t, one) || (s->confined && !names_service(s, one))) continue;
          if (t->nservices == SERVICES || strlen(one) >= sizeof t->service[0]) return "invalid: too many services, or a name too long";
          strcpy(t->service[t->nservices++], one);
        }
      }
    } else if (n >= 2 && x[1][0] == '/' && (n == 2 || (n == 3 && !strcmp(x[2], "ro")))) {
      int ro = n == 3;
      if (s->confined) {
        /* (a whole service, for who has only a folder of it: no wider) */
        for (i = 0; i < s->n && (s->e[i].hidden || s->e[i].root[0] || strcmp(s->e[i].service, x[0])); i++) ;
        if (i == s->n) continue;
        ro |= s->e[i].ro;
      }
      err = do_mount(t, x[1], x[0], ro);
    } else err = "invalid: a line of the profile";
    if (err[0]) return err;
  }
  return "";
}

/* the variables of a request: L<(name:S,value:S)> */
static int get_vars(wire_reader * r, struct var * v, int max)
{
  long long n = wire_get_int(r), i;
  if (r->error || n < 0 || n > max) return -1;
  for (i = 0; i < n; i++) {
    wire_get_cstring(r, v[i].name, sizeof v[i].name);
    wire_get_cstring(r, v[i].value, sizeof v[i].value);
  }
  return r->error ? -1 : (int)n;
}

/* ---- a person asked (approvalsd, approvals/1's ask) ---- */

/* 1: yes; 0: no, or no approvalsd */
static int approved(const char * asker, const char * action)
{
  int port = mynos_registryLookUp("approvals"), c, yes = 0;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  if (port < 0 || (c = mynos_connectToPort(port)) < 0) return 0;
  wire_writer_init(&w);
  wire_put_cstring(&w, "approvals/1");
  wire_put_int(&w, 0);                    /* ask */
  wire_put_cstring(&w, asker);
  wire_put_cstring(&w, "its mount table (mountd)");
  wire_put_cstring(&w, action);
  wire_put_float(&w, 0.);                 /* as long as it takes */
  if (!w.error && mynos_send(c, w.buf, w.len, 0) >= 0 && mynos_recv(c, &msg, 0, 0) >= 0) {
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0 && wire_get_bool(&r)) {
      long long a = wire_get_int(&r);
      yes = !r.error && (a == 0 || a == 2);   /* yes, all */
    }
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  mynos_freeChannel(c);
  return yes;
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

/* a change of a table, an event of the recorder (mynos-ewyy.8) */
static void mark(const char * what, int ns)
{
  char label[200];
  int n = snprintf(label, sizeof label, "mountd: %s (namespace %d)", what, ns);
  if (n > (int)sizeof label - 1) n = sizeof label - 1;
  mynos_trace(MYNOS_TRACE_MARK, label, n);
}

/* "" (done: unit, and s's generation moves on) or an error */
static void reply_done(int channel, struct ns * s, const char * err)
{
  wire_writer w;
  if (err[0]) { reply_error(channel, err); return; }
  mark("the table changed", s->id);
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
  { 0, "confine", "(profile:S,vars:L<(name:S,value:S)>)", "I",
    "The caller in a confined namespace made from a profile (/etc/profiles): what the "
    "file services let it reach; a mount or a bind there is asked of a person. Its "
    "number." },
  { 1, "view", "(pid:I,service:S)", "(confined:B,L<(root:S,ro:B,hidden:B)>)",
    "What a process's namespace sees of a service (the folders of it there): for the "
    "file services' checks." },
  { 1, "profile", "(profile:S,vars:L<(name:S,value:S)>)", "L<((path:S,service:S),(root:S,ro:B))>",
    "The table a confined namespace would have." },
  { 0, "session", "home:S", "I",
    "The caller, a user's program, in that user's session: the system's table with this "
    "home at /home/user, shared by all of that user's." },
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
    wire_put_cstring(&w, s->e[i].hidden ? "-" : s->e[i].service);   /* (hidden: nothing) */
    wire_put_cstring(&w, s->e[i].root);
    wire_put_bool(&w, s->e[i].ro);
  }
  send_reply(channel, &w);
}

/* a mount or a bind asked from a confined namespace: a person says yes
   first, in a thread of its own (the others go on meanwhile) */
struct asked {
  int channel, ns, peer, kind, ro;
  char a[MOUNT_PATHMAX], b[MOUNT_PATHMAX], profile[32];
};

static void * ask_thread(void * arg)
{
  struct asked * q = arg;
  char asker[96], action[2 * MOUNT_PATHMAX + 64];
  struct ns * s;
  snprintf(asker, sizeof asker, "pid %d, confined (profile %s, namespace %d)", q->peer, q->profile, q->ns);
  if (q->kind == MOUNT_MOUNT)
    snprintf(action, sizeof action, "mount %s at %s%s", q->b, q->a, q->ro ? ", read-only" : "");
  else
    snprintf(action, sizeof action, "bind %s at %s%s", q->a, q->b, q->ro ? ", read-only" : "");
  if (!approved(asker, action)) {
    reply_error(q->channel, "denied: not allowed (approvals)");
  } else {
    pthread_mutex_lock(&tables);
    s = find_ns(q->ns);
    if (!s) reply_error(q->channel, "not_found: the namespace is gone");
    else reply_done(q->channel, s, q->kind == MOUNT_MOUNT ? do_mount(s, q->a, q->b, q->ro)
                                                         : bind_from(&spaces[0], s, q->a, q->b, q->ro));
    pthread_mutex_unlock(&tables);
  }
  mynos_freeChannel(q->channel);
  free(q);
  return NULL;
}

/* what namespace s sees of a service: its folders there, read-only,
   hidden (the service's check: Fsguard) */
static void view(int channel, struct ns * s, const char * service)
{
  wire_writer w;
  int i, n = 0;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_bool(&w, s->confined);
  for (i = 0; i < s->n; i++) n += !strcmp(s->e[i].service, service);
  wire_put_int(&w, n);
  for (i = 0; i < s->n; i++)
    if (!strcmp(s->e[i].service, service)) {
      wire_put_cstring(&w, s->e[i].root);
      wire_put_bool(&w, s->e[i].ro);
      wire_put_bool(&w, s->e[i].hidden);
    }
  send_reply(channel, &w);
}

/* ---- the users' sessions (doc/decisions/users.md) ---- */

/* may this process change that table? The system's is the system's, and the
   administrators'; the others are of who is in them */
static int may_change(int pid, struct ns * s)
{
  struct mynos_identity id;
  if (s != &spaces[0]) return 1;
  return mynos_user(MYNOS_USER_OF, pid, &id) == 0 && mynos_inGroup(&id, MYNOS_GROUP_ADMIN);
}

/* what is mounted for all is there in the sessions too (a USB stick), but for
   the home, each its own */
static void for_sessions(struct ns * s, int kind, const char * a, const char * b, int ro)
{
  char p[MOUNT_PATHMAX];
  int k;
  if (s != &spaces[0] || clean(kind == MOUNT_BIND ? b : a, p, sizeof p) < 0 || !strcmp(p, "home/user") ||
      !strcmp(p, "etc/secrets")) return;
  for (k = 1; k < NAMESPACES; k++) {
    struct ns * t = &spaces[k];
    if (!t->used || !t->user) continue;
    if (kind == MOUNT_MOUNT) do_mount(t, a, b, ro);
    else if (kind == MOUNT_BIND) bind_from(s, t, a, b, ro);
    else do_umount(t, a);
    changed(t);
  }
}

/* the session of that user, made if there is none: NULL and why */
static struct ns * session(int user, const char * home, const char ** err)
{
  struct ns * t;
  char h[MOUNT_PATHMAX], mine[MOUNT_PATHMAX], first[MOUNT_PATHMAX];
  struct entry * e, * f;
  int k;
  if (clean(home, h, sizeof h) < 0) { *err = "invalid: the path is too long"; return NULL; }
  if (user == 0) return &spaces[0];
  /* the first user's: whose home /home/user is in the system's table (userd) */
  if ((e = resolve(&spaces[0], h, mine, sizeof mine)) && (f = resolve(&spaces[0], "home/user", first, sizeof first)) &&
      !strcmp(e->service, f->service) && !strcmp(mine, first)) return &spaces[0];
  collect();                      /* (a session that is over: a new one) */
  for (k = 1; k < NAMESPACES; k++) if (spaces[k].used && spaces[k].user == user) return &spaces[k];
  if (!(t = new_ns(&spaces[0]))) { *err = "invalid: too many namespaces"; return NULL; }
  if ((*err = bind_from(&spaces[0], t, h, "/home/user", 0))[0]) { t->used = 0; return NULL; }
  {
    /* its own secrets (secretsd) */
    char mine[32];
    snprintf(mine, sizeof mine, "user-%d", user);
    add(t, "etc/secrets", "secrets", mine, 0);
  }
  t->user = user;
  return t;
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
  int peer, kept = 0;

  if (mynos_recv(channel, &msg, 0, 1000) < 0) { mynos_freeChannel(channel); return; }
  pthread_mutex_lock(&tables);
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
    if (s->confined) {                    /* asked of a person first */
      struct asked * q = calloc(1, sizeof *q);
      pthread_t t;
      if (!q) { reply_error(channel, "invalid: no memory"); break; }
      q->channel = channel; q->ns = s->id; q->peer = peer; q->kind = kind; q->ro = ro;
      strcpy(q->a, a); strcpy(q->b, b); strcpy(q->profile, s->profile);
      if (pthread_create(&t, NULL, ask_thread, q) == 0) { pthread_detach(t); kept = 1; }
      else { free(q); reply_error(channel, "invalid: no thread to ask"); }
      break;
    }
    if (!may_change(peer, s)) { reply_error(channel, "denied: an administrator's"); break; }
    {
      const char * err = kind == MOUNT_MOUNT ? do_mount(s, a, b, ro) : do_bind(s, a, b, ro);
      if (!err[0]) for_sessions(s, kind, a, b, ro);
      reply_done(channel, s, err);
    }
    break;
  }
  case MOUNT_UMOUNT:
    wire_get_cstring(&r, a, sizeof a);
    if (r.error) { reply_error(channel, "invalid: a path"); break; }
    if (!may_change(peer, s)) { reply_error(channel, "denied: an administrator's"); break; }
    {
      const char * err = do_umount(s, a);
      if (!err[0]) for_sessions(s, kind, a, "", 0);
      reply_done(channel, s, err);
    }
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
    struct ns * t = s == &nothing ? NULL : new_ns(s);
    if (!t) { reply_error(channel, "invalid: too many namespaces"); break; }
    if (enter(peer, t) < 0) {
      t->used = 0;
      reply_error(channel, "denied: mountd cannot change namespaces (no MYNOS_PRIV_NS, or too many)");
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
  case MOUNT_SESSION: {
    struct mynos_identity me;
    const char * err = "";
    struct ns * t;
    wire_get_cstring(&r, a, sizeof a);
    if (r.error) { reply_error(channel, "invalid: a home"); break; }
    if (s->confined || mynos_user(MYNOS_USER_OF, peer, &me) < 0 || (me.flags & MYNOS_IDENTITY_CONFINED)) {
      reply_error(channel, "denied: confined");
      break;
    }
    if (!(t = session(me.user, a, &err))) { reply_error(channel, err); break; }
    if (enter(peer, t) < 0) { reply_error(channel, "denied: mountd cannot change namespaces"); break; }
    if (t != &spaces[0]) changed(t);
    {
      wire_writer w;
      wire_writer_init(&w);
      wire_reply_ok(&w);
      wire_put_int(&w, t->id);
      send_reply(channel, &w);
    }
    break;
  }
  case MOUNT_CONFINE: case MOUNT_PROFILE: {
    static struct var v[8];
    static struct ns t;
    int nv;
    const char * err;
    wire_get_cstring(&r, a, sizeof a);
    if (r.error || (nv = get_vars(&r, v, 8)) < 0) { reply_error(channel, "invalid: (profile, variables)"); break; }
    if ((err = build(&t, s, a, v, nv))[0]) { reply_error(channel, err); break; }
    if (kind == MOUNT_PROFILE) { list(channel, &t); break; }
    {
      struct ns * u = new_ns(&t);
      if (!u) { reply_error(channel, "invalid: too many namespaces"); break; }
      if (enter(peer, u) < 0) {
        u->used = 0;
        reply_error(channel, "denied: mountd cannot change namespaces (no MYNOS_PRIV_NS, or too many)");
        break;
      }
      changed(u);
      mynos_log("mountd: pid %d confined, profile %s: namespace %d\n", peer, a, u->id);
      {
        wire_writer w;
        wire_writer_init(&w);
        wire_reply_ok(&w);
        wire_put_int(&w, u->id);
        send_reply(channel, &w);
      }
    }
    break;
  }
  case MOUNT_VIEW: {
    long long pid = wire_get_int(&r);
    wire_get_cstring(&r, a, sizeof a);
    if (r.error) { reply_error(channel, "invalid: (pid, service)"); break; }
    view(channel, ns_of((int)pid), a);
    break;
  }
  default:
    reply_error(channel, "invalid: a request of mount/1");
  }
  pthread_mutex_unlock(&tables);
  mynos_freeMsg(&msg);
  if (!kept) mynos_freeChannel(channel);
}

int main(void)
{
  int port, channel;

  spaces[0].used = 1;
  spaces[0].id = 0;
  next_id = first_id();
  /* the table first: until the name is registered, libmynos takes / for
     the RAM disk, where /etc/fstab is */
  read_fstab();
  read_profiles();
  /* (started again: the disk's service is there already) */
  if (mynos_registryLookUp("ext2") >= 0) the_disk_is("ext2", 0);
  else if (mynos_registryLookUp("fatfs") >= 0) the_disk_is("fatfs", 0);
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
