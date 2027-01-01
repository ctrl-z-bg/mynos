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
 * Pseudo-terminals (mynos-67e9, doc/decisions/pty.md): the master's side.
 * A program that opens one serves a console, ptsN in the registry, in
 * console/1 (mynos_console.h), as a Terminal window (gui/terminal.ml) and
 * sshd do: what its programs write is read from the master, what is written
 * to the master are their keys, edited by lines here unless they ask for
 * raw ones. A thread for each serves it; one for all looks every TICK_MS
 * whether a read's time is over and whether its programs have ended, which
 * the master's reads then say (EIO, as Linux's).
 *
 * The names are the registry's while the process runs: a pty closed is used
 * again. After a fork the child has no masters (their threads are the
 * parent's); after execve or its end, the slaves read the end.
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <pty.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <utmp.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <mynos.h>
#include <mynos_console.h>
#include <mynos_registry.h>
#include <mynos_wire.h>
#include "fdhooks.h"
#include "inside.h"
#include "own_alloc.h"

#define NAMES    256                    /* pts0 to pts255, in the system */
#define LINE     4096
#define CLIENTS  64
#define WAITING  32
#define ROOM     65536                  /* output not read yet: then its writers wait */
#define TICK_MS  100

struct bytes { char * p; size_t n, room; };

struct mode { int bits, vmin, vtime; };

struct pty {
  struct pty * next;
  int n, port, pid;                     /* pid: whose it is (not a fork's) */
  int open;                             /* the master is */
  int slaves;                           /* descriptors of ours on the slave */
  int had, hung;                        /* it has had a program; all have ended */
  struct bytes in, out;                 /* to the programs; to the master */
  char line[LINE];
  size_t len;
  int eof;                              /* Ctrl-D: one read gets the end */
  struct mode mode;
  struct termios tio;                   /* as the master is told */
  int cols, rows;
  int leader, foreground;
  int user;                             /* 0, or whose session the system's process has here (mynos_forkptyFor) */
  int clients[CLIENTS], nclients;
  struct read { int ch, max, caller; long long end; } reads[WAITING];
  int nreads;
  int writers[WAITING], nwriters;       /* answered when there is room */
  struct { int pid; struct mode mode; } stopped[8];
};

static struct pty * ptys;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t opened = PTHREAD_COND_INITIALIZER;
static int ticking;                     /* the pid that has the tick's thread */

static long long ms_now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

static void put(struct bytes * b, const void * p, size_t n)
{
  if (b->n + n > b->room) {
    size_t room = b->room ? b->room : 1024;
    char * q;
    while (room < b->n + n) room *= 2;
    if ((q = realloc(b->p, room)) == NULL) return;
    b->p = q;
    b->room = room;
  }
  memcpy(b->p + b->n, p, n);
  b->n += n;
}

static void take(struct bytes * b, size_t n)
{
  memmove(b->p, b->p + n, b->n -= n);
}

/* ---- answers ---- */

static void start_ok(wire_writer * w)
{
  wire_writer_init(w);
  wire_reply_ok(w);
}

static void answer(int ch, wire_writer * w)
{
  if (!w->error) mynos_send(ch, w->buf, w->len, 0);
  wire_writer_free(w);
  mynos_freeChannel(ch);
}

static void answer_unit(int ch)
{
  wire_writer w;
  start_ok(&w);
  answer(ch, &w);
}

static void answer_bytes(int ch, const char * p, size_t n)
{
  wire_writer w;
  start_ok(&w);
  wire_put_string(&w, p, n);
  answer(ch, &w);
}

static void answer_error(int ch, const char * why)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, why);
  answer(ch, &w);
}

/* ---- all below with the lock held ---- */

/* what the programs write: "\n" as "\r\n" unless they said not to */
static void output(struct pty * t, const char * s, size_t n)
{
  size_t i, from = 0;
  if (!(t->mode.bits & CONSOLE_RAWOUT))
    for (i = 0; i < n; i++)
      if (s[i] == '\n') {
        put(&t->out, s + from, i - from);
        put(&t->out, "\r\n", 2);
        from = i + 1;
      }
  put(&t->out, s + from, n - from);
}

static int stopped(int pid)
{
  int f = mynos_processInfo(pid);
  return f >= 0 && (f & MYNOS_PROC_STOPPED);
}

static int alive(int pid)
{
  int f = mynos_processInfo(pid);
  return f >= 0 && (f & MYNOS_PROC_ALIVE);
}

/* whether a process may read: there is no group in front, or it is in it (or
   in the system's, which nobody put in one) */
static int in_front(struct pty * t, int pid)
{
  int g, s;
  if (t->foreground >= 0 || pid <= 0) return 1;
  g = mynos_group(MYNOS_GROUP_OF, pid, 0);
  if (g < 0 || g == MYNOS_GROUP_SYSTEM || g == -t->foreground) return 1;
  /* (one of another session: not its terminal, as Unix's controlling one;
     a tmux server, given the terminal by its client) */
  s = mynos_group(MYNOS_SESSION_OF, -t->foreground, 0);
  return s >= 0 && mynos_group(MYNOS_SESSION_OF, pid, 0) != s;
}

/* the reads that wait, given what there is; one of a program that has ended
   takes nothing, one of a program stopped, or not in front, waits */
static void serve_reads(struct pty * t)
{
  long long now = ms_now();
  int i, k = 0;
  for (i = 0; i < t->nreads; i++) {
    struct read r = t->reads[i];
    if (!t->open || (r.caller > 0 && !alive(r.caller))) answer_bytes(r.ch, "", 0);
    else if (r.caller > 0 && (stopped(r.caller) || !in_front(t, r.caller))) t->reads[k++] = r;
    else if (t->in.n) {
      size_t n = t->in.n < (size_t)r.max ? t->in.n : (size_t)r.max;
      char * e;
      /* a line at a time */
      if (t->mode.bits & CONSOLE_CANON && (e = memchr(t->in.p, '\n', n))) n = e + 1 - t->in.p;
      answer_bytes(r.ch, t->in.p, n);
      take(&t->in, n);
    }
    else if (t->eof) { t->eof = 0; answer_bytes(r.ch, "", 0); }
    else if (r.end && now >= r.end) answer_bytes(r.ch, "", 0);
    else t->reads[k++] = r;
  }
  t->nreads = k;
}

static void set_mode(struct pty * t, struct mode m)
{
  /* what was typed of a line not ended is input now, as on a Unix terminal;
     one typed unseen (a password) is not */
  if (t->mode.bits & CONSOLE_CANON && !(m.bits & CONSOLE_CANON)) {
    if (t->mode.bits & CONSOLE_ECHO) put(&t->in, t->line, t->len);
    t->len = 0;
  }
  t->mode = m;
}

static struct mode cooked(void)
{
  struct mode m = { CONSOLE_CANON | CONSOLE_ECHO, 1, 0 };
  return m;
}

/* the mode as the master's termios, and back */
static void to_termios(struct pty * t)
{
  tcflag_t l = t->tio.c_lflag & ~(ICANON | ECHO | ISIG);
  if (t->mode.bits & CONSOLE_CANON) l |= ICANON;
  if (t->mode.bits & CONSOLE_ECHO) l |= ECHO;
  if (!(t->mode.bits & CONSOLE_NOSIG) || (t->tio.c_lflag & ISIG && t->tio.c_cc[VINTR] != 3)) l |= ISIG;
  t->tio.c_lflag = l;
  if (t->mode.bits & CONSOLE_RAWOUT) t->tio.c_oflag &= ~(OPOST | ONLCR);
  else t->tio.c_oflag |= OPOST | ONLCR;
  t->tio.c_cc[VMIN] = t->mode.vmin;
  t->tio.c_cc[VTIME] = t->mode.vtime;
}

static void from_termios(struct pty * t, const struct termios * s)
{
  struct mode m;
  m.bits = (s->c_lflag & ICANON ? CONSOLE_CANON : 0) | (s->c_lflag & ECHO ? CONSOLE_ECHO : 0) |
    (s->c_lflag & ISIG && s->c_cc[VINTR] == 3 ? 0 : CONSOLE_NOSIG) |   /* (another interrupt: Ctrl-C a key, as the console's) */
    (!(s->c_oflag & OPOST) || !(s->c_oflag & ONLCR) ? CONSOLE_RAWOUT : 0);
  m.vmin = s->c_cc[VMIN];
  m.vtime = s->c_cc[VTIME];
  set_mode(t, m);
  t->tio = *s;
}

static void client(struct pty * t, int pid)
{
  int i;
  if (pid <= 0 || pid == t->pid) return;
  t->had = 1;
  t->hung = 0;
  for (i = 0; i < t->nclients; i++) if (t->clients[i] == pid) return;
  if (t->nclients < CLIENTS) t->clients[t->nclients++] = pid;
}

/* Ctrl-C, Ctrl-Z: to the program in the foreground and all it started */
static void interrupt(struct pty * t)
{
  int f = t->foreground, i, k = 0;
  t->len = t->in.n = 0;
  output(t, "^C\n", 3);
  /* a read of one in front that handles SIGINT ends: EINTR */
  for (i = 0; i < t->nreads; i++) {
    struct read r = t->reads[i];
    int flags = r.caller > 0 ? mynos_processInfo(r.caller) : 0;
    if (flags > 0 && (flags & MYNOS_PROC_SIGINT) &&
        (f > 0 ? r.caller == f : mynos_group(MYNOS_GROUP_OF, r.caller, 0) == -f))
      answer_error(r.ch, "interrupted");
    else t->reads[k++] = r;
  }
  t->nreads = k;
  mynos_signalTree(t->foreground, SIGINT);
}

static void stop(struct pty * t)
{
  int pid = t->foreground, i;
  if (pid < 0) {                        /* a group: its shell sees to the rest */
    t->len = t->in.n = 0;
    output(t, "^Z\n", 3);
    mynos_signalTree(pid, SIGTSTP);
    return;
  }
  mynos_signalTree(pid, SIGTSTP);
  if (!stopped(pid)) return;
  t->len = t->in.n = 0;
  output(t, "^Z\n", 3);
  t->foreground = 0;
  for (i = 0; i < 7 && t->stopped[i].pid && alive(t->stopped[i].pid); i++) ;
  t->stopped[i].pid = pid;
  t->stopped[i].mode = t->mode;
  set_mode(t, cooked());
}

/* keys, written to the master */
static void keys(struct pty * t, const char * s, size_t n)
{
  size_t i;
  int raw, echo, isig;
  for (i = 0; i < n; i++) {
    char c = s[i];
    raw = !(t->mode.bits & CONSOLE_CANON);
    echo = t->mode.bits & CONSOLE_ECHO;
    isig = !(t->mode.bits & CONSOLE_NOSIG);
    if (isig && c == 3 && t->foreground) interrupt(t);
    else if (isig && c == 28 && t->foreground < 0) mynos_signalTree(t->foreground, SIGQUIT);
    else if (isig && c == 26 && t->foreground && t->foreground != t->leader) stop(t);
    else if (raw) {
      put(&t->in, &c, 1);
      if (echo && (unsigned char)c >= ' ') output(t, &c, 1);
    }
    else if (c == '\r' || c == '\n') {
      if (echo) output(t, "\n", 1);
      put(&t->in, t->line, t->len);
      put(&t->in, "\n", 1);
      t->len = 0;
    }
    else if (c == 127 || c == 8 || c == 21) {     /* Backspace; Ctrl-U: all */
      while (t->len) {
        while (t->len > 1 && (t->line[t->len - 1] & 0xC0) == 0x80) t->len--;     /* (UTF-8) */
        t->len--;
        if (echo) output(t, "\b \b", 3);
        if (c != 21) break;
      }
    }
    else if (c == 4) {                  /* Ctrl-D */
      if (t->len) { put(&t->in, t->line, t->len); t->len = 0; }
      else t->eof = 1;
    }
    else if (t->len < LINE) {
      t->line[t->len++] = c;
      if (echo && ((unsigned char)c >= ' ' || c == '\t')) output(t, &c, 1);
    }
  }
  serve_reads(t);
}

/* ---- a program's request ---- */

static int parent_of(int pid)
{
  static mynos_process_t ps[256];       /* (under the lock) */
  int n = mynos_processes(ps, 256), i;
  for (i = 0; i < n; i++) if (ps[i].pid == pid) return ps[i].ppid;
  return -1;
}

/* A user's pty is reached by that user's programs only: the kernel's (its port).
   The system's is a port for all: one that holds a user's session (login -t)
   answers that user, the system, and who descends from us, whom su made
   another's there */
static int allowed(struct pty * t, int caller)
{
  int u, i, p;
  if (!t->user) return 1;
  u = mynos_userOf(caller);
  if (u == 0 || u == t->user) return 1;
  for (i = 0, p = caller; i < 64 && p > 1; i++) if ((p = parent_of(p)) == t->pid) return 1;
  return 0;
}

static void request(struct pty * t, int ch, wire_reader * r)
{
  int caller = mynos_channelPeer(ch), kind;
  wire_writer w;
  if (wire_check_protocol(r, CONSOLE_PROTOCOL) != 0) { answer_error(ch, "protocol: console/1"); return; }
  kind = wire_get_int(r);
  if (!t->open) {                       /* hung up */
    if (kind == CONSOLE_READ && !r->error) answer_bytes(ch, "", 0);
    else answer_error(ch, "hung up");
    return;
  }
  if (!allowed(t, caller)) { answer_error(ch, "denied: another user's"); return; }
  client(t, caller);
  switch (kind) {
  case CONSOLE_READ: {
    int max = wire_get_int(r);
    struct read * q = &t->reads[t->nreads];
    if (r->error || t->nreads == WAITING) break;
    q->ch = ch;
    q->max = max < 1 ? 1 : max;
    q->caller = caller;
    q->end = !(t->mode.bits & CONSOLE_CANON) && t->mode.vmin == 0 ? ms_now() + t->mode.vtime * 100 : 0;
    t->nreads++;
    /* from behind: stopped, its read goes on when it is in front (fg) */
    if (!in_front(t, caller)) mynos_signalTree(-mynos_group(MYNOS_GROUP_OF, caller, 0), SIGTTIN);
    serve_reads(t);
    return;
  }
  case CONSOLE_MODE: {
    struct mode m;
    m.bits = wire_get_int(r);
    m.vmin = wire_get_int(r);
    m.vtime = wire_get_int(r);
    if (r->error) break;
    set_mode(t, m);
    to_termios(t);
    answer_unit(ch);
    serve_reads(t);
    return;
  }
  case CONSOLE_KEYMAP:
    start_ok(&w);
    wire_put_int(&w, CONSOLE_LAYOUT_US);
    answer(ch, &w);
    return;
  case CONSOLE_WRITE: {
    unsigned int n;
    const char * s = wire_get_string(r, &n);
    if (r->error) break;
    output(t, s, n);
    if (t->out.n > ROOM && t->nwriters < WAITING) t->writers[t->nwriters++] = ch;
    else answer_unit(ch);
    return;
  }
  case CONSOLE_FOREGROUND: {
    int pid = wire_get_int(r), i;
    if (r->error) break;
    if (pid < 0) {                      /* a group of the caller's session */
      static mynos_process_t ps[256];
      int n = mynos_processes(ps, 256), s = mynos_group(MYNOS_SESSION_OF, caller, 0);
      for (i = 0; i < n && !(mynos_group(MYNOS_GROUP_OF, ps[i].pid, 0) == -pid &&
                             mynos_group(MYNOS_SESSION_OF, ps[i].pid, 0) == s); i++) ;
      if (i == n || pid == -MYNOS_GROUP_SYSTEM) { answer_error(ch, "no such group"); return; }
      t->foreground = pid;
      answer_unit(ch);
      serve_reads(t);
      return;
    }
    if (pid == caller && !t->leader) t->leader = pid;
    if (pid == 0 || pid == caller || parent_of(pid) == caller) {
      t->foreground = pid;
      client(t, pid);
      for (i = 0; pid && i < 8; i++)    /* stopped by Ctrl-Z, it goes on (fg) */
        if (t->stopped[i].pid == pid) { set_mode(t, t->stopped[i].mode); t->stopped[i].pid = 0; }
      to_termios(t);
    }
    answer_unit(ch);
    serve_reads(t);
    return;
  }
  case CONSOLE_SIZE:
    start_ok(&w);
    wire_put_int(&w, t->cols);
    wire_put_int(&w, t->rows);
    answer(ch, &w);
    return;
  case CONSOLE_FRONT:
    start_ok(&w);
    wire_put_int(&w, t->foreground);
    answer(ch, &w);
    return;
  case CONSOLE_READY:
    start_ok(&w);
    wire_put_bool(&w, t->in.n > 0 || t->eof);
    answer(ch, &w);
    return;
  }
  answer_error(ch, "invalid request");
}

static void * serve(void * arg)
{
  struct pty * t = arg;
  for (;;) {
    int ch = mynos_listenPort(t->port);
    mynos_msg_t * msg;
    wire_reader r;
    if (ch < 0) { mynos_sleep(10000); continue; }
    if (mynos_recv(ch, &msg, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    wire_reader_init(&r, msg->start, msg->size);
    pthread_mutex_lock(&lock);
    request(t, ch, &r);
    pthread_mutex_unlock(&lock);
    mynos_freeMsg(&msg);
    __mynos_events_moved();
  }
  return NULL;
}

/* whether any program that had the slave still runs, or one it started: 1
   if that has just changed to none */
static int look(struct pty * t)
{
  static mynos_process_t ps[256];
  int n = mynos_processes(ps, 256), i, j, k = 0;
  for (i = 0; i < t->nclients; i++)
    for (j = 0; j < n; j++) if (ps[j].ppid == t->clients[i]) client(t, ps[j].pid);
  for (i = 0; i < t->nclients; i++) {
    for (j = 0; j < n && ps[j].pid != t->clients[i]; j++) ;
    if (j < n) t->clients[k++] = t->clients[i];
  }
  t->nclients = k;
  if (!t->had || k || t->slaves || t->hung) return 0;
  return t->hung = 1;
}

static void * tick(void * arg)
{
  (void)arg;
  for (;;) {
    struct pty * t;
    int any = 0, moved = 0;
    pthread_mutex_lock(&lock);
    for (t = ptys; t; t = t->next) if (t->open) any = 1;
    if (!any) pthread_cond_wait(&opened, &lock);
    for (t = ptys; t; t = t->next)
      if (t->open) {
        if (t->nreads) serve_reads(t);
        if (look(t)) moved = 1;
      }
    pthread_mutex_unlock(&lock);
    if (moved) __mynos_events_moved();
    mynos_sleep(TICK_MS * 1000);
  }
  return NULL;
}

/* ---- the master's descriptor ---- */

/* the master, in the process that serves it */
#define MINE(T) if ((T)->pid != getpid()) { errno = EIO; return -1; }

static short m_ready(void * of)
{
  struct pty * t = of;
  short ev;
  if (t->pid != getpid()) return POLLHUP;
  pthread_mutex_lock(&lock);
  ev = (t->out.n ? POLLIN | POLLRDNORM : 0) | (t->hung ? POLLHUP : POLLOUT | POLLWRNORM);
  pthread_mutex_unlock(&lock);
  return ev;
}

static ssize_t m_read(void * of, void * buf, size_t n, int nonblock)
{
  struct pty * t = of;
  int i;
  (void)nonblock;                       /* (event.c waits, or not) */
  MINE(t)
  pthread_mutex_lock(&lock);
  if (!t->out.n) {
    errno = t->hung ? EIO : EAGAIN;
    pthread_mutex_unlock(&lock);
    return -1;
  }
  if (n > t->out.n) n = t->out.n;
  memcpy(buf, t->out.p, n);
  take(&t->out, n);
  if (t->out.n <= ROOM) {
    for (i = 0; i < t->nwriters; i++) answer_unit(t->writers[i]);
    t->nwriters = 0;
  }
  pthread_mutex_unlock(&lock);
  return n;
}

static ssize_t m_write(void * of, const void * buf, size_t n, int nonblock)
{
  struct pty * t = of;
  (void)nonblock;
  MINE(t)
  pthread_mutex_lock(&lock);
  keys(t, buf, n);
  pthread_mutex_unlock(&lock);
  __mynos_events_moved();               /* (the echo) */
  return n;
}

/* (event.c's lock is held: no __mynos_events_moved here) */
static void m_close(void * of)
{
  struct pty * t = of;
  int i;
  if (t->pid != getpid()) return;
  pthread_mutex_lock(&lock);
  t->open = 0;
  serve_reads(t);
  for (i = 0; i < t->nwriters; i++) answer_error(t->writers[i], "hung up");
  t->nwriters = 0;
  if (t->foreground > 0 && t->foreground != t->leader) mynos_signalTree(t->foreground, SIGHUP);
  if (t->leader > 0) mynos_signalTree(t->leader, SIGHUP);
  pthread_mutex_unlock(&lock);
}

static void resize(struct pty * t, const struct winsize * w)
{
  int i;
  if (t->cols == w->ws_col && t->rows == w->ws_row) return;
  t->cols = w->ws_col;
  t->rows = w->ws_row;
  for (i = 0; i < t->nclients; i++) mynos_signal(t->clients[i], SIGWINCH);
}

static int m_ioctl(void * of, int req, void * arg)
{
  struct pty * t = of;
  int r = 0;
  MINE(t)
  pthread_mutex_lock(&lock);
  switch (req) {
  case TIOCGPTN: *(unsigned int *)arg = t->n; break;
  case TIOCSPTLCK: break;
  case TCGETS: *(struct termios *)arg = t->tio; break;
  case TCSETS: case TCSETSW: case TCSETSF: from_termios(t, arg); serve_reads(t); break;
  case TIOCGWINSZ:
    memset(arg, 0, sizeof(struct winsize));
    ((struct winsize *)arg)->ws_col = t->cols;
    ((struct winsize *)arg)->ws_row = t->rows;
    break;
  case TIOCSWINSZ: resize(t, arg); break;
  case FIONREAD: *(int *)arg = t->out.n; break;
  default: r = -1;
  }
  pthread_mutex_unlock(&lock);
  if (r) errno = ENOTTY;
  return r;
}

static const struct mynos_source master_source = { m_ready, m_read, m_close, m_write, m_ioctl };

static struct pty * named(const char * name)
{
  struct pty * t;
  int pid = getpid();
  for (t = ptys; t; t = t->next)
    if (t->pid == pid && t->open && !strncmp(name, "pts", 3) && atoi(name + 3) == t->n) return t;
  return NULL;
}

static void local(const char * name, int more)
{
  struct pty * t;
  pthread_mutex_lock(&lock);
  if ((t = named(name))) t->slaves += more;
  pthread_mutex_unlock(&lock);
}

/* a program of ours that has it, before it says anything */
static void child(const char * name, int pid)
{
  struct pty * t;
  pthread_mutex_lock(&lock);
  if (name && (t = named(name))) {
    client(t, pid);
    if (!t->leader) t->leader = t->foreground = pid;
  }
  pthread_mutex_unlock(&lock);
}

static int size(const char * name, const void * w)
{
  struct pty * t;
  pthread_mutex_lock(&lock);
  if ((t = named(name))) resize(t, w);
  pthread_mutex_unlock(&lock);
  return t ? 0 : -1;
}

/* a fork: the lock not held by a thread the child does not have */
static void before_fork(void) { pthread_mutex_lock(&lock); }
static void after_fork(void) { pthread_mutex_unlock(&lock); }

static int thread(void * (*f)(void *), void * arg)
{
  pthread_t th;
  pthread_attr_t a;
  sigset_t all, was;
  int e;
  pthread_attr_init(&a);
  pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
  pthread_attr_setstacksize(&a, 65536);
  sigfillset(&all);
  pthread_sigmask(SIG_BLOCK, &all, &was);
  e = pthread_create(&th, &a, f, arg);
  pthread_sigmask(SIG_SETMASK, &was, NULL);
  pthread_attr_destroy(&a);
  return e;
}

/* a pty: a closed one of ours, or a new name; NULL with errno */
static struct pty * take_pty(void)
{
  struct pty * t;
  int pid = getpid(), n;
  for (t = ptys; t; t = t->next) if (t->pid == pid && !t->open) break;
  if (!t) {
    char name[16];
    int port = -1;
    for (n = 0; n < NAMES; n++) {
      sprintf(name, "pts%d", n);
      if (mynos_registryLookUp(name) < 0 && (port = mynos_registryRegister(name)) >= 0) break;
    }
    if (n == NAMES) { errno = EAGAIN; return NULL; }
    if ((t = calloc(1, sizeof *t)) == NULL) return NULL;
    t->n = n;
    t->port = port;
    t->pid = pid;
    if ((errno = thread(serve, t))) { free(t); return NULL; }
    t->next = ptys;
    ptys = t;
  }
  t->in.n = t->out.n = t->len = 0;
  t->slaves = t->had = t->hung = t->eof = t->leader = t->foreground = t->nclients = t->user = 0;
  memset(t->stopped, 0, sizeof t->stopped);
  t->mode = cooked();
  __mynos_console_termios(&t->tio);
  t->cols = 80;
  t->rows = 24;
  t->open = 1;
  if (ticking != pid && thread(tick, NULL) == 0) ticking = pid;
  pthread_cond_signal(&opened);
  return t;
}

static int ptmx(int flags)
{
  static int told;
  struct pty * t;
  int fd;
  if (!__atomic_exchange_n(&told, 1, __ATOMIC_RELAXED)) pthread_atfork(before_fork, after_fork, after_fork);
  pthread_mutex_lock(&lock);
  t = take_pty();
  pthread_mutex_unlock(&lock);
  if (!t) return -1;
  if ((fd = __mynos_source_fd(&master_source, t, (flags & O_NONBLOCK) != 0)) < 0) {
    int e = errno;
    m_close(t);
    errno = e;
  }
  return fd;
}

__attribute__((constructor)) static void hooks(void)
{
  __mynos_ptmx = ptmx;
  __mynos_pts_local = local;
  __mynos_pts_child = child;
  __mynos_pts_size = size;
}

/* ---- POSIX ---- */

int posix_openpt(int flags)
{
  return ptmx(flags);
}

int grantpt(int fd)
{
  unsigned int n;
  return ioctl(fd, TIOCGPTN, &n);
}

int unlockpt(int fd)
{
  int unlock = 0;
  return ioctl(fd, TIOCSPTLCK, &unlock);
}

int ptsname_r(int fd, char * s, size_t n)
{
  unsigned int i;
  if (ioctl(fd, TIOCGPTN, &i) < 0) return errno;
  if (snprintf(s, n, "/dev/pts/%u", i) >= (int)n) return errno = ERANGE;
  return 0;
}

char * ptsname(int fd)
{
  static char s[32];
  return ptsname_r(fd, s, sizeof s) ? NULL : s;
}

int openpty(int * m, int * s, char * name, const struct termios * tio, const struct winsize * ws)
{
  char path[32];
  int a = ptmx(O_RDWR), b;
  if (a < 0) return -1;
  if (ptsname_r(a, path, sizeof path) || (b = open(path, O_RDWR)) < 0) { close(a); return -1; }
  if (tio) { tcsetattr(a, TCSANOW, tio); tcsetattr(b, TCSANOW, tio); }
  if (ws) ioctl(a, TIOCSWINSZ, ws);
  if (name) strcpy(name, path);
  *m = a;
  *s = b;
  return 0;
}

static int fork_in(int * m, char * name, const struct termios * tio, const struct winsize * ws, int user)
{
  int a, b;
  pid_t pid;
  if (openpty(&a, &b, name, tio, ws) < 0) return -1;
  /* (before anything runs in it, or anybody has asked: no moment when it is all's) */
  if (user) {
    struct pty * t;
    unsigned int n;
    ioctl(a, TIOCGPTN, &n);
    pthread_mutex_lock(&lock);
    for (t = ptys; t; t = t->next) if (t->pid == getpid() && t->open && t->n == (int)n) t->user = user;
    pthread_mutex_unlock(&lock);
  }
  if ((pid = fork()) < 0) { int e = errno; close(a); close(b); errno = e; return -1; }
  if (pid == 0) {
    close(a);
    if (login_tty(b)) _exit(127);
    return 0;
  }
  child(__mynos_pts_name(b), pid);
  close(b);
  *m = a;
  return pid;
}

int forkpty(int * m, char * name, const struct termios * tio, const struct winsize * ws)
{
  return fork_in(m, name, tio, ws, 0);
}

int mynos_forkptyFor(int * m, int user)
{
  return fork_in(m, NULL, NULL, NULL, user);
}
