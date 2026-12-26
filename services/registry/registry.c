/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program; if not, write to the Free Software
  Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.
*/

#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <unistd.h>

#if 0
  {
    mynos_stats_t stats;
    mynos_stats(&stats);
    printf("++ %d", stats.freeppages);
  }
#endif

/* a name, its port, and the process that registered it: the name is its
   own while it runs, free again when it ends
   (doc/decisions/identity-and-permissions.md). And the namespace it was
   registered in (mynos-ewyy.1, doc/decisions/filesystem.md): a name of
   namespace 0, the system's, is seen from every namespace; one of
   another namespace only from that one (an agent's service, until pkg
   installs it for all), where it hides a system's name like it. */
struct table_entry_s {
  char name[MAXNAMELEN+1];
  int port;
  int owner;
  int ns;
  int user;                     /* its owner's (0: the system's) */
  int trusted;                  /* an administrator's */
  struct table_entry_s * next;
};

/* the namespace of a caller (0 if it has ended) */
static int ns_of(int pid) {
  int ns = mynos_namespace(MYNOS_NS_OF, pid, 0);
  return ns > 0 ? ns : 0;
}

static struct {
  int sem;
  struct table_entry_s * head;
} registry;
  
void initRegistry() {
  registry.sem = mynos_initSem(1);
  registry.head = NULL;
}

/* whose a process is (native 52, doc/decisions/users.md), -1 if it is gone. A
   name registered by a user's program is there for that user's: no other
   user finds it, nor the system's programs, which would take it for a
   service of the system, unless it is an administrator's (an ipcd or an
   agentd started in the shell), and the system has none by that name */
static int user_of(int pid) {
  struct mynos_identity id;
  return mynos_user(MYNOS_USER_OF, pid, &id) == 0 ? (int)id.user : -1;
}

static int trusted(int pid) {
  struct mynos_identity id;
  return mynos_user(MYNOS_USER_OF, pid, &id) == 0 && !(id.flags & MYNOS_IDENTITY_CONFINED) &&
         mynos_inGroup(&id, MYNOS_GROUP_ADMIN);
}

static int theirs(struct table_entry_s * e, int user) {
  return e->user == 0 || e->user == user || (user == 0 && e->trusted);
}

static int alive(int pid) {
  int info = mynos_processInfo(pid);
  return info >= 0 && (info & MYNOS_PROC_ALIVE);
}

/* NAME@NUMBER: that user's, if its program opened the port to the others (or
   it is the caller's own). Another user's name is never found by the plain one:
   who asks for its clipboard while it is not running would give what it has
   to whoever took the name. Closed and not there have the same answer.
   -1 also for a name without a "@" */
static int opened(const char * name, int user) {
  const char * at = strrchr(name, '@');
  struct table_entry_s * e;
  char * end;
  long whose;
  int ret = -1;
  if (at == NULL || at[1] < '1' || at[1] > '9') return -1;
  whose = strtol(at + 1, &end, 10);
  if (*end) return -1;
  mynos_P(registry.sem);
  for (e = registry.head; e != NULL && ret < 0; e = e->next)
    if (e->user == whose && strlen(e->name) == (size_t)(at - name) && !strncmp(e->name, name, at - name) &&
        (mynos_portOpen(e->port) || (e->user == user && alive(e->owner))))
      ret = e->port;
  mynos_V(registry.sem);
  return ret;
}

int insertIntoRegistry(char * name, int port, int owner, int ns) {
  struct table_entry_s * el;

  mynos_P(registry.sem);
  el = (struct table_entry_s *)malloc(sizeof(struct table_entry_s));
  el->port = port;
  el->owner = owner;
  el->ns = ns;
  el->user = user_of(owner);
  el->trusted = trusted(owner);
  strcpy(el->name, name);
  el->next = registry.head;
  registry.head = el;
  mynos_V(registry.sem);

  return 0;
}

/* the port of a name; the entries of processes that ended are dropped on
   the way */
/* the name given back by its owner: 0, or -1 not found, -2 not the owner's */
static int registryRemove(const char * name, int caller) {
  struct table_entry_s ** pp, * e;
  int ret = -1, ns = ns_of(caller);
  mynos_P(registry.sem);
  for (pp = &registry.head; (e = *pp) != NULL; pp = &e->next)
    if (!strcmp(e->name, name) && (e->ns == ns || e->ns == 0)) {
      if (e->owner != caller) ret = -2;
      else { *pp = e->next; free(e); ret = 0; }
      break;
    }
  mynos_V(registry.sem);
  return ret;
}

/* the port of a name seen from namespace ns: its own, else the
   system's */
int registryLookUp(char * name, int ns, int user) {
  int ret = MYNOS_ERR_INVALID, system = 0;
  struct table_entry_s ** pp, * e;
  if (strchr(name, '@')) return opened(name, user);
  mynos_P(registry.sem);
  pp = &registry.head;
  while ((e = *pp) != NULL) {
    int info = mynos_processInfo(e->owner);
    if (info < 0 || !(info & MYNOS_PROC_ALIVE)) {
      *pp = e->next;
      free(e);
      continue;
    }
    if (!strcmp(e->name, name) && theirs(e, user)) {
      if (e->ns == ns && ns != 0) { ret = e->port; break; }
      /* unless the namespace has its own; the system's first */
      if (e->ns == 0 && !system) { ret = e->port; system = e->user == 0; }
    }
    pp = &e->next;
  }
  mynos_V(registry.sem);
  return ret;
}

/* whether namespace ns has a name of its own (0: the system's) */
static int registeredIn(const char * name, int ns, int user) {
  struct table_entry_s * e;
  int yes = 0;
  registryLookUp((char *)name, ns, user);    /* (the ended ones dropped) */
  mynos_P(registry.sem);
  for (e = registry.head; e != NULL && !yes; e = e->next)
    yes = !strcmp(e->name, name) && e->ns == ns && (e->user == 0 || e->user == user);
  mynos_V(registry.sem);
  return yes;
}

/* the names kept: registered by the keeper's children only, so that no
   other program takes one between a provider's end and the next one's start
   (doc/decisions/service-providers.md). init keeps them, and never ends */
#define MAXKEPT 16
static struct { char name[MAXNAMELEN + 1]; int keeper; } kept[MAXKEPT];
static int nkept = 0;

static int keeperOf(const char * name) {
  int i;
  for (i = 0; i < nkept; i++)
    if (!strcmp(kept[i].name, name)) return kept[i].keeper;
  return -1;
}

static int parentOf(int pid) {
  static mynos_process_t ps[1024];
  int i, n = mynos_processes(ps, sizeof ps / sizeof ps[0]);
  for (i = 0; i < n; i++)
    if (ps[i].pid == pid) return ps[i].ppid;
  return -1;
}

/* ---- fences (mynos-belk, doc/decisions/fence-services.md) ----
   The services a confined namespace may look up, as mountd says them
   (its profile's, and those its folders are of). The answer to such a
   lookup is also the grant: the kernel lets that namespace connect to that
   port. The other names are not there, and the log says who asked for
   one, once a name. Names registered inside the namespace are its own */
#define FENCES 32
#define FENCED 48
static struct fence {
  int ns;                                       /* 0: free */
  int n, nrefused;
  char name[FENCED][MAXNAMELEN + 1];
  char refused[FENCED][MAXNAMELEN + 1];
} fences[FENCES];

static int confined(int pid) { return mynos_namespace(MYNOS_NS_CONFINED, pid, 0) != 0; }

static struct fence * fence_of(int ns)
{
  int i;
  for (i = 0; i < FENCES; i++) if (fences[i].ns == ns) return &fences[i];
  return NULL;
}

static int in_fence(struct fence * f, const char * name)
{
  int i;
  for (i = 0; f && i < f->n; i++) if (!strcmp(f->name[i], name)) return 1;
  return 0;
}

/* a place for namespace ns: its own, a free one, or one of a namespace that
   nobody is in any more */
static struct fence * fence_for(int ns)
{
  static mynos_process_t ps[1024];
  struct fence * f = fence_of(ns);
  int i, k, n;
  if (f == NULL) f = fence_of(0);
  if (f == NULL) {
    n = mynos_processes(ps, sizeof ps / sizeof ps[0]);
    for (k = 0; k < FENCES && f == NULL; k++) {
      for (i = 0; i < n && mynos_namespace(MYNOS_NS_OF, ps[i].pid, 0) != fences[k].ns; i++) ;
      if (i == n) f = &fences[k];
    }
  }
  if (f && f->ns != ns) { f->ns = ns; f->nrefused = 0; }
  if (f) f->n = 0;
  return f;
}

/* a name that is not in the fence: said once */
static void refused(int ns, const char * name, int pid)
{
  struct fence * f = fence_of(ns);
  int i;
  for (i = 0; f && i < f->nrefused; i++) if (!strcmp(f->refused[i], name)) return;
  if (f && f->nrefused < FENCED) strcpy(f->refused[f->nrefused++], name);
  mynos_log("registry: %s: not for namespace %d (pid %d): its profile does not name it\n", name, ns, pid);
}

/* the port of the name seen from ns, -1 if none; *own: it is of that
   namespace itself */
static int holder(const char * name, int ns, int user, int * own)
{
  struct table_entry_s * e;
  int port = -1;
  *own = 0;
  if (strchr(name, '@')) return opened(name, user);
  mynos_P(registry.sem);
  for (e = registry.head; e != NULL; e = e->next)
    if (!strcmp(e->name, name) && theirs(e, user) && (e->ns == ns || (e->ns == 0 && (port < 0 || e->user == 0)))) {
      port = e->port;
      if (e->ns == ns && (ns != 0 || e->user == 0)) { *own = 1; break; }
    }
  mynos_V(registry.sem);
  return port;
}

/* ---- registry/1 (mynos_registry.h): typed IPC ---- */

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

static void reply_int(int channel, int v)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, v);
  send_reply(channel, &w);
}

static const wire_request_doc requests[] = {
  { 0, "register", "name:S", "I",
    "Register a name: a new port, the caller's; the name is the caller's while it "
    "runs. No \"@\" in it." },
  { 1, "lookup", "name:S", "I",
    "The port of a name: the caller's user's or the system's. NAME@NUMBER: that user's, "
    "if its program opened it to the others." },
  { 1, "list", "U", "L<(name:S,port:I,owner:I)>",
    "Every name the caller sees (its namespace's and the system's), with its port and "
    "the process that registered it." },
  { 0, "keep", "name:S", "U",
    "Keep a name: from now on only the caller's children may register it (init's, for a "
    "service with more than one provider). For a process with the io privilege." },
  { 0, "unregister", "name:S", "U",
    "Give a name back: only the process that registered it; its port stays the caller's "
    "(to free)." },
  { 0, "allow", "(ns:I,names:L<S>)", "U",
    "The services a confined namespace may look up: the others are not there for it, "
    "and the kernel refuses their ports. For mountd, which reads the profile." },
  { 1, "opened", "U", "L<(name:S,user:I,owner:I)>",
    "The names the users' programs opened to the other users, whose each is (a user's "
    "number) and the process that registered it: looked up as NAME@NUMBER." },
};

static void describe(int channel)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, REGISTRY_PROTOCOL,
    "The names of the services (the registry, in C since 2002): a name gives a port "
    "to connect to. The registry itself answers at a well-known port.",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(channel, &w);
}

/* whether e is seen from namespace ns: its own, or the system's and ns
   has none of its own by that name */
static int seen(struct table_entry_s * e, int ns) {
  struct table_entry_s * o;
  /* (the system's name before a user's: as in a lookup) */
  if (e->user != 0 && e->ns == 0)
    for (o = registry.head; o != NULL; o = o->next)
      if (o->ns == 0 && o->user == 0 && !strcmp(o->name, e->name)) return 0;
  if (e->ns == ns) return 1;
  if (e->ns != 0) return 0;
  for (o = registry.head; o != NULL; o = o->next)
    if (o->ns == ns && !strcmp(o->name, e->name)) return 0;
  return 1;
}

/* the live entries the caller sees (the others dropped on the way, as in
   a lookup) */
/* (the system's programs get the system's names and no user's but as a lookup
   does: they know a service's process from here, the keeper of the secrets, the
   bridge, and a user's program of that name would be taken for it) */
static int shown(struct table_entry_s * e, int ns, int user, int fenced) {
  return seen(e, ns) && theirs(e, user) && (!fenced || e->ns == ns || !strcmp(e->name, "registry") || in_fence(fence_of(ns), e->name));
}

static void registryList(int channel, int ns, int user, int fenced) {
  struct table_entry_s ** pp, * e;
  wire_writer w;
  int n = 0;
  mynos_P(registry.sem);
  pp = &registry.head;
  while ((e = *pp) != NULL) {
    int info = mynos_processInfo(e->owner);
    if (info < 0 || !(info & MYNOS_PROC_ALIVE)) { *pp = e->next; free(e); continue; }
    pp = &e->next;
  }
  for (e = registry.head; e != NULL; e = e->next) n += shown(e, ns, user, fenced);
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, n);
  for (e = registry.head; e != NULL; e = e->next)
    if (shown(e, ns, user, fenced)) {
      wire_put_cstring(&w, e->name);
      wire_put_int(&w, e->port);
      wire_put_int(&w, e->owner);
    }
  mynos_V(registry.sem);
  send_reply(channel, &w);
}

/* the names opened to all, whose they are. In a fence: those it may look up */
static void openedList(int channel, int ns, int fenced) {
  struct table_entry_s * e;
  static char full[MAXNAMELEN + 16];
  wire_writer w;
  int n = 0, pass;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  mynos_P(registry.sem);
  for (pass = 0; pass < 2; pass++) {
    if (pass) wire_put_int(&w, n);
    for (e = registry.head; e != NULL; e = e->next) {
      if (e->user <= 0 || !mynos_portOpen(e->port)) continue;
      snprintf(full, sizeof full, "%s@%d", e->name, e->user);
      if (fenced && !in_fence(fence_of(ns), full)) continue;
      if (!pass) { n++; continue; }
      wire_put_cstring(&w, e->name);
      wire_put_int(&w, e->user);
      wire_put_int(&w, e->owner);
    }
  }
  mynos_V(registry.sem);
  send_reply(channel, &w);
}

/* serve one request on a new channel. Requests are served one at a time
   by the main thread: they are short, and the 2004 version's thread per
   request leaked its stack (and used the C library from threads that
   share their creator's TLS, mynos-l9h) */
static void serve(int channel) {
  mynos_msg_t * msg;
  wire_reader r;
  const char * id;
  unsigned int n;
  char name[MAXNAMELEN + 1];
  long long kind;

  /* a client that connects and sends nothing must not stop the registry */
  if (mynos_recv(channel, &msg, 0, 1000) < 0) {
    mynos_freeChannel(channel);
    return;
  }
  wire_reader_init(&r, msg->start, msg->size);
  id = wire_get_string(&r, &n);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n)) {
    describe(channel);
  } else if (r.error || n != strlen(REGISTRY_PROTOCOL) || memcmp(id, REGISTRY_PROTOCOL, n)) {
    reply_error(channel, "invalid: the registry speaks " REGISTRY_PROTOCOL);
  } else {
    int ns = ns_of(mynos_channelPeer(channel)), user = user_of(mynos_channelPeer(channel));
    kind = wire_get_int(&r);
    if (kind == REGISTRY_LIST) {
      registryList(channel, ns, user, confined(mynos_channelPeer(channel)) ? 1 : 0);
    } else if (kind == REGISTRY_OPENED) {
      openedList(channel, ns, confined(mynos_channelPeer(channel)) ? 1 : 0);
    } else if (kind == REGISTRY_ALLOW) {
      int info = mynos_processInfo(mynos_channelPeer(channel)), k, of = wire_get_int(&r), count = wire_get_int(&r);
      struct fence * f;
      if (info < 0 || !(info & MYNOS_PRIV_NS)) reply_error(channel, "denied: only mountd says what is in a fence");
      else if (r.error || of <= 0 || count < 0 || count > FENCED || (f = fence_for(of)) == NULL)
        reply_error(channel, "invalid: (namespace, names), 48 names and 32 namespaces at most");
      else {
        wire_writer w;
        for (k = 0; k < count; k++) wire_get_cstring(&r, f->name[k], sizeof f->name[k]);
        f->n = r.error ? 0 : count;
        /* (those that are there, at once: a program that confines itself
           has their ports already, and does not ask again) */
        for (k = 0; k < f->n; k++) {
          int own, port = holder(f->name[k], of, 0, &own);
          if (port >= 0 && !own) mynos_namespace(MYNOS_NS_GRANT, of, port);
        }
        wire_writer_init(&w);
        if (r.error) wire_reply_error(&w, "invalid: a name of 63 bytes at most"); else wire_reply_ok(&w);
        send_reply(channel, &w);
      }
    } else {
      wire_get_cstring(&r, name, sizeof name);   /* a name too long: an error */
      if (r.error || (kind != REGISTRY_REGISTER && kind != REGISTRY_LOOKUP && kind != REGISTRY_KEEP
                      && kind != REGISTRY_UNREGISTER))
        reply_error(channel, "invalid: a request of registry/1, a name of 63 bytes at most");
      else if (kind == REGISTRY_UNREGISTER) {
        int done = registryRemove(name, mynos_channelPeer(channel));
        if (done == -1) reply_error(channel, "not_found: no such name");
        else if (done == -2) reply_error(channel, "denied: the name is another process's");
        else {
          wire_writer w;
          wire_writer_init(&w);
          wire_reply_ok(&w);
          send_reply(channel, &w);
        }
      } else if (kind == REGISTRY_LOOKUP) {
        int port = registryLookUp(name, ns, user), peer = mynos_channelPeer(channel);
        if (port >= 0 && confined(peer)) {
          int own;
          holder(name, ns, user, &own);
          if (!own && (!in_fence(fence_of(ns), name) || mynos_namespace(MYNOS_NS_GRANT, ns, port) < 0)) {
            refused(ns, name, peer);
            port = -1;
          }
        }
        if (port < 0) reply_error(channel, "not_found: no such name");
        else reply_int(channel, port);
      } else if (kind == REGISTRY_KEEP) {
        int peer = mynos_channelPeer(channel), info = mynos_processInfo(peer);
        if (info < 0 || !(info & MYNOS_PRIV_IO))
          reply_error(channel, "denied: a name is kept by a process with the io privilege");
        else if (keeperOf(name) >= 0 && keeperOf(name) != peer)
          reply_error(channel, "exists: the name is kept already");
        else if (keeperOf(name) < 0 && nkept == MAXKEPT)
          reply_error(channel, "invalid: too many names kept");
        else {
          wire_writer w;
          if (keeperOf(name) < 0) {
            strcpy(kept[nkept].name, name);
            kept[nkept++].keeper = peer;
          }
          wire_writer_init(&w);
          wire_reply_ok(&w);
          send_reply(channel, &w);
        }
      } else if (strchr(name, '@')) {
        reply_error(channel, "invalid: no @ in a name: after it, a user (NAME@USER)");
      } else if (keeperOf(name) >= 0 && parentOf(mynos_channelPeer(channel)) != keeperOf(name)) {
        mynos_log("Warning registry: name %s is kept, pid %d may not have it\n", name,
                  mynos_channelPeer(channel));
        reply_error(channel, "exists: the name is kept for init's services");
      } else if (registeredIn(name, ns, user)) {
        mynos_log("Warning registry: name %s is already present\n", name);
        reply_error(channel, "exists: the name is taken");
      } else {
        /* the caller is the one at the other end of the channel */
        int owner = mynos_channelPeer(channel);
        int port = mynos_allocPort();
        if (port < 0 || owner < 0) {
          mynos_log("Warning registry: allocPort %d, caller %d\n", port, owner);
          if (port >= 0) mynos_freePort(port);
          reply_error(channel, "invalid: no port");
        } else {
          mynos_namespace(MYNOS_NS_NAMED, port, 0);
          mynos_changePortOwner(port, owner);
          insertIntoRegistry(name, port, owner, ns);
          reply_int(channel, port);
        }
      }
    }
  }
  mynos_freeMsg(&msg);
  mynos_freeChannel(channel);
}

int main() {
  int port;
  int channel;
  int req = 1;

  initRegistry();

  mynos_log("Registry: registering my port\n");
  port = mynos_allocPortP(MYNOS_PORT_REGISTRY);
  if (port < 0) {
    mynos_log("Error registry allocating port: %d\n", port);
    exit(-1);
  }

  /* itself, by name: so that it can be described like any service */
  insertIntoRegistry("registry", port, getpid(), 0);

  mynos_log("Registry: waiting requests\n");
  while (1) {
    req++;
    // wait for connection
    channel = mynos_listenPort(port);
    if (channel < 0)
      mynos_log("Warning registry listening port: %d\n", channel);
    else {
      serve(channel);
    }
  }

  return 0;
}
