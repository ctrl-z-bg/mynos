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
 * File I/O of MyNOS programs, in user space (doc/decisions/terminal.md).
 *
 * These functions replace the C library's ones at static link time: libmynos
 * comes before the libc on the link line, and musl keeps
 * one function per object file. They turn I/O into IPC with the services
 * and pass the rest to the kernel:
 *   - standard input (fd 0) is read from the console service;
 *   - files live on the file services (protocol: mynos_fs.h) and get
 *     names from FD_BASE up (fdhooks.h). Which service has a path, and the path
 *     inside it, the mount table of the process's namespace says: mountd
 *     keeps it (mount/1, mynos_mount.h; mynos-ewyy.1,
 *     doc/decisions/filesystem.md), a copy is kept here and read again
 *     when the kernel's generation of the tables moves on. Before mountd
 *     has registered (init's start), / is the RAM disk (memrofs). A
 *     folder's listing also shows the mount points in it;
 *   - sockets (socket.c, over the network service) get descriptors from
 *     SOCK_FD_BASE up: read, write and close pass them on (fdhooks.h);
 *   - everything else (stdout, stderr, and the kernel's own single file
 *     when there is no memrofs) goes to the kernel.
 * The C library's stdio reaches them too (stdio.c replaces its internal
 * I/O functions); the OCaml runtime uses open/read/write/lseek/close/stat
 * directly.
 */

#define _GNU_SOURCE
#include <dirent.h>
#include <poll.h>
#include <signal.h>
#include <sys/select.h>
#include <sys/resource.h>
#include <errno.h>
#include <limits.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>
#include <pthread.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <link.h>
#include <sys/random.h>
#include <sys/uio.h>
#include <sys/file.h>
#include <sys/auxv.h>
#include <math.h>
#include <termios.h>
#include <mynos.h>
#include <mynos_console.h>
#include <mynos_fs.h>
#include <mynos_mount.h>
#include <mynos_wire.h>
#include <stdint.h>
#include "fdhooks.h"
#include "inside.h"
#include "own_alloc.h"

/* the sockets' (socket.c), once a program has made one */
const struct mynos_sock_ops * __mynos_sock_ops;
#define SOCKET(fd) (__mynos_sock_ops && __mynos_sock_ops->owns(fd))

/* the eventfds' (event.c), once a program has made one */
const struct mynos_event_ops * __mynos_event_ops;
#define EVENT(fd) (__mynos_event_ops && __mynos_event_ops->owns(fd))

/* a descriptor of ours (a file's or a socket's) that is not open: the
   kernel would take it for its own file, or write it on the screen */
#define CLOSED(fd, slot) ((slot) < 0 && (fd) >= FD_BASE)

/* name of the bytecode file the kernel serves (GRUB module 1), used by
   ocamlrun when no other program is named */
#define KERNEL_BYTECODE "mynos_bytecode"

/* ---- raw Linux system calls, independent of the C library ---- */

#if defined(__aarch64__)
/* AArch64: svc #0, the generic numbers (doc/decisions/aarch64.md); open
   is openat from the current directory */
#define NR_read 63
#define NR_write 64
#define NR_openat 56
#define NR_close 57
#define NR_fstat 80
#define NR_lseek 62
#define NR_ioctl 29
#define NR_fcntl 25
#define NR_clock_gettime 113
#define NR_exit_group 94
static long sys4(long n, long a, long b, long c, long d)
{
  register long x8 __asm__("x8") = n;
  register long x0 __asm__("x0") = a;
  register long x1 __asm__("x1") = b;
  register long x2 __asm__("x2") = c;
  register long x3 __asm__("x3") = d;
  __asm__ volatile ("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3) : "memory");
  return x0;
}
#define NR_open (-1)
static long sys3(long n, long a, long b, long c)
{
  if (n == NR_open) return sys4(NR_openat, -100, a, b, c);    /* AT_FDCWD */
  return sys4(n, a, b, c, 0);
}
#elif defined(__x86_64__)
/* x86-64: syscall, its own numbers (doc/decisions/x86-64.md) */
#define NR_read 0
#define NR_write 1
#define NR_open 2
#define NR_close 3
#define NR_fstat 5
#define NR_lseek 8
#define NR_ioctl 16
#define NR_fcntl 72
#define NR_clock_gettime 228
#define NR_exit_group 231
static long sys3(long n, long a, long b, long c)
{
  long ret;
  __asm__ volatile ("syscall" : "=a"(ret) : "a"(n), "D"(a), "S"(b), "d"(c)
		    : "rcx", "r11", "memory");
  return ret;
}
#else
#define NR_read 3
#define NR_write 4
#define NR_open 5
#define NR_close 6
#define NR_fstat 197                    /* fstat64 */
#define NR_lseek 19
#define NR_ioctl 54
#define NR_fcntl 221                    /* fcntl64 */
#define NR_clock_gettime 265
#define NR_exit_group 252
static long sys3(long n, long a, long b, long c)
{
  long ret = n;
  __asm__ volatile ("int $0x80"
		    : "+a"(ret) : "b"(a), "c"(b), "d"(c) : "memory");
  return ret;
}
#endif

static long result(long r)
{
  if (r < 0 && r > -4096) { errno = -r; return -1; }
  return r;
}

/* ---- services ---- */

/* monotonic time in milliseconds (raw clock_gettime) */
static long now_ms(void)
{
  struct { long sec, nsec; } ts;
  sys3(NR_clock_gettime, 1 /* CLOCK_MONOTONIC */, (long)&ts, 0);
  return ts.sec * 1000 + ts.nsec / 1000000;
}

/* a service's port, looked up once: port -2 before the first lookup, -1
   while it is not found */
struct svc { int port; long retry_at; };

/* the port of a service, or -1. Services start together at boot, so the
   first lookup gives it a second to register; a lookup that takes long
   means there is no registry at all (the library waits 2 s for it): give
   up. A service not found is looked up again, once, every 50 ms: init may
   start it later, and nobody should find it missing once it is there
   (pagerd did, for 2 s, the disk) */
#define SOON 50
#define CACHES 48
static struct svc * caches[CACHES];
static int ncaches;

static int service_port(const char * name, struct svc * cache)
{
  int i;
  for (i = 0; i < ncaches && caches[i] != cache; i++) ;
  if (i == ncaches) {                    /* (two threads may be here) */
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&lock);
    for (i = 0; i < ncaches && caches[i] != cache; i++) ;
    if (i == ncaches && ncaches < CACHES) { caches[ncaches] = cache; ncaches++; }
    pthread_mutex_unlock(&lock);
  }
  if (cache->port == -2) {
    /* (-1 only once it is known: another thread, here meanwhile, looks it up
       too, and does not take it for a service that is not there) */
    int tries, port = -1;
    for (tries = 0; tries < 50; tries++) {
      long t0 = now_ms();
      int p = mynos_registryLookUp((char *)name);
      if (p >= 0) { port = p; break; }
      if (p != MYNOS_ERR_INVALID || now_ms() - t0 > 1000) break;
      mynos_sleep(20000);
    }
    cache->retry_at = now_ms() + SOON;
    cache->port = port;
    return port;
  } else if (cache->port == -1 && now_ms() >= cache->retry_at) {
    int p = mynos_registryLookUp((char *)name);
    if (p >= 0) cache->port = p;
    cache->retry_at = now_ms() + SOON;
  }
  return cache->port;
}

static struct svc console_cache = { -2, 0 };

/* a service's output (doc/decisions/service-management.md, 6): init starts
   the second phase's services and the packages' with MYNOS_SVCOUT naming
   logd's console service, which gets the output of fds 1 and 2, and only
   that. The variable is taken out of the environment at start, so that the
   service's children (displayd's windows, a service's helpers) do not
   inherit it: theirs is their own console */
static char svcout[32];
static struct svc svcout_cache = { -2, 0 };

__attribute__((constructor)) static void take_svcout(void)
{
  const char * v = getenv("MYNOS_SVCOUT");
  if (getenv("MYNOS_EXEC")) return;     /* (ld-mynos: the program's to take) */
  if (v && v[0] && strlen(v) < sizeof svcout) strcpy(svcout, v);
  if (v) unsetenv("MYNOS_SVCOUT");
}

/* the console: the service "console" (consoled), or the one the
   environment names (MYNOS_CONSOLE: a terminal window, doc/decisions/
   gui.md), which then gets the output of fds 1 and 2 too */
static const char * console_name(void)
{
  const char * c = getenv("MYNOS_CONSOLE");
  return c && c[0] ? c : CONSOLE_SERVICE;
}

static int console_owns_output(void)
{
  const char * c = getenv("MYNOS_CONSOLE");
  return c && c[0];
}

/* one request/reply exchange on a new connection; the channel stays open
   (in *channel_out) for a data message */
/* a service that ended (init restarts it, with a new port): every cache
   holding its port looks its name up again at the next request */
static void forget_port(int port)
{
  int i;
  for (i = 0; i < ncaches; i++)
    if (caches[i]->port == port) caches[i]->port = -2;
}

/* -3: cut short by a signal (__mynos_intr_next, inside.h): the channel
   freed by the kernel, the request abandoned, nothing of it done for us */
static int call(int port, const void * req, int len, mynos_msg_t ** reply,
		int * channel_out)
{
  int channel, r = 0, intr = __mynos_intr_next && __mynos_thread_signals && __mynos_inside == __mynos_intr_next;
  __mynos_intr_next = 0;
  __mynos_inside_begin();
  channel = mynos_connectToPort(port);
  if (channel < 0) { __mynos_inside_end(); forget_port(port); return -2; }   /* not delivered */
  if (mynos_send(channel, (void *)req, len, 0) < 0 ||
      (r = mynos_recv(channel, reply, intr ? MYNOS_IPC_INTR : 0, 0)) < 0) {
    if (intr) __mynos_intr_window = 0;
    if (intr && r == MYNOS_ERR_INTR) { __mynos_inside_end(); return -3; }
    mynos_freeChannel(channel);
    __mynos_inside_end();
    return -1;
  }
  /* (its wait over: one held from here on is not that wait's) */
  if (intr) __mynos_intr_window = 0;
  if (channel_out) *channel_out = channel;
  else mynos_freeChannel(channel);
  __mynos_inside_end();
  return 0;
}

/* ---- console ---- */

/* a console/1 request (mynos_console.h) to the console at port; on Ok,
   *msg holds the reply and r reads its value (the caller frees *msg).
   -1 otherwise (a console that has gone, an Error reply) */
static void console_start(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, CONSOLE_PROTOCOL);
  wire_put_int(w, kind);
}

static int console_request(int port, wire_writer * w, wire_reader * r, mynos_msg_t ** msg)
{
  int ret = w->error ? -1 : call(port, w->buf, w->len, msg, NULL);
  wire_writer_free(w);
  if (ret < 0) return -1;
  wire_reader_init(r, (*msg)->start, (*msg)->size);
  if (wire_get_int(r) != 0 || r->error) {
    unsigned int n;
    const char * m = wire_get_string(r, &n);
    errno = !r->error && n == 11 && !memcmp(m, "interrupted", 11) ? EINTR
          : !r->error && n == 14 && !memcmp(m, "not a terminal", 14) ? ENOTTY : EIO;
    mynos_freeMsg(msg);
    return -1;
  }
  return 0;
}

/* a request whose reply is unit: 0, or -1 */
static int console_simple(int port, wire_writer * w)
{
  wire_reader r;
  mynos_msg_t * msg;
  if (console_request(port, w, &r, &msg) < 0) return -1;
  mynos_freeMsg(&msg);
  return 0;
}

/* output to a terminal's console service: Write requests, in pieces */
static ssize_t console_write(int port, const void * buf, size_t count)
{
  size_t done = 0;
  while (done < count) {
    size_t n = count - done > 8192 ? 8192 : count - done;
    wire_writer w;
    console_start(&w, CONSOLE_WRITE);
    wire_put_string(&w, (const char *)buf + done, n);
    if (console_simple(port, &w) < 0) {
      errno = EIO;
      return done ? (ssize_t)done : -1;
    }
    done += n;
  }
  return done;
}

static ssize_t console_read(int port, void * buf, size_t count)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  const char * data;
  unsigned int n, run = __mynos_runs();
  int i;

  console_start(&w, CONSOLE_READ);
  wire_put_int(&w, count);
  /* a console that has gone (its terminal closed): the end of the input,
     as a hang-up is in Unix, so that programs reading it end */
  if (__mynos_signals_on) __mynos_wait_begin(2);
  i = console_request(port, &w, &r, &msg);
  if (i < 0) {
    if (errno != EINTR) { if (__mynos_signals_on) __mynos_wait_end(); return 0; }
    /* Ctrl-C, which we handle: the handler first, here (signals.c): it
       comes a moment after */
    for (i = 0; i < 200; i++) {
      if (__mynos_signals_on) __mynos_wait_look();
      if (__mynos_runs() != run) break;
      mynos_sleep(1000);
    }
    if (__mynos_signals_on) __mynos_wait_end();
    errno = EINTR;
    return -1;
  }
  data = wire_get_string(&r, &n);
  if (r.error) n = 0;
  if (n > count) n = count;
  memcpy(buf, data, n);
  mynos_freeMsg(&msg);
  if (__mynos_signals_on) __mynos_wait_end();
  return n;
}

/* the terminal settings of fds 0-2 (termios), kept here: consoled gets
   what it uses (line editing, echo, VMIN, VTIME) */
static struct termios tio;
static int tio_ready = 0;

void __mynos_console_termios(struct termios * t)
{
  memset(t, 0, sizeof *t);
  t->c_iflag = ICRNL;
  t->c_oflag = OPOST | ONLCR;
  t->c_cflag = CS8 | CREAD;
  t->c_lflag = ICANON | ECHO | ECHOE | ISIG | IEXTEN;
  t->c_cc[VMIN] = 1;
  t->c_cc[VTIME] = 0;
  t->c_cc[VEOF] = 4;
  t->c_cc[VERASE] = 127;
  t->c_cc[VINTR] = 3;
}

static void tio_init(void)
{
  if (tio_ready) return;
  tio_ready = 1;
  __mynos_console_termios(&tio);
}

/* key releases asked for (mynos_consoleKeyReleases), scan codes
   (mynos_consoleKeyScancodes): raw mode only */
static int key_releases = 0, key_scancodes = 0;

/* set a console's mode: line editing and echo, Ctrl-C an interrupt or a
   character (a key too when another is the interrupt, VINTR: Emacs's is
   C-g, and C-x C-c ends it; the console knows only Ctrl-C's), for raw reads VMIN and VTIME, and output as written (termios
   without OPOST or ONLCR: Emacs, curses); -1 without a console. keys: ours,
   with the keys asked for above */
static int port_mode(int port, const struct termios * t, int keys)
{
  wire_writer w;
  int canon = (t->c_lflag & ICANON) != 0;
  console_start(&w, CONSOLE_MODE);
  wire_put_int(&w, (canon ? CONSOLE_CANON : 0) | (t->c_lflag & ECHO ? CONSOLE_ECHO : 0)
               | (t->c_lflag & ISIG && t->c_cc[VINTR] == 3 ? 0 : CONSOLE_NOSIG)
               | (!canon && keys && key_releases ? CONSOLE_RELEASES : 0)
               | (!canon && keys && key_scancodes ? CONSOLE_SCANCODES : 0)
               | (!(t->c_oflag & OPOST) || !(t->c_oflag & ONLCR) ? CONSOLE_RAWOUT : 0));
  wire_put_int(&w, t->c_cc[VMIN]);
  wire_put_int(&w, t->c_cc[VTIME]);
  return console_simple(port, &w);
}

static int console_mode(int canon, int echo, int isig, int vmin, int vtime)
{
  struct termios t;
  if (service_port(console_name(), &console_cache) < 0) return -1;
  tio_init();
  t = tio;
  if (canon) t.c_lflag |= ICANON; else t.c_lflag &= ~ICANON;
  if (echo) t.c_lflag |= ECHO; else t.c_lflag &= ~ECHO;
  if (isig) t.c_lflag |= ISIG; else t.c_lflag &= ~ISIG;
  t.c_cc[VMIN] = vmin;
  t.c_cc[VTIME] = vtime;
  if (port_mode(console_cache.port, &t, 1) < 0) return -1;
  tio = t;
  return 0;
}

/* the console's mode; isig: Ctrl-C an interrupt (1) or a key (0, as
   termios without ISIG: an editor), or unchanged (-1) */
int mynos_consoleModeSig(int canon, int echo, int isig, int vmin, int vtime)
{
  tio_init();
  if (isig < 0) isig = (tio.c_lflag & ISIG) != 0;
  return console_mode(canon, echo, isig, vmin, vtime);
}

int mynos_consoleMode(int canon, int echo, int vmin, int vtime)
{
  return mynos_consoleModeSig(canon, echo, -1, vmin, vtime);
}

/* key releases on or off, in the mode the console has now (they come in
   raw mode only: CONSOLE_RELEASES) */
int mynos_consoleKeyReleases(int on)
{
  tio_init();
  key_releases = on != 0;
  return console_mode((tio.c_lflag & ICANON) != 0, (tio.c_lflag & ECHO) != 0,
                      (tio.c_lflag & ISIG) != 0, tio.c_cc[VMIN], tio.c_cc[VTIME]);
}

/* the keys' scan codes on or off, as the key releases (CONSOLE_SCANCODES) */
int mynos_consoleKeyScancodes(int on)
{
  tio_init();
  key_scancodes = on != 0;
  return console_mode((tio.c_lflag & ICANON) != 0, (tio.c_lflag & ECHO) != 0,
                      (tio.c_lflag & ISIG) != 0, tio.c_cc[VMIN], tio.c_cc[VTIME]);
}

/* the program the caller waits for: Ctrl-C ends it (0: none) */
int mynos_consoleForeground(int pid)
{
  wire_writer w;
  if (service_port(console_name(), &console_cache) < 0) return -1;
  console_start(&w, CONSOLE_FOREGROUND);
  wire_put_int(&w, pid);
  return console_simple(console_cache.port, &w);
}

/* who is in front (CONSOLE_FRONT), as a group: 0 nobody; -1: a console from
   before, or none */
static int front_group(int port)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int f;
  console_start(&w, CONSOLE_FRONT);
  if (console_request(port, &w, &r, &msg) < 0) return -1;
  f = wire_get_int(&r);
  if (r.error) f = -1;
  else f = f < 0 ? -f : f ? mynos_group(MYNOS_GROUP_OF, f, 0) : 0;
  mynos_freeMsg(&msg);
  return f;
}

/* a terminal request to the console at port, whose settings are *t; -1 with
   ENOTTY: not one of those answered here */
static int port_ioctl(int port, struct termios * t, int req, void * arg, int keys)
{
  switch (req) {
  case TCGETS:
    memcpy(arg, t, sizeof *t);
    return 0;
  case TCSETS: case TCSETSW: case TCSETSF:
    if (port_mode(port, arg, keys) < 0) { errno = EIO; return -1; }
    *t = *(const struct termios *)arg;
    return 0;
  case TIOCGPGRP: {                     /* (nobody told it: who asks) */
    int g = front_group(port);
    if (g < 0) break;
    *(pid_t *)arg = g ? g : mynos_group(MYNOS_GROUP_OF, 0, 0);
    return 0;
  }
  case TIOCSPGRP: {
    wire_writer w;
    int g = *(const pid_t *)arg;
    if (g <= 0) { errno = EINVAL; return -1; }
    /* the system's group, a shell's that never made one its own: nobody */
    console_start(&w, CONSOLE_FOREGROUND);
    wire_put_int(&w, g == MYNOS_GROUP_SYSTEM ? 0 : -g);
    if (console_simple(port, &w) < 0) { errno = EPERM; return -1; }
    if (front_group(port) != (g == MYNOS_GROUP_SYSTEM ? 0 : g)) break;
    return 0;
  }
  case TIOCGWINSZ: {
    /* the console's size: a terminal window's changes */
    struct winsize * w = arg;
    wire_writer ww;
    wire_reader rr;
    mynos_msg_t * msg;
    memset(w, 0, sizeof(*w));
    w->ws_row = CONSOLE_ROWS;
    w->ws_col = CONSOLE_COLS;
    console_start(&ww, CONSOLE_SIZE);
    if (console_request(port, &ww, &rr, &msg) == 0) {
      int c = wire_get_int(&rr), rw = wire_get_int(&rr);
      if (!rr.error && c > 0 && rw > 0) { w->ws_col = c; w->ws_row = rw; }
      mynos_freeMsg(&msg);
    } else if (errno == ENOTTY) return -1;   /* a console that is no terminal
                                                (an ssh session's without one):
                                                isatty says no (mynos-7wqy.15) */
    return 0;
  }
  case FIONREAD:
    /* what can be read at once: the console says only whether there is
       some; 1 then, and the reader comes back for the rest. Emacs asks
       before each read, and takes a failure for a terminal gone */
    *(int *)arg = __mynos_console_ready(port) ? 1 : 0;
    return 0;
  }
  errno = ENOTTY;
  return -1;
}

int __mynos_console_ioctl(int port, struct termios * t, int req, void * arg)
{
  return port_ioctl(port, t, req, arg, 0);
}

void __mynos_console_is(const char * name, const struct termios * t)
{
  setenv("MYNOS_CONSOLE", name, 1);
  console_cache.port = -2;
  tio_init();
  tio = *t;
}

ssize_t __mynos_console_read(int port, void * buf, size_t n) { return console_read(port, buf, n); }
ssize_t __mynos_console_write(int port, const void * buf, size_t n) { return console_write(port, buf, n); }

/* ioctl: the terminal requests on fds 0-2 (tcgetattr, tcsetattr, the
   window size) and on a pseudo-terminal, the rest to the kernel */
#define IOCTL_REQ int             /* as musl declares ioctl */

static int std_of(int of);

int ioctl(int fd, IOCTL_REQ req, ...)
{
  va_list ap;
  void * arg;
  va_start(ap, req);
  arg = va_arg(ap, void *);
  va_end(ap);
  fd = __mynos_dup_of(fd);
  if (SOCKET(fd) && (req == FIONBIO || req == FIONREAD)) {
    if (req == FIONREAD) { *(int *)arg = 0; return 0; }   /* not known */
    {
      int fl = __mynos_sock_ops->fcntl(fd, F_GETFL, 0);
      if (fl < 0) return -1;
      return __mynos_sock_ops->fcntl(fd, F_SETFL, *(int *)arg ? fl | O_NONBLOCK
                                                     : fl & ~O_NONBLOCK);
    }
  }
  /* the network's interfaces, asked on a socket (ifconfig: netd's,
     socket.c, mynos-7wqy.16) */
  if (SOCKET(fd) && (req & 0xff00) == 0x8900 && __mynos_sock_ops->ifreq) {
    int r = __mynos_sock_ops->ifreq(req, arg);
    if (r <= 0) return r;
  }
  if (EVENT(fd)) return __mynos_event_ops->ioctl(fd, req, arg);
  /* not to wait, a pipe or a file: fcntl's O_NONBLOCK by another name
     (Python's os.set_blocking: asyncio's child processes, mynos-7wqy.54) */
  if (req == FIONBIO) {
    int fl = fcntl(fd, F_GETFL);
    return fl < 0 ? -1 : fcntl(fd, F_SETFL, *(int *)arg ? fl | O_NONBLOCK : fl & ~O_NONBLOCK);
  }
  if (fd >= 0 && fd <= 2 && std_of(fd) != fd) {   /* redirected to a file */
    errno = ENOTTY;
    return -1;
  }
  if (fd >= 0 && fd <= 2 && service_port(console_name(), &console_cache) >= 0) {
    int r;
    tio_init();
    r = port_ioctl(console_cache.port, &tio, req, arg, 1);
    if (r == 0 || errno != ENOTTY) return r;
    if (req == TIOCGWINSZ) return r;              /* the console said: no terminal */
    if (req == TIOCSCTTY) return 0;               /* (it is) */
  } else if (fd >= 0 && fd <= 2 && console_owns_output()) {   /* its terminal gone */
    errno = EIO;
    return -1;
  }
  return result(sys3(NR_ioctl, fd, req, (long)arg));
}

/* ---- file services ---- */

int stat(const char * path, struct stat * st);

/* the file services the mount table names, by name: a number here for
   each (s), its port looked up once (service_port) */
#define FSERVICES 32
static struct { char name[64]; struct svc cache; int plain, inodes, modes; } fservices[FSERVICES];   /* (plain: it does not know FS_STAT; inodes: it has them, and links; modes: 1 it takes a new file's mode with the open, FS_O_MODE, -1 not, 0 not asked yet) */
static int nfservices;

static int service(int s)
{
  return service_port(fservices[s].name, &fservices[s].cache);
}

static int service_named(const char * name)
{
  int s;
  for (s = 0; s < nfservices; s++)
    if (!strcmp(fservices[s].name, name)) return s;
  if (nfservices == FSERVICES || strlen(name) >= sizeof fservices[0].name) return -1;
  strcpy(fservices[s].name, name);
  fservices[s].cache.port = -2;
  return nfservices++;
}

/* the RAM disk's: the kernel's own file when there is none (no memrofs) */
static int is_memrofs(int s)
{
  return !strcmp(fservices[s].name, MEMROFS_SERVICE);
}

/* the path, cleaned: no leading, trailing or doubled "/", no "." and ".."
   components (a relative path has been made absolute against PWD before:
   here it would start at the root). -1 if it does not fit. */
static int clean_path(const char * path, char * out, int size)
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
    if (n == 2 && c[0] == '.' && c[1] == '.') {   /* drop the last one */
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

/* ---- the current directory ---- */

/* the current directory, absolute and clean ("/", "/home/user/src"...). A
   process starts in the directory named by PWD in its environment, which
   mynos_spawn sets to its parent's. */
#define CWD_MAX (3 * FS_NAMEMAX)
static char cwd[CWD_MAX] = "/";
static int cwd_ready = 0;

static void cwd_init(void)
{
  const char * pwd;
  char clean[CWD_MAX];
  if (cwd_ready) return;
  cwd_ready = 1;
  pwd = getenv("PWD");
  if (pwd && pwd[0] == '/' && clean_path(pwd, clean, sizeof(clean)) == 0) {
    cwd[0] = '/';
    strcpy(cwd + 1, clean);
  }
}

const char * mynos_cwd(void)
{
  cwd_init();
  return cwd;
}

/* taken at the start, before main: a program may empty its environment
   before it first asks (BusyBox's env -i, then exec: its child started at
   /, mynos-7wqy.3) */
__attribute__((constructor)) static void cwd_start(void)
{
  cwd_init();
}

/* a path made absolute (against the current directory) and clean, without
   its leading "/"; -1 (errno set) if too long */
static int absolute(const char * path, char * out, int size)
{
  char full[2 * CWD_MAX];
  /* (an empty one names nothing, POSIX: taken for the current directory, an
     rmdir("") removed it; mynos-7wqy.51, Perl's File::Path) */
  if (!path[0]) { errno = ENOENT; return -1; }
  if (path[0] != '/') {
    int n, m = strlen(path);
    cwd_init();
    n = strlen(cwd);
    if (n + 1 + m >= (int)sizeof(full)) { errno = ENAMETOOLONG; return -1; }
    memcpy(full, cwd, n);
    full[n] = '/';
    memcpy(full + n + 1, path, m + 1);
    path = full;
  }
  if (clean_path(path, out, size) < 0) { errno = ENAMETOOLONG; return -1; }
  return 0;
}

char * getcwd(char * buf, size_t size)
{
  struct stat st;
  int n, e = errno;
  cwd_init();
  n = strlen(cwd) + 1;
  /* (removed since: it has no name any more) */
  if (stat(cwd, &st) < 0 && errno == ENOENT) return NULL;
  errno = e;
  if (!buf) {
    if (size == 0) size = n;
    if ((buf = (malloc)(size)) == NULL) { errno = ENOMEM; return NULL; }   /* (the caller's: own_alloc.h) */
  }
  if ((int)size < n) { errno = ERANGE; return NULL; }
  memcpy(buf, cwd, n);
  return buf;
}

int chdir(const char * path)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char clean[CWD_MAX], whole[CWD_MAX + 1], real[PATH_MAX];
  struct stat st;
  int e = errno;
  if (absolute(path, clean, sizeof(clean)) < 0) return -1;
  if (stat(path, &st) < 0) return -1;
  if (!S_ISDIR(st.st_mode)) { errno = ENOTDIR; return -1; }
  /* (through links, the folder they lead to: getcwd says that one, and ..
     goes up from it) */
  whole[0] = '/';
  strcpy(whole + 1, clean);
  if (realpath(whole, real) && strlen(real) < sizeof clean) strcpy(clean, real + 1);
  errno = e;
  cwd[0] = '/';
  strcpy(cwd + 1, clean);
  cwd_ready = 1;
  return 0;
}

/* ---- the mount table (mynos-ewyy.1) ----

   The table of our namespace, as mountd lists it: each path (clean,
   without its leading "/"), its service (a number of fservices), the
   folder of the service mounted there, read-only. Read again when the
   kernel's generation of our namespace's table, or our namespace, is not
   the one it was read at (two system calls at each path: mynos_namespace). Measured
   against a question to mountd at each path (decision 5): an open and
   close 10.9 us here, 16.3 us asking, 15.1 us with the fixed table it
   replaces (x86-64, KVM; doc/decisions/filesystem.md). Until mountd is
   there, / is the RAM disk: while the system's generation is 0 no mountd
   has started (the boots of the suite without one, or without a
   registry); after, its name is looked up at every path until it
   answers (a mountd restarted), or in 2 s if the lookup took long. */
struct mnt { char path[MOUNT_PATHMAX]; char root[MOUNT_PATHMAX]; int service, ro; };
static struct mnt mtab[MOUNT_MAX];
static int mtab_n, mtab_gen = -1, mtab_ns = -1;
static struct svc mount_cache = { -2, 0 };
static pthread_mutex_t mtab_lock = PTHREAD_MUTEX_INITIALIZER;

static int call(int port, const void * req, int len, mynos_msg_t ** reply,
		int * channel_out);

static int mount_port(void)
{
  int i;
  for (i = 0; i < ncaches && caches[i] != &mount_cache; i++) ;
  if (i == ncaches && ncaches < CACHES) caches[ncaches++] = &mount_cache;
  if (mount_cache.port >= 0) return mount_cache.port;
  if (mount_cache.port == -2 || now_ms() >= mount_cache.retry_at) {
    long t0 = now_ms();
    int p = mynos_registryLookUp(MOUNT_SERVICE);
    mount_cache.port = p >= 0 ? p : -1;
    mount_cache.retry_at = now_ms() - t0 > 1000 ? now_ms() + 2000 : 0;
  }
  return mount_cache.port;
}

/* the bootstrap's table: / the RAM disk */
static void mtab_bootstrap(void)
{
  mtab_n = 1;
  mtab[0].path[0] = mtab[0].root[0] = 0;
  mtab[0].service = service_named(MEMROFS_SERVICE);
  mtab[0].ro = 1;
  mtab_gen = -1;                          /* asked again next time */
}

/* the table up to date: 0, or -1 (mountd's answer unreadable: the old
   one kept) */
static int mtab_load(void)
{
  int gen = mynos_namespace(MYNOS_NS_GENERATION, 0, 0);
  int ns = mynos_namespace(MYNOS_NS_OF, 0, 0);
  int port, n, i;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;

  if (gen >= 0 && gen == mtab_gen && ns == mtab_ns) return 0;
  /* no mountd has started yet (it moves the system's generation on once
     registered): / the RAM disk, without asking the registry (a boot
     without one: the library waits 2 s for it) */
  if (gen == 0 && ns == 0) {
    mtab_bootstrap();
    mtab_gen = 0;
    mtab_ns = 0;
    return 0;
  }
  if ((port = mount_port()) < 0) { mtab_bootstrap(); return 0; }
  wire_writer_init(&w);
  wire_put_cstring(&w, MOUNT_PROTOCOL);
  wire_put_int(&w, MOUNT_LIST);
  if (w.error) { wire_writer_free(&w); return -1; }
  i = call(port, w.buf, w.len, &msg, NULL);
  wire_writer_free(&w);
  if (i < 0) { if (mtab_n == 0) mtab_bootstrap(); return -1; }
  wire_reader_init(&r, msg->start, msg->size);
  if (wire_get_int(&r) != 0 || (n = (int)wire_get_int(&r)) < 0 || n > MOUNT_MAX || r.error) {
    mynos_freeMsg(&msg);
    if (mtab_n == 0) mtab_bootstrap();
    return -1;
  }
  for (i = 0; i < n; i++) {
    char svc[64], path[MOUNT_PATHMAX];
    wire_get_cstring(&r, path, sizeof path);
    wire_get_cstring(&r, svc, sizeof svc);
    wire_get_cstring(&r, mtab[i].root, sizeof mtab[i].root);
    mtab[i].ro = wire_get_bool(&r);
    if (r.error) break;
    clean_path(path, mtab[i].path, sizeof mtab[i].path);
    if ((mtab[i].service = service_named(svc)) < 0) break;
  }
  mynos_freeMsg(&msg);
  mtab_n = i;
  mtab_gen = gen;
  mtab_ns = ns;
  return 0;
}

/* the entry of the longest mounted path that holds clean (a clean path),
   or -1 */
static int mtab_find(const char * clean)
{
  int i, best = -1, bl = -1;
  for (i = 0; i < mtab_n; i++) {
    int l = strlen(mtab[i].path);
    if (l > bl && (l == 0 || (!strncmp(clean, mtab[i].path, l) &&
                              (clean[l] == 0 || clean[l] == '/')))) {
      best = i;
      bl = l;
    }
  }
  return best;
}

/* where a path lives: the service, and the path inside it, in name
   (FS_NAMEMAX bytes; "" for its root), read only or not in *ro (ro may
   be NULL). A relative path starts at the current directory. -1 (errno
   set) if too long, or if nothing is mounted there. */
static int resolve_ro(const char * path, char * name, int * ro)
{
  char clean[CWD_MAX];
  const char * rest;
  int i, l, s;

  if (absolute(path, clean, sizeof(clean)) < 0) return -1;
  pthread_mutex_lock(&mtab_lock);
  mtab_load();
  if ((i = mtab_find(clean)) < 0) {
    pthread_mutex_unlock(&mtab_lock);
    errno = ENOENT;
    return -1;
  }
  l = strlen(mtab[i].path);
  rest = clean + l + (l > 0 && clean[l] == '/');
  /* (what is written below: no '/' after an empty root, /tmp's) */
  if (strlen(mtab[i].root) + (mtab[i].root[0] && rest[0]) + strlen(rest) >= FS_NAMEMAX) {
    pthread_mutex_unlock(&mtab_lock);
    errno = ENAMETOOLONG;
    return -1;
  }
  strcpy(name, mtab[i].root);
  if (mtab[i].root[0] && rest[0]) strcat(name, "/");
  strcat(name, rest);
  s = mtab[i].service;
  if (ro) *ro = mtab[i].ro;
  pthread_mutex_unlock(&mtab_lock);
  return s;
}

static int resolve(const char * path, char * name)
{
  return resolve_ro(path, name, NULL);
}

/* a path's resolution, an event of the recorder (mynos-ewyy.8, proposal
   E): trace calls shows "resolve PATH: SERVICE NAME" before the request
   it leads to; a system call that does nothing while nothing records */
static void trace_resolve(const char * path, int s, const char * name)
{
  char label[200];
  int n = snprintf(label, sizeof label, "resolve %s: %s %s", path, fservices[s].name, name);
  if (n > (int)sizeof label - 1) n = sizeof label - 1;
  mynos_trace(MYNOS_TRACE_MARK, label, n);
}

/* whether clean (a clean path) is a folder only by the mount points
   under it (/mnt when /mnt/usb0 is mounted) */
static int above_mount(const char * clean)
{
  int i, l = strlen(clean), yes = 0;
  pthread_mutex_lock(&mtab_lock);
  mtab_load();
  for (i = 0; i < mtab_n && !yes; i++)
    yes = (int)strlen(mtab[i].path) > l &&
          (l == 0 || (!strncmp(mtab[i].path, clean, l) && mtab[i].path[l] == '/'));
  pthread_mutex_unlock(&mtab_lock);
  return yes;
}

/* open files: service and its descriptor; used = 0 for a free slot */
/* each open file: its service, its descriptor there, and its path, made
   absolute (for mmap: pagerd opens it again) */
/* An open file. Unless it appends, its position is kept here (pos) as
   well as where its service has it (spos): a seek sends nothing, and the
   service is told the position before a read or a write only when they
   differ (a program that seeks before every small read, as GNU ld does,
   sent a request each time, ftell's too). A file opened read only is read
   in blocks, kept (below), and they are used again only if the service says
   that nobody has written the file since. Of a file open for writing
   nothing is kept: who writes it is seldom alone, and reads it seldom. */
static struct {
  int used, service, fd;
  char * path;
  int track;                    /* not appending: pos, spos, the blocks */
  int ro;                       /* read only: the blocks below */
  int oflags;                   /* open's: the access, O_APPEND (fcntl) */
  int mro;                      /* on a mount read only (stat's modes) */
  int pipe;                     /* tmpfs's: no position, nothing kept */
  int dev;                      /* one of /dev's, answered here: DEV_... */
  int nonblock;                 /* a pipe's O_NONBLOCK */
  int temporary;                /* memfd_create's, no other program's: its name goes at its close */
  int serial;                   /* mapped (mmap): which open file this is */
  int given;                    /* before a fork: the child's descriptor (below) */
  int shared;                   /* since a fork: the position is the service's,
                                   one for both; nothing kept here */
  int apart;                    /* shared: another descriptor, its position
                                   its own (pread, the size), or -1 */
  long long pos, spos;
  int lent;                     /* 1 + its descriptor lent to the pager, or 0 */
  int routed;                   /* mapped, when last seen: the pager is asked first */
  int astray;                   /* the service has another position than spos:
                                   the pager read or wrote, told where by us */
  long long version;            /* the file's (fs/1's identity) when its blocks
                                   were kept; -1: the service does not say */
  int asked;                    /* (it was asked) */
  unsigned long long dev_no, ino;   /* stat's (file_number) */
} files[FD_MAX];

/* A file opened read only is read in aligned blocks of FS_IOMAX, the
   last BLOCKS of them kept (the least recently used goes; a file's go
   when it closes): a reader that jumps about (GNU ld in its archives)
   asks its service for each block once. A block kept is given only after
   the file's version is asked, a request without the bytes: a read sees
   what was written before it, by whom it may be (POSIX; databases rely on
   it). The RAM disk's never change. A service that does not say (sshfs):
   kept until the file is closed. */
#define BLOCKS 256                      /* 4 MB at most, taken as used */
static struct block {
  int slot, len;                        /* slot -1: free */
  long long idx;
  unsigned long used;
  char * data;
} blocks[BLOCKS];
static unsigned long block_clock;
static int blocks_ready;
static pthread_mutex_t blocks_lock = PTHREAD_MUTEX_INITIALIZER;   /* (a process's threads) */

/* the other files' positions and cached blocks, one lock each: threads
   read and write one file at once with pread and pwrite (QEMU's disk
   images). (All zero: unlocked, as PTHREAD_MUTEX_INITIALIZER.) */
static pthread_mutex_t rw_lock[FD_MAX];
#define FILE_LOCK(slot) (files[slot].ro ? &blocks_lock : &rw_lock[slot])

/* the slots given so far are below files_top: what goes through all of
   them (fork, exec, exit) stops there, and a program that opens a few
   files touches the table's pages of a few (FD_MAX is 1024: wineserver
   keeps a descriptor for each file its clients map, mynos-m3mx.18) */
static int files_top;
#define FILES_TOP __atomic_load_n(&files_top, __ATOMIC_ACQUIRE)

static void slot_given(int slot)
{
  int top = __atomic_load_n(&files_top, __ATOMIC_RELAXED);
  while (slot >= top &&
         !__atomic_compare_exchange_n(&files_top, &top, slot + 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_RELAXED)) ;
}

static void forget_blocks(int slot)      /* (blocks_lock held) */
{
  int b;
  for (b = 0; blocks_ready && b < BLOCKS; b++) if (blocks[b].slot == slot) blocks[b].slot = -1;
}

static int file_slot(int fd)
{
  int slot = FILE_SLOT(fd);
  if (slot < 0 || !files[slot].used) return -1;
  return slot;
}

/* ---- fs/1 (mynos_fs.h): requests to the file services ---- */

static int status_errno(int status)
{
  switch (status) {
  case FS_NOT_FOUND: return ENOENT;
  case FS_TOO_MANY:  return EMFILE;
  case FS_DENIED:    return EACCES;
  case FS_NOT_OPEN:  return EBADF;
  case FS_READONLY:  return EROFS;
  case FS_NO_SPACE:  return ENOSPC;
  case FS_IS_DIR:    return EISDIR;
  case FS_NOT_EMPTY: return ENOTEMPTY;
  case FS_EXISTS:    return EEXIST;
  case FS_NOT_DIR:   return ENOTDIR;
  case FS_BROKEN_PIPE: return EPIPE;
  case FS_IO:        return EIO;
  case FS_NOT_OWNER: return EPERM;
  case FS_LINK:      return ELNRNG;       /* (between us: followed) */
  case FS_MAPPED:    return ESTALE;       /* (between us: by_pager answers it) */
  default:           return EINVAL;
  }
}

/* an Error reply's status, from the name its message starts with */
static int error_status(const char * m, unsigned int len)
{
  static const char * const names[] = FS_ERROR_NAMES;
  unsigned int n = 0;
  int i;
  while (n < len && m[n] != ':') n++;
  for (i = 0; i < FS_NERRORS; i++)
    if (strlen(names[i]) == n && !memcmp(names[i], m, n)) return i;
  return FS_INVALID;
}

/* start a request: the protocol, the case */
static void fs_start(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, FS_PROTOCOL);
  wire_put_int(w, kind);
}

/* the symbolic link a service met on the way of a path of this thread's: how
   many bytes of the path lead to it, what it says */
static __thread struct { int behind; char text[FS_NAMEMAX]; } met;

static void met_link(const char * m, unsigned int len)       /* "link: N TEXT" */
{
  unsigned int i = 6;
  met.behind = 0;
  for (; i < len && m[i] >= '0' && m[i] <= '9'; i++) met.behind = met.behind * 10 + (m[i] - '0');
  if (i < len) i++;
  if (len - i >= sizeof met.text) { errno = ENAMETOOLONG; return; }
  memcpy(met.text, m + i, len - i);
  met.text[len - i] = 0;
}

/* send a request to service s; on Ok, *msg holds the reply and r reads its
   value (the caller frees *msg). -1 with errno otherwise. A service that
   ended is looked up again (init restarts it) and the request sent to the
   new one, if it was never delivered. */
static int fs_request(int s, wire_writer * w, wire_reader * r, mynos_msg_t ** msg)
{
  int port = service(s), ret;
  if (w->error) { wire_writer_free(w); errno = ENOMEM; return -1; }
  if (port < 0) { wire_writer_free(w); errno = ENOENT; return -1; }
  ret = call(port, w->buf, w->len, msg, NULL);
  if (ret == -2) {
    int again = service(s);
    if (again >= 0 && again != port) ret = call(again, w->buf, w->len, msg, NULL);
  }
  wire_writer_free(w);
  if (ret < 0) { errno = ret == -3 ? EINTR : EIO; return -1; }
  wire_reader_init(r, (*msg)->start, (*msg)->size);
  if (wire_get_int(r) != 0) {              /* Error: its message */
    unsigned int len;
    const char * m = wire_get_string(r, &len);
    errno = r->error ? EIO : status_errno(error_status(m, len));
    if (errno == ELNRNG) met_link(m, len);
    mynos_freeMsg(msg);
    return -1;
  }
  return 0;
}

/* a request whose reply is unit or an int: the int (0 for unit), or -1 */
static long long fs_simple(int s, wire_writer * w, int has_value)
{
  wire_reader r;
  mynos_msg_t * msg;
  long long v = 0;
  if (fs_request(s, w, &r, &msg) < 0) return -1;
  if (has_value) v = wire_get_int(&r);
  if (r.error) { mynos_freeMsg(&msg); errno = EIO; return -1; }
  mynos_freeMsg(&msg);
  return v;
}

/* ---- symbolic links (doc/decisions/ext2.md, 3) ----

   A service that meets one does not follow it: it says so (met), and we put
   its text in the path and ask again, wherever that leads in our own mount
   table; so the service that has the file checks, as for any path, that we
   may have it. */

/* clean (absolute's: no leading "/") with the link met in place of itself */
static int onto(char * clean)
{
  char made[2 * CWD_MAX + FS_NAMEMAX + 4];
  int i, l, root, end, start;
  pthread_mutex_lock(&mtab_lock);
  mtab_load();
  i = mtab_find(clean);
  l = i < 0 ? 0 : strlen(mtab[i].path);
  root = i < 0 ? 0 : strlen(mtab[i].root);
  pthread_mutex_unlock(&mtab_lock);
  end = met.behind - (root ? root + 1 : 0);
  /* (a link in the folder a mount shows as its root: not ours to change) */
  if (i < 0 || end <= 0 || (end += l + (l > 0)) > (int)strlen(clean)) { errno = ELOOP; return -1; }
  for (start = end; start > 0 && clean[start - 1] != '/'; start--) ;
  snprintf(made, sizeof made, "%.*s%s%s", met.text[0] == '/' ? 0 : start, clean, met.text, clean + end);
  if (clean_path(made, clean, CWD_MAX) < 0) { errno = ENAMETOOLONG; return -1; }
  return 0;
}

/* /proc/self/fd/N, and /proc/PID/fd/N of our own pid, as Linux's: a link
   to what descriptor N was opened by, followed like any other; a path
   through it (/proc/self/fd/N/NAME) is NAME in that folder. Bun names a
   file in a folder it holds open so: mkdir of /proc/self/fd/16/-home-user
   went to /proc, read only (EROFS), and Claude Code's Bash tool stopped
   (mynos-n1kt.5). A descriptor with no path (a pipe, a socket) is left to
   procfs. path itself, or the path made in buf (CWD_MAX + 1 bytes) */
static int std_fd(int fd);
static const char * through_fd(const char * path, char * buf)
{
  char own[32];
  const char * q;
  char * e;
  long fd;
  int slot;
  if (strncmp(path, "/proc/", 6)) return path;
  if (!strncmp(path, "/proc/self/fd/", 14)) q = path + 14;
  else {
    snprintf(own, sizeof own, "/proc/%d/fd/", (int)getpid());
    if (strncmp(path, own, strlen(own))) return path;
    q = path + strlen(own);
  }
  if (*q < '0' || *q > '9') return path;
  fd = strtol(q, &e, 10);
  if ((*e && *e != '/') || fd < 0 || fd > INT_MAX) return path;
  slot = file_slot(std_fd((int)fd));
  if (slot < 0 || !files[slot].path || files[slot].path[0] != '/') return path;
  if (snprintf(buf, CWD_MAX + 1, "%s%s", files[slot].path, e) > CWD_MAX) return path;
  return buf;
}

/* op on path, and on where its links lead */
static int followed(const char * path, int (*op)(const char * path, void * arg), void * arg)
{
  char at[CWD_MAX + 1], via[CWD_MAX + 1];
  int hops, r;
  path = through_fd(path, via);
  r = op(path, arg);
  if (r >= 0 || errno != ELNRNG) return r;
  at[0] = '/';
  if (absolute(path, at + 1, CWD_MAX) < 0) return -1;
  for (hops = 0; hops < 40; hops++) {
    if (onto(at + 1) < 0) return -1;
    if ((r = op(at, arg)) >= 0 || errno != ELNRNG) return r;
  }
  errno = ELOOP;
  return -1;
}

static int name_here(const char * path, void * type);
static int name_call(const char * path, int type) { return followed(path, name_here, &type); }

/* a request on a name (REMOVE, MKDIR, RMDIR): 0 or -1 with errno */
static int name_here(const char * path, void * type)
{
  char name[FS_NAMEMAX];
  wire_writer w;
  int s, ro;

  if ((s = resolve_ro(path, name, &ro)) < 0) return -1;
  if (service(s) < 0) { errno = ENOENT; return -1; }
  if (ro) { errno = EROFS; return -1; }
  if (!name[0]) { errno = EBUSY; return -1; }
  fs_start(&w, *(int *)type);
  wire_put_cstring(&w, name);
  return fs_simple(s, &w, 0) < 0 ? -1 : 0;
}

/* getrlimit: the descriptors a program may open, as MyNOS has them here
   (the kernel has no such call: musl's getrlimit got ENOSYS, and its
   sysconf(_SC_OPEN_MAX) an undefined limit). GNU ld's BFD keeps an
   eighth of them open and closes the rest; with no limit it kept all
   its inputs open and ran out (camlboy's 79 objects, mynos-ejb8). The
   main thread's stack: the kernel's 8 MB. The other limits: none. */
/* setrlimit (prlimit, ulimit) keeps what it is told, and getrlimit gives
   it back; nothing enforces it (mynos-7wqy.8, posix.md): a limit lowered
   is said, not kept to. A hard limit raised above what MyNOS has is
   refused (EPERM), as Linux's for a hard limit raised */
static struct rlimit rlimits_set[RLIM_NLIMITS];
static unsigned char rlimit_was_set[RLIM_NLIMITS];

int getrlimit(int resource, struct rlimit * rl)
{
  if (!rl) { errno = EFAULT; return -1; }
  if (resource < 0 || resource >= RLIM_NLIMITS) { errno = EINVAL; return -1; }
  if (rlimit_was_set[resource]) { *rl = rlimits_set[resource]; return 0; }
  rl->rlim_cur = rl->rlim_max =
    resource == RLIMIT_NOFILE ? (rlim_t)(FD_MAX - 3) :
    resource == RLIMIT_STACK ? (rlim_t)MYNOS_STACK_BYTES : RLIM_INFINITY;
  return 0;
}

int setrlimit(int resource, const struct rlimit * rl)
{
  struct rlimit now;
  if (!rl) { errno = EFAULT; return -1; }
  if (getrlimit(resource, &now) < 0 || rl->rlim_cur > rl->rlim_max) { errno = EINVAL; return -1; }
  if (rl->rlim_max > now.rlim_max) { errno = EPERM; return -1; }
  rlimits_set[resource] = *rl;
  rlimit_was_set[resource] = 1;
  return 0;
}

int prlimit(pid_t pid, int resource, const struct rlimit * new, struct rlimit * old)
{
  if (pid != 0 && pid != getpid()) { errno = EPERM; return -1; }
  if (old && getrlimit(resource, old) < 0) return -1;
  return new ? setrlimit(resource, new) : 0;
}

/* ---- redirections of fds 0-2 ----
   A shell redirects a program's standard input or output through its
   environment: MYNOS_STDIN=path, MYNOS_STDOUT=path (">>path" appends),
   MYNOS_STDERR=path. The first use of fd 0, 1 or 2 opens the file, and the
   fd stands for it from then on. The variable is then rewritten to append,
   so that the program's own children add to the file. C programs' stdio
   follows the redirections too (stdio.c). */

static int redirected[3] = { -1, -1, -1 };
static int redir_ready = 0;
/* opening them: open may take the last 3 slots, which nothing else gets,
   so that a program that has used up its descriptors can still write
   its error (GNU ld, which keeps its inputs open, mynos-ejb8) */
static int redir_opening = 0;

static int open_named(const char * path, int flags, int mode);
static int open_with_mode(const char * path, int flags, int mode);
struct opening { int flags, mode, look, with_mode, only_named; };   /* (only_named: O_PATH) */
static int open_followed(const char * path, struct opening * o);

int close(int fd);

static void redir_close(void)
{
  int i;
  /* stdio's buffers first: atexit handlers run before the C library
     flushes them at exit, and a redirected stdout would lose what is still
     buffered (all of it but the first line, in a file) */
  fflush(NULL);
  for (i = 0; i < 3; i++)
    if (redirected[i] >= 0) { if (redirected[i] > 2) close(redirected[i]); redirected[i] = -1; }
}

static void redir_init(void)
{
  static const char * vars[3] = { "MYNOS_STDIN", "MYNOS_STDOUT", "MYNOS_STDERR" };
  int i, any = 0;
  if (redir_ready) return;
  redir_ready = 1;
  for (i = 0; i < 3; i++) {
    const char * v = getenv(vars[i]);
    int append;
    if (redirected[i] >= 0) { any = 1; continue; }     /* (given: posix_spawn's) */
    if (!v || !v[0]) continue;
    append = v[0] == '>' && v[1] == '>';
    if (append) v += 2;
    redir_opening = 1;
    if (i == 0)
      redirected[0] = open_named(v, O_RDONLY, 0);
    else
      redirected[i] = open_named(v, O_WRONLY | O_CREAT |
			   (append ? O_APPEND : O_TRUNC), 0644);
    redir_opening = 0;
    if (i > 0 && redirected[i] >= 0 && !append) {
      char * a = malloc(strlen(v) + 3);
      if (a) {
	strcpy(a, ">>");
	strcat(a, v);
	setenv(vars[i], a, 1);       /* our children add to it */
	free(a);
      }
    }
    if (redirected[i] >= 0) any = 1;
  }
  if (any) atexit(redir_close);
}

/* A program's number and what was opened are two things: a number stands for
   what it was given for (open, socket, pipe...), or for what dup or dup2
   gave it of another's. What was opened stays open until no number stands
   for it. stands[n]: n + 1 what it is, by its name (fdhooks.h; one of 0-2,
   the console's or its redirection; one below FD_BASE, a file the kernel
   opened); 0 nothing, but 0-2 themselves; -1 one of 0-2 closed */
static short stands[NUMBERS];
unsigned char __mynos_drained[FDS];
unsigned char __mynos_cloexec[FDS];
int __mynos_signals_on;
unsigned int __mynos_signals_run;
__thread volatile unsigned int __mynos_own_runs;   /* (fdhooks.h) */
void (*__mynos_on_close)(int fd);

/* what a read or a write of count did (epoll's edges) */
static ssize_t went(int of, ssize_t n, size_t count, int way)
{
  if (of >= 0 && of < FDS && __mynos_on_close && (n < 0 ? errno == EAGAIN : (size_t)n < count))
    __atomic_fetch_or(&__mynos_drained[of], way, __ATOMIC_RELEASE);
  return n;
}
static pthread_mutex_t dups_lock = PTHREAD_MUTEX_INITIALIZER;

int __mynos_dup_of(int fd)
{
  int s;
  if (fd < 0) return fd;
  if (fd >= NUMBERS) return fd < FDS ? fd : FDS;
  s = stands[fd];
  return s > 0 ? s - 1 : s == 0 && fd <= 2 ? fd : FDS;
}

/* whether a number stands for what has this name */
static int stood_for(int of)
{
  int i;
  for (i = 0; i < NUMBERS; i++) if (__mynos_dup_of(i) == of) return 1;
  return 0;
}

/* a number closed: what to close now, or -1 (others stand for it) */
static int unname(int fd)
{
  int of = __mynos_dup_of(fd);
  if (fd < NUMBERS) stands[fd] = fd <= 2 ? -1 : 0;
  return of < FDS && stood_for(of) ? -1 : of;
}

static int dup_close(int fd)
{
  int of;
  pthread_mutex_lock(&dups_lock);
  of = unname(fd);
  pthread_mutex_unlock(&dups_lock);
  return of;
}

/* the lowest number free, from one on, stands for of (dups_lock held) */
static int number_from(int from, int of, int cloexec)
{
  int n;
  for (n = from; n < NUMBERS && __mynos_dup_of(n) != FDS; n++) ;
  if (n == NUMBERS) { errno = EMFILE; return -1; }
  __mynos_cloexec[n] = cloexec;
  stands[n] = of + 1;
  return n;
}

static int close_opened(int fd);

int __mynos_number(int of)
{
  int n, e;
  if (of < 0) return of;
  pthread_mutex_lock(&dups_lock);
  n = number_from(0, of, __mynos_cloexec[of]);
  __mynos_cloexec[of] = 0;
  pthread_mutex_unlock(&dups_lock);
  if (n < 0) { e = errno; close_opened(of); errno = e; }
  return n;
}

static int dup_from(int from, int fd, int cloexec)
{
  int n;
  if (fcntl(fd, F_GETFL) < 0) return -1;      /* not open: EBADF */
  if (from < 0 || from >= NUMBERS) { errno = EINVAL; return -1; }
  pthread_mutex_lock(&dups_lock);
  n = number_from(from, __mynos_dup_of(fd), cloexec);
  pthread_mutex_unlock(&dups_lock);
  return n;
}

int dup(int fd)
{
  return dup_from(0, fd, 0);
}

int dup2(int fd, int to)
{
  int of, was = -1;
  if (to < 0 || to >= NUMBERS) { errno = EBADF; return -1; }
  if (fcntl(fd, F_GETFL) < 0) return -1;
  if (fd == to) return to;
  pthread_mutex_lock(&dups_lock);
  of = __mynos_dup_of(fd);
  if (of != __mynos_dup_of(to)) {
    was = unname(to);
    stands[to] = of + 1;
  }
  __mynos_cloexec[to] = 0;
  pthread_mutex_unlock(&dups_lock);
  /* what it was, closed: a file, a redirection of 0-2; nothing for the
     console, nor for a number that was not open */
  if (was >= 0 && was < FDS && (was > 2 ? was >= FD_BASE : redirected[was] >= 0)) {
    int e = errno;
    close_opened(was);
    errno = e;
  }
  return to;
}

int dup3(int fd, int to, int flags)
{
  if (fd == to || (flags & ~O_CLOEXEC)) { errno = EINVAL; return -1; }
  if (dup2(fd, to) < 0) return -1;
  __mynos_cloexec[to] = (flags & O_CLOEXEC) != 0;
  return to;
}

/* what a number opened, or the file standing for it when it is a
   redirected 0, 1 or 2 */
static int std_of(int of)
{
  if (of < 0 || of > 2) return of;
  redir_init();
  return redirected[of] >= 0 ? redirected[of] : of;
}

static int std_fd(int fd)
{
  return std_of(__mynos_dup_of(fd));
}

/* ---- waiting on several descriptors: poll, select (mynos-x8i) ---- */

static int pipe_ready(int slot);
static long long file_size(int slot);
static long long fs_seek(int slot, int fd, long long off, int whence);

/* whether a Read of the console would answer at once; a console that
   cannot say (an older one) is taken as ready: the read waits then */
int __mynos_console_ready(int port)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int ready;
  console_start(&w, CONSOLE_READY);
  if (console_request(port, &w, &r, &msg) < 0) return 1;
  ready = wire_get_bool(&r);
  if (r.error) ready = 1;
  mynos_freeMsg(&msg);
  return ready;
}

#define POLL_SLICE_MS 20          /* the console and sockets: asked in turn */
#define POLL_MAX 256

/* Files, stdout and stderr are always ready, as on Linux; the console
   when a Read would answer at once; sockets when netd says so (its Poll
   waits for them). With the console and sockets together, netd is asked
   to wait at most POLL_SLICE_MS, then the console again. With eventfds
   (event.c) the wait is theirs, so that another thread's write ends it at
   once; the sockets with them are then asked in turn, 1 ms after the
   first look, then 2, 4... up to EVENT_SLICE_MS; tmpfs's pipes too. */
#define EVENT_SLICE_MS 8
#define SIGNAL_SLICE_MS 50                /* with handlers: whether one has run */

/* ---- poll's pipes, asked together (mynos-m3mx.26) ----

   A pipe's readiness was one Ready request each, at each look: wineserver
   waits on a pipe of each of its clients' threads, and asked about 50 of
   them for each request it served; a request of Wine's took 0.9 ms. Now
   one FS_WAIT for all of a poll's pipes, which, when nothing else is
   waited for, also waits: tmpfs answers when one of them is ready, or the
   receive's timeout gives up (the channel freed: the answer carries
   nothing to lose). A service without it (an older tmpfs): Ready of each,
   as before. */
#define PIPES_MAX 256
static unsigned char no_wait[FSERVICES];        /* (it answered FS_WAIT invalid) */

/* the Ready of n descriptors (slots) of service s in out; with ms != 0,
   answered only once one has some of its want, or after ms (-1: no limit):
   1, an answer; 0, the time passed; -1: the service does not have it */
static int pipes_ready(int s, int n, const int * slot, const int * want, int * out, long ms)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int i, port, ch, ret, k;
  if (no_wait[s]) return -1;
  fs_start(&w, FS_WAIT);
  wire_put_int(&w, n);
  for (i = 0; i < n; i++) { wire_put_int(&w, files[slot[i]].fd); wire_put_int(&w, want[i]); }
  wire_put_bool(&w, ms != 0);
  if (w.error || (port = service(s)) < 0) { wire_writer_free(&w); return -1; }
  __mynos_inside_begin();
  if ((ch = mynos_connectToPort(port)) < 0) { __mynos_inside_end(); wire_writer_free(&w); return -1; }
  ret = mynos_send(ch, w.buf, w.len, 0);
  wire_writer_free(&w);
  if (ret >= 0) ret = mynos_recv(ch, &msg, 0, ms > 0 ? (unsigned int)ms : 0);
  mynos_freeChannel(ch);                  /* (a wait given up: its answer fails) */
  __mynos_inside_end();
  if (ret == MYNOS_ERR_EXPIRED) return 0;
  if (ret < 0) return -1;
  wire_reader_init(&r, msg->start, msg->size);
  if (wire_get_int(&r) != 0) {            /* an error: invalid, not a service with it */
    mynos_freeMsg(&msg);
    no_wait[s] = 1;
    return -1;
  }
  k = (int)wire_get_int(&r);
  for (i = 0; i < n; i++) out[i] = i < k ? (int)wire_get_int(&r) : FS_CAN_READ | FS_CAN_WRITE;
  ret = r.error ? -1 : 1;
  mynos_freeMsg(&msg);
  return ret;
}

/* the pipes poll_wait gathered: their Ready, in one request if they are
   one service's that has it, else one each; revents set (added to); how
   many fds it made ready. With ms (nothing else waited for), that request
   also waits, ms at most (-1: no limit): *waited 1 if the time passed (0
   ready), 2 if it was answered. *together: 0 if they are of more than one
   service, or it has no FS_WAIT (then no wait here: poll_wait's naps) */
static int pipes_look(struct pollfd * fds, int np, int * pslot, int * pidx, int * pside,
                      int * pwant, int * pval, long ms, int * waited, int * together)
{
  int i, count = 0, ps = files[pslot[0]].service, r = -1;
  *waited = 0;
  for (i = 1; i < np; i++) if (files[pslot[i]].service != ps) *together = 0;
  if (*together && (r = pipes_ready(ps, np, pslot, pwant, pval, ms)) == 0) {
    *waited = 1;
    return 0;                             /* (the time passed, nothing ready) */
  }
  if (r < 0) {
    *together = 0;
    for (i = 0; i < np; i++) pval[i] = pipe_ready(pslot[i]);
  } else if (ms) *waited = 2;
  for (i = 0; i < np; i++) {
    int k = pidx[i], v = pval[i];
    short ev = 0, before;
    if (pside[i] == 0) {                  /* a pipe */
      if (v & FS_CAN_READ) ev |= POLLIN | POLLRDNORM;
      if (v & FS_CAN_WRITE) ev |= POLLOUT | POLLWRNORM;
      if (v & FS_HUNG_UP) ev |= files[pslot[i]].ro ? POLLHUP : POLLERR;
    } else if (pside[i] == 1) {           /* a local socket's reading pipe */
      if (v & (FS_CAN_READ | FS_HUNG_UP)) ev |= POLLIN | POLLRDNORM;
      /* (POLLHUP: that side hung up, and the writing one too, or it has none) */
      if (v & FS_HUNG_UP && !(i + 1 < np && pidx[i + 1] == k && pside[i + 1] == 2)) ev |= POLLHUP;
    } else {                              /* its writing pipe */
      if (v & (FS_CAN_WRITE | FS_HUNG_UP)) ev |= POLLOUT | POLLWRNORM;
      if (v & FS_HUNG_UP && i > 0 && pidx[i - 1] == k && pside[i - 1] == 1 && pval[i - 1] & FS_HUNG_UP)
        ev |= POLLHUP;
    }
    before = fds[k].revents;
    fds[k].revents |= ev & (fds[k].events | POLLHUP | POLLERR | POLLNVAL);
    if (!before && fds[k].revents) count++;
  }
  return count;
}

/* (run: __mynos_runs() when the wait began, for the caller; sfd, sidx,
   sev, srev: room for nfds, the sockets' part) */
static int poll_in(struct pollfd * fds, nfds_t nfds, int timeout, unsigned int run,
                   int * sfd, int * sidx, short * sev, short * srev)
{
  long deadline = timeout > 0 ? now_ms() + timeout : 0;
  long slice = 1;
  /* poll's pipes, asked together after the look at the rest: their slots,
     which of fds (pidx), which side (0 a pipe; a local socket's: 1 its
     reading pipe, 2 its writing one), what is waited for, their Ready */
  int pslot[PIPES_MAX], pidx[PIPES_MAX], pside[PIPES_MAX], pwant[PIPES_MAX], pval[PIPES_MAX];
  for (;;) {
    int count = 0, nsock = 0, console = 0, event = 0, pipes = 0, i, np = 0, together = 1;
    long due = -1;                      /* a timerfd's */
    unsigned int gen = __mynos_event_ops ? __mynos_event_ops->generation() : 0;
    long left = timeout < 0 ? -1 : timeout == 0 ? 0 : deadline - now_ms();
    if (left < -1) left = 0;
    for (i = 0; i < (int)nfds; i++) {
      int fd = fds[i].fd, f;
      short ev = 0;
      fds[i].revents = 0;
      if (fd < 0) continue;
      f = std_fd(fd);
      if (SOCKET(f)) {
        int in, out;
        if (__mynos_sock_ops->local(f, &in, &out)) {      /* AF_UNIX: pipes */
          int si = in < 0 ? -1 : file_slot(std_fd(in)), so = out < 0 ? -1 : file_slot(std_fd(out));
          pipes = 1;
          if ((in >= 0 && si < 0) || (out >= 0 && so < 0) || np + 2 > PIPES_MAX) {
            /* (a side gone, or too many: asked here, each, as ever) */
            int r = in < 0 ? 0 : __mynos_pipe_ready(in), w = out < 0 ? 0 : __mynos_pipe_ready(out);
            together = 0;
            if (r & (FS_CAN_READ | FS_HUNG_UP) || in < 0) ev |= POLLIN | POLLRDNORM;
            if (w & (FS_CAN_WRITE | FS_HUNG_UP) || out < 0) ev |= POLLOUT | POLLWRNORM;
            if (r & FS_HUNG_UP && (w & FS_HUNG_UP || out < 0)) ev |= POLLHUP;
            fds[i].revents = ev & (fds[i].events | POLLHUP | POLLERR | POLLNVAL);
            if (fds[i].revents) count++;
            continue;
          }
          /* (asked below, all together; a side that is not there: ready, as ever) */
          if (in < 0) ev |= POLLIN | POLLRDNORM;
          if (out < 0) ev |= POLLOUT | POLLWRNORM;
          fds[i].revents = ev & fds[i].events;
          if (fds[i].revents) count++;
          if (in >= 0) {
            pslot[np] = si; pidx[np] = i; pside[np] = 1;
            pwant[np++] = (fds[i].events & (POLLIN | POLLRDNORM) ? FS_CAN_READ : 0) | FS_HUNG_UP;
          }
          if (out >= 0) {
            pslot[np] = so; pidx[np] = i; pside[np] = 2;
            pwant[np++] = (fds[i].events & (POLLOUT | POLLWRNORM) ? FS_CAN_WRITE : 0) | FS_HUNG_UP;
          }
          continue;
        }
        sfd[nsock] = f;
        sev[nsock] = fds[i].events;
        sidx[nsock++] = i;
        continue;
      }
      if (EVENT(f)) {
        long d = __mynos_event_ops->due(f);
        event = 1;
        ev = __mynos_event_ops->ready(f);
        if (d >= 0 && (due < 0 || d < due)) due = d;
        if (__mynos_pts_name(f)) console = 1;
      } else if (f == 0 && service_port(console_name(), &console_cache) >= 0) {
        console = 1;
        if ((fds[i].events & (POLLIN | POLLRDNORM)) && __mynos_console_ready(console_cache.port))
          ev = POLLIN | POLLRDNORM;
      } else if (f >= FD_BASE && file_slot(f) < 0)
        ev = POLLNVAL;
      else if (f >= FD_BASE && files[file_slot(f)].pipe) {
        pipes = 1;
        if (np < PIPES_MAX) {                             /* (asked below, all together) */
          pslot[np] = file_slot(f); pidx[np] = i; pside[np] = 0;
          pwant[np++] = (fds[i].events & (POLLIN | POLLRDNORM) ? FS_CAN_READ : 0)
                      | (fds[i].events & (POLLOUT | POLLWRNORM) ? FS_CAN_WRITE : 0) | FS_HUNG_UP;
          continue;
        }
        together = 0;
        {
          int can = pipe_ready(file_slot(f)), wr = !files[file_slot(f)].ro;
          if (can & FS_CAN_READ) ev |= POLLIN | POLLRDNORM;
          if (can & FS_CAN_WRITE) ev |= POLLOUT | POLLWRNORM;
          if (can & FS_HUNG_UP) ev |= wr ? POLLERR : POLLHUP;
        }
      }
      else
        ev = POLLIN | POLLRDNORM | POLLOUT | POLLWRNORM;
      fds[i].revents = ev & (fds[i].events | POLLHUP | POLLERR | POLLNVAL);
      if (fds[i].revents) count++;
    }
    if (np) {
      /* only pipes, nothing else ready: tmpfs's look waits for them too, as
         long as poll may (with handlers, SIGNAL_SLICE_MS at a time: whether
         one has run, as below); one request a wake-up */
      long ms = 0;
      int waited;
      if (!count && !nsock && !console && !event && due < 0 && timeout != 0) {
        ms = timeout < 0 ? -1 : deadline - now_ms();
        if (timeout > 0 && ms <= 0) ms = 0;
        else if (__mynos_signals_on && (ms < 0 || ms > SIGNAL_SLICE_MS)) ms = SIGNAL_SLICE_MS;
      }
      count += pipes_look(fds, np, pslot, pidx, pside, pwant, pval, ms, &waited, &together);
      if (waited && !count) {             /* (the time passed: as below) */
        /* (answered for what this poll does not report, a local socket's side
           hung up: not waited again at once, which would spin) */
        if (waited == 2) mynos_sleep(1000);
        if (timeout > 0 && now_ms() >= deadline) return 0;
        if (__mynos_signals_on) __mynos_wait_look();
        if (__mynos_runs() != run) { errno = EINTR; return -1; }
        continue;
      }
    }
    if (nsock) {
      long most = pipes ? slice : POLL_SLICE_MS;
      long wait = count || event ? 0 : console || pipes ? (left < 0 || left > most
                                         ? most : left) : left;
      if (__mynos_signals_on && (wait < 0 || wait > SIGNAL_SLICE_MS)) wait = SIGNAL_SLICE_MS;
      if (__mynos_sock_ops->poll(sfd, sev, nsock, (int)wait, srev) < 0) return -1;
      for (i = 0; i < nsock; i++) {
        fds[sidx[i]].revents = srev[i];
        if (srev[i]) count++;
      }
    }
    if (count || timeout == 0 || (timeout > 0 && now_ms() >= deadline))
      return count;
    if (__mynos_signals_on) __mynos_wait_look();
    if (__mynos_runs() != run) { errno = EINTR; return -1; }
    if (event) {
      long nap = timeout < 0 ? -1 : deadline - now_ms();
      if ((nsock || pipes) && (nap < 0 || nap > slice)) nap = slice;
      if (console && (nap < 0 || nap > POLL_SLICE_MS)) nap = POLL_SLICE_MS;
      if (due >= 0 && (nap < 0 || nap > due)) nap = due;
      if (__mynos_signals_on && (nap < 0 || nap > SIGNAL_SLICE_MS)) nap = SIGNAL_SLICE_MS;
      if (slice < EVENT_SLICE_MS) slice *= 2;
      __mynos_event_ops->wait(gen, timeout > 0 && nap < 0 ? 0 : nap);
    } else if (!nsock) {                /* the console, or nothing: wait */
      long nap = pipes ? slice : POLL_SLICE_MS;
      if (timeout > 0 && deadline - now_ms() < nap) nap = deadline - now_ms();
      if (!console && !pipes && timeout > 0) nap = deadline - now_ms();
      if (__mynos_signals_on && nap > SIGNAL_SLICE_MS) nap = SIGNAL_SLICE_MS;
      if (nap > 0) mynos_sleep(nap * 1000);
    }
    if (pipes && !event && slice < EVENT_SLICE_MS) slice *= 2;
  }
}

/* up to POLL_MAX descriptors, the sockets' part on the stack; more (up to
   as many as a process may have open, as Linux's RLIMIT_NOFILE) on the heap:
   wineserver polls all its clients' pipes (mynos-m3mx.20) */
static int poll_wait(struct pollfd * fds, nfds_t nfds, int timeout, unsigned int run)
{
  int sfd[POLL_MAX], sidx[POLL_MAX], r;
  short sev[POLL_MAX], srev[POLL_MAX];
  int * h;
  if (nfds <= POLL_MAX) return poll_in(fds, nfds, timeout, run, sfd, sidx, sev, srev);
  if (nfds > FD_MAX) { errno = EINVAL; return -1; }
  if ((h = malloc(nfds * (2 * sizeof(int) + 2 * sizeof(short)))) == NULL) { errno = ENOMEM; return -1; }
  r = poll_in(fds, nfds, timeout, run, h, h + nfds, (short *)(h + 2 * nfds), (short *)(h + 2 * nfds) + nfds);
  free(h);
  return r;
}

/* (a handler that comes meanwhile is run here: signals.c) */
int __mynos_poll_since(struct pollfd * fds, nfds_t nfds, int timeout, unsigned int run)
{
  int r;
  if (timeout == 0 || !__mynos_signals_on) return poll_wait(fds, nfds, timeout, run);
  __mynos_wait_begin(1);
  r = poll_wait(fds, nfds, timeout, run);
  __mynos_wait_end();
  return r;
}

static unsigned int runs(void) { return __mynos_runs(); }

int poll(struct pollfd * fds, nfds_t nfds, int timeout)
{
  return __mynos_poll_since(fds, nfds, timeout, runs());
}

/* ppoll and pselect: the wait with another mask of signals. What was blocked
   and is waiting runs when the mask is put (GNU make's SIGCHLD, which it
   blocks but here: make -j waited for ever, mynos-7wqy.49): the count of
   the handlers run is read before, so the wait ends with EINTR */
static unsigned int mask_put(const sigset_t * mask, sigset_t * old)
{
  unsigned int run = runs();
  if (mask && __mynos_mask_set) __mynos_mask_set(mask, old);
  return run;
}
static void mask_back(const sigset_t * mask, const sigset_t * old)
{
  if (mask && __mynos_mask_set) __mynos_mask_set(old, NULL);
}

int ppoll(struct pollfd * fds, nfds_t nfds, const struct timespec * ts,
          const sigset_t * mask)
{
  sigset_t old;
  unsigned int run = mask_put(mask, &old);
  int r = __mynos_poll_since(fds, nfds, ts ? (int)(ts->tv_sec * 1000 + (ts->tv_nsec + 999999) / 1000000) : -1, run);
  mask_back(mask, &old);
  return r;
}

/* select, over poll */
static int select_ms(int n, fd_set * rd, fd_set * wr, fd_set * ex, int ms, unsigned int run)
{
  struct pollfd p[FD_SETSIZE];
  int i, k = 0, count = 0;
  if (n < 0 || n > FD_SETSIZE) { errno = EINVAL; return -1; }
  for (i = 0; i < n; i++) {
    short ev = 0;
    if (rd && FD_ISSET(i, rd)) ev |= POLLIN;
    if (wr && FD_ISSET(i, wr)) ev |= POLLOUT;
    if (ex && FD_ISSET(i, ex)) ev |= POLLPRI;
    if (!ev) continue;
    p[k].fd = i;
    p[k].events = ev;
    k++;
  }
  if (__mynos_poll_since(p, k, ms, run) < 0) return -1;
  for (i = 0; i < k; i++)
    if (p[i].revents & POLLNVAL) { errno = EBADF; return -1; }
  if (rd) FD_ZERO(rd);
  if (wr) FD_ZERO(wr);
  if (ex) FD_ZERO(ex);
  for (i = 0; i < k; i++) {
    short r = p[i].revents;
    if (rd && (p[i].events & POLLIN) && (r & (POLLIN | POLLHUP | POLLERR))) {
      FD_SET(p[i].fd, rd); count++;
    }
    if (wr && (p[i].events & POLLOUT) && (r & (POLLOUT | POLLERR))) {
      FD_SET(p[i].fd, wr); count++;
    }
  }
  return count;
}

int select(int n, fd_set * rd, fd_set * wr, fd_set * ex, struct timeval * tv)
{
  return select_ms(n, rd, wr, ex,
                   tv ? (int)(tv->tv_sec * 1000 + (tv->tv_usec + 999) / 1000) : -1, runs());
}

int pselect(int n, fd_set * rd, fd_set * wr, fd_set * ex,
            const struct timespec * ts, const sigset_t * mask)
{
  sigset_t old;
  unsigned int run = mask_put(mask, &old);
  int r = select_ms(n, rd, wr, ex,
                    ts ? (int)(ts->tv_sec * 1000 + (ts->tv_nsec + 999999) / 1000000) : -1, run);
  mask_back(mask, &old);
  return r;
}

/* ---- locks: the file's service keeps them (fs/1's lock: tmpfs and fatfs;
   the others' files have none: EINVAL). A lock waited for is asked for
   again and again, 1 ms after, then 2, 4... up to 50 ms: who waits longest
   does not come first, and a deadlock is not seen (no EDEADLK) ---- */

/* 0, or -1 with errno; *who: whose lock is in the way (0: none) */
static int fs_lock(int slot, int how, double * first, double * last, int * who, int * whose)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  fs_start(&w, FS_LOCK);
  wire_put_int(&w, files[slot].fd);
  wire_put_int(&w, how);
  wire_put_float(&w, *first);
  wire_put_float(&w, *last);
  if (fs_request(files[slot].service, &w, &r, &msg) < 0) return -1;
  *who = (int)wire_get_int(&r);
  *whose = (int)wire_get_int(&r);
  *first = wire_get_float(&r);
  *last = wire_get_float(&r);
  mynos_freeMsg(&msg);
  if (r.error) { errno = EIO; return -1; }
  return 0;
}

static int lock_waiting(int slot, int how, double first, double last, int wait)
{
  long nap = 1;
  for (;;) {
    double a = first, b = last;
    int who, whose;
    if (fs_lock(slot, how, &a, &b, &who, &whose) < 0) return -1;
    if (!who) return 0;
    if (!wait) { errno = EAGAIN; return -1; }
    mynos_sleep(nap * 1000);
    if ((nap *= 2) > 50) nap = 50;
  }
}

static int record_lock(int slot, int cmd, struct flock * l)
{
  int own = cmd == F_GETLK || cmd == F_SETLK || cmd == F_SETLKW, how, who, whose;
  int mode = files[slot].oflags & O_ACCMODE;
  long long from = l->l_start;
  double first, last;
  if (!own && l->l_pid) { errno = EINVAL; return -1; }
  switch (l->l_type) {
  case F_RDLCK: how = FS_LK_SHARED; break;
  case F_WRLCK: how = FS_LK_EXCLUSIVE; break;
  case F_UNLCK: how = 0; break;
  default: errno = EINVAL; return -1;
  }
  switch (l->l_whence) {
  case SEEK_SET: break;
  case SEEK_CUR: from += files[slot].track ? files[slot].pos : fs_seek(slot, files[slot].fd, 0, SEEK_CUR); break;
  case SEEK_END: from += file_size(slot); break;
  default: errno = EINVAL; return -1;
  }
  first = (double)from;
  last = l->l_len == 0 ? INFINITY : first + (double)l->l_len - 1;
  if (l->l_len < 0) { first = (double)(from + l->l_len); last = (double)from - 1; }
  if (first < 0) { errno = EINVAL; return -1; }
  if (own) how |= FS_LK_PROCESS;
  if (cmd == F_GETLK || cmd == F_OFD_GETLK) {
    if (!(how & (FS_LK_SHARED | FS_LK_EXCLUSIVE))) { errno = EINVAL; return -1; }
    if (fs_lock(slot, how | FS_LK_TEST, &first, &last, &who, &whose) < 0) return -1;
    if (!who) { l->l_type = F_UNLCK; return 0; }
    l->l_type = whose & FS_LK_EXCLUSIVE ? F_WRLCK : F_RDLCK;
    l->l_whence = SEEK_SET;
    l->l_start = (off_t)first;
    l->l_len = isinf(last) ? 0 : (off_t)(last - first + 1);
    l->l_pid = who;
    return 0;
  }
  if ((how & FS_LK_SHARED && mode == O_WRONLY) || (how & FS_LK_EXCLUSIVE && mode == O_RDONLY)) {
    errno = EBADF;
    return -1;
  }
  return lock_waiting(slot, how, first, last, cmd == F_SETLKW || cmd == F_OFD_SETLKW);
}

int flock(int fd, int op)
{
  int slot = file_slot(std_fd(fd)), how;
  if (slot < 0) { errno = fcntl(fd, F_GETFL) < 0 ? EBADF : EINVAL; return -1; }
  switch (op & ~LOCK_NB) {
  case LOCK_SH: how = FS_LK_SHARED; break;
  case LOCK_EX: how = FS_LK_EXCLUSIVE; break;
  case LOCK_UN: how = 0; break;
  default: errno = EINVAL; return -1;
  }
  if (files[slot].pipe || files[slot].dev) { errno = EINVAL; return -1; }
  if (lock_waiting(slot, how | FS_LK_FLOCK, 0, INFINITY, !(op & LOCK_NB)) == 0) return 0;
  return -1;                              /* (EWOULDBLOCK is EAGAIN) */
}

/* the console's O_NONBLOCK: one for 0, 1, 2 and /dev/tty, the same terminal
   (as on Linux). This process's, and its fork's: a program started, or one
   that takes its place, reads a console that waits */
static int console_nonblock;

/* fcntl: a socket's or an eventfd's flags here (O_NONBLOCK), a pipe's and
   the console's. A file's: the access it was opened with; what is set,
   taken and without effect (a file never waits). Close-on-exec: each number's own. A file's locks: its
   service's (below). The rest to the kernel, which has no fcntl:
   -ENOSYS */
int fcntl(int fd, int cmd, ...)
{
  va_list ap;
  long arg;
  va_start(ap, cmd);
  arg = va_arg(ap, long);
  va_end(ap);
  if (cmd == F_DUPFD || cmd == F_DUPFD_CLOEXEC) return dup_from((int)arg, fd, cmd == F_DUPFD_CLOEXEC);
  if ((cmd == F_GETFD || cmd == F_SETFD) && fd >= 0 && fd < FDS &&
      (!EVENT(__mynos_dup_of(fd)) || __mynos_pts_name(__mynos_dup_of(fd)))) {
    if (fcntl(fd, F_GETFL) < 0) return -1;
    if (cmd == F_SETFD) __mynos_cloexec[fd] = (arg & FD_CLOEXEC) != 0;
    return cmd == F_GETFD && __mynos_cloexec[fd] ? FD_CLOEXEC : 0;
  }
  fd = __mynos_dup_of(fd);
  if (SOCKET(fd)) return __mynos_sock_ops->fcntl(fd, cmd, arg);
  if (EVENT(fd)) return __mynos_event_ops->fcntl(fd, cmd, arg);
  {
    int slot = file_slot(fd = std_of(fd));
    if (CLOSED(fd, slot)) { errno = EBADF; return -1; }
    if (slot >= 0 && files[slot].pipe && cmd == F_SETFL) {
      files[slot].nonblock = (arg & O_NONBLOCK) != 0;
      return 0;
    }
    if (slot >= 0 || (fd >= 0 && fd <= 2))
      switch (cmd) {
      case F_GETFL: return slot < 0 ? O_RDWR | (console_nonblock ? O_NONBLOCK : 0)
          : files[slot].oflags | (files[slot].pipe && files[slot].nonblock ? O_NONBLOCK : 0);
      case F_SETFL:
        if (slot < 0) console_nonblock = (arg & O_NONBLOCK) != 0;
        return 0;
      case F_GETLK: case F_SETLK: case F_SETLKW:
      case F_OFD_GETLK: case F_OFD_SETLK: case F_OFD_SETLKW:
        if (slot >= 0 && !files[slot].pipe && !files[slot].dev) return record_lock(slot, cmd, (struct flock *)arg);
        if (slot >= 0 && files[slot].dev) {            /* given, and in nobody's way: QEMU asks */
          if (cmd == F_GETLK || cmd == F_OFD_GETLK) ((struct flock *)arg)->l_type = F_UNLCK;
          return 0;                                    /* /dev/null whether there are locks */
        }
        errno = EINVAL;                                /* no locks on these */
        return -1;
      }
  }
  if (cmd == F_SETFL) arg |= O_LARGEFILE;
  return result(sys3(NR_fcntl, fd, cmd, arg));
}

static void (*exit_hook)(void);
static void close_pipes(void);
static void mappings_forked(void);
static void mappings_told(int child);
static int fs_share(int slot, int fd, int own);
static int sync_pos(int slot);

/* ---- the replaced functions ---- */

static int open_file(const char * path, int flags, int mode, int f);
static int say_stat(int s, wire_writer * w, struct stat * st, int ro);
extern mode_t __mynos_umask;           /* names.c */
int __mynos_set(int fd, const char * path, int follow, long mode, long uid, long gid, double at, double mt);

/* a file's number (stat's st_ino), which the services do not have: made of
   its service's name and its own there, so one for each path, and the same
   for all; st_dev of its service's. (Programs tell by them two files from
   one with two names: musl's loader its libraries, cp and mv theirs) */
static unsigned long long mixed(unsigned long long h, const char * a)
{
  for (; *a; a++) h = (h ^ (unsigned char)*a) * 0x100000001B3ULL;     /* FNV-1a */
  return h;
}
static void file_number(struct stat * st, int s, const char * name)
{
  unsigned long long h = mixed(0xCBF29CE484222325ULL, fservices[s].name);
  st->st_dev = (h & 0xFFFFFF) | 1;
  st->st_ino = (mixed(h * 31, name) >> 1) | 1;
}

/* ---- /dev: null, zero, full, random and urandom answered here; tty,
   stdin, stdout, stderr and fd/N another number for what is open. No
   directory shows them ---- */
enum { DEV_NONE, DEV_NULL, DEV_ZERO, DEV_FULL, DEV_RANDOM, DEV_NUMBER,
       DEV_DIR };                       /* not of /dev: a directory opened, its path in path */

/* what a path of /dev is; *n: the number it stands for */
static int device(const char * path, int * n)
{
  static const struct { const char * name; int dev, n; } names[] = {
    { "null", DEV_NULL, 0 }, { "zero", DEV_ZERO, 0 }, { "full", DEV_FULL, 0 },
    { "random", DEV_RANDOM, 0 }, { "urandom", DEV_RANDOM, 0 }, { "tty", DEV_NUMBER, 0 },
    { "stdin", DEV_NUMBER, 0 }, { "stdout", DEV_NUMBER, 1 }, { "stderr", DEV_NUMBER, 2 },
  };
  unsigned int i;
  if (strncmp(path, "/dev/", 5)) return DEV_NONE;
  for (i = 0; i < sizeof names / sizeof names[0]; i++)
    if (!strcmp(path + 5, names[i].name)) { *n = names[i].n; return names[i].dev; }
  if (!strncmp(path + 5, "fd/", 3) && path[8] >= '0' && path[8] <= '9') { *n = atoi(path + 8); return DEV_NUMBER; }
  return DEV_NONE;
}

static int free_slot(void);
static void give_back(int slot);

static int open_device(int dev, const char * path, int flags)
{
  int slot;
  if ((slot = free_slot()) < 0) { errno = EMFILE; return -1; }
  memset(&files[slot], 0, sizeof files[slot]);
  files[slot].dev = dev;
  files[slot].oflags = flags & (O_ACCMODE | O_APPEND);
  files[slot].ro = (flags & O_ACCMODE) == O_RDONLY;
  files[slot].given = files[slot].apart = -1;
  files[slot].path = strdup(path);
  files[slot].serial = 0;
  files[slot].used = 1;
  return FILE_NAME(slot);
}

static ssize_t device_read(int slot, void * buf, size_t count)
{
  size_t done = 0;
  switch (files[slot].dev) {
  case DEV_NULL: return 0;
  case DEV_DIR: errno = EISDIR; return -1;
  case DEV_RANDOM:
    while (done < count) {
      ssize_t n = getrandom((char *)buf + done, count - done > 256 ? 256 : count - done, 0);
      if (n <= 0) return done ? (ssize_t)done : -1;
      done += n;
    }
    return done;
  default: memset(buf, 0, count); return count;
  }
}

/* a directory, open only to read (errno: what opening it as a file said):
   nothing is open at its service, its path is kept. For fsync, fstat,
   fchdir, fdopendir and what starts from a directory (openat) */
static int open_directory(const char * path, int flags, int only_named)
{
  char clean[CWD_MAX], whole[CWD_MAX + 1];
  struct stat st;
  int fd, e = errno;
  if (stat(path, &st) < 0 || !S_ISDIR(st.st_mode) || absolute(path, clean, sizeof clean) < 0) { errno = e; return -1; }
  /* (to read it: its names) */
  if (!only_named && access(path, R_OK) < 0 && errno == EACCES) return -1;
  snprintf(whole, sizeof whole, "/%s", clean);
  if ((fd = open_device(DEV_DIR, whole, flags)) >= 0) __mynos_cloexec[fd] = (flags & O_CLOEXEC) != 0;
  return fd;
}

/* an open directory's path, or NULL (EBADF, ENOTDIR) */
const char * __mynos_dir_path(int fd)
{
  int slot = file_slot(std_fd(fd));
  if (slot >= 0 && files[slot].dev == DEV_DIR) return files[slot].path;
  errno = fcntl(fd, F_GETFL) < 0 ? EBADF : ENOTDIR;
  return NULL;
}

/* an open descriptor's path, absolute and clean, into buf: its length, or
   -1 (EBADF; ENOENT for one with no path: a pipe, a socket, a device).
   What Linux's /proc/self/fd/N says, and what Bun's realpath reads (it
   opens a path with O_PATH, then asks): Claude Code took its working
   directory for missing (mynos-n1kt.5). (__mynos_fd_path below: the
   path as kept, for exec) */
ssize_t __mynos_fd_link(int fd, char * buf, size_t n)
{
  char clean[CWD_MAX];
  size_t len;
  int slot = file_slot(std_fd(fd));
  if (slot < 0) { errno = fcntl(fd, F_GETFL) < 0 ? EBADF : ENOENT; return -1; }
  if (!files[slot].path || files[slot].path[0] != '/') { errno = ENOENT; return -1; }
  if (absolute(files[slot].path, clean, sizeof clean) < 0) return -1;
  len = strlen(clean) + 1;
  if (len > n) len = n;
  if (len) buf[0] = '/';
  if (len > 1) memcpy(buf + 1, clean, len - 1);
  return (ssize_t)len;
}

int fchdir(int fd)
{
  const char * path = __mynos_dir_path(fd);
  return path ? chdir(path) : -1;
}

int open(const char * path, int flags, ...)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  int mode = 0;
  if (flags & O_CREAT) {
    va_list ap;
    va_start(ap, flags);
    mode = va_arg(ap, int);
    va_end(ap);
  }
  {
    int fd, n, dev = device(path, &n);
    if (dev == DEV_NUMBER) {
      /* the terminal: the controlling one, if we know it (xterm's child
         opens its pseudo-terminal, then this, before it has it on 0, 1 and
         2); else whichever of the three is one, or none (a program with no
         terminal: Linux's ENXIO) */
      if (!strcmp(path, "/dev/tty")) {
        if ((fd = __mynos_ctty_open(flags)) != -2) return fd;
        for (n = 0; n < 3 && !isatty(n); n++) ;
        if (n == 3) { errno = ENXIO; return -1; }
      }
      return dup_from(0, n, (flags & O_CLOEXEC) != 0);
    }
    if (!dev && (fd = __mynos_pts_open(path, flags)) != -2) return fd;
    /* O_PATH: a file named, neither read nor written. musl counts it in
       O_ACCMODE, and it was taken for a write: on a folder EISDIR, on the
       RAM disk EROFS (Emacs's file-attributes). Opened to read; a link
       itself (O_NOFOLLOW), which MyNOS cannot open, EINVAL: Emacs and
       gnulib ask fstatat then */
    if (flags & O_PATH) {
      int nofollow = flags & O_NOFOLLOW;
      struct opening o = { O_RDONLY | (flags & (O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)), 0, 0, 0, 1 };
      fd = open_followed(path, &o);
      if (fd < 0 && nofollow && errno == ELOOP) errno = EINVAL;
      return __mynos_number(fd);
    }
    /* a new file's permissions: 0644 without asking; others asked for, once
       it is known that it is new */
    mode &= ~__mynos_umask & 07777;
    if ((flags & O_CREAT) && mode != 0644) {
      int made = open_with_mode(path, flags, mode);
      if (made >= 0 || errno != ENOTSUP) return __mynos_number(made);
      if (!(flags & O_EXCL) && ((made = open_named(path, flags & ~O_CREAT, 0)) >= 0 || errno != ENOENT)) return __mynos_number(made);
      made = open_named(path, flags | O_EXCL, mode);
      if (made < 0 && errno == EEXIST && !(flags & O_EXCL)) {
        /* another made it meanwhile; or a link that leads to nothing: made there */
        made = open_named(path, flags & ~O_CREAT, 0);
        if (made >= 0 || errno != ENOENT) return __mynos_number(made);
        made = open_named(path, flags, mode);
      }
      if (made >= FD_BASE) { int e = errno; __mynos_set(made, NULL, 1, mode, -1, -1, -1, -1); errno = e; }
      return __mynos_number(made);
    }
    return __mynos_number(open_named(path, flags, mode));
  }
}

/* a file or one of /dev's, its name (a redirection's: no number of the
   program's; /dev/stderr and the like are one of 0-2) */
extern int __mynos_is_pager;          /* trace.c */
static int open_here(const char * path, void * arg);

/* pagerd opens files for others, and looks at the path they give (permit):
   to it a link is an error (ELOOP), so that what it opens is what it looked
   at (mynos-ih0t) */
static int open_followed(const char * path, struct opening * o)
{
  int r;
  if (!__mynos_is_pager) return followed(path, open_here, o);
  r = open_here(path, o);
  if (r < 0 && errno == ELNRNG) errno = ELOOP;
  return r;
}

/* a new file with that mode, in one request: -1 with ENOTSUP if its service
   takes none */
static int open_with_mode(const char * path, int flags, int mode)
{
  struct opening o = { flags, mode, 0, 1 };
  return open_followed(path, &o);
}

static int open_named(const char * path, int flags, int mode)
{
  struct opening o = { flags, mode, 0 };
  return open_followed(path, &o);
}

static int open_here(const char * path, void * arg)
{
  const struct opening * o = arg;
  const int flags = o->flags, mode = o->mode;
  int fd, n, dev = device(path, &n);
  if (o->look && !dev) return open_file(path, flags, 0, FS_O_LOOK);
  if (dev == DEV_NUMBER) { if (n <= 2) return n; errno = ENOENT; return -1; }
  if (dev) {
    if ((fd = open_device(dev, path, flags)) >= 0) __mynos_cloexec[fd] = (flags & O_CLOEXEC) != 0;
    return fd;
  }
  fd = open_file(path, flags, mode, o->with_mode ? FS_O_MODE(mode) : 0);
  if (fd < 0 && (errno == EISDIR || errno == ENOENT) && !redir_opening &&
      (flags & (O_ACCMODE | O_CREAT)) == O_RDONLY)
    return open_directory(path, flags, o->only_named);
  if (fd >= 0 && (flags & O_DIRECTORY)) { close(fd); errno = ENOTDIR; return -1; }
  /* a pipe with a name (mkfifo): until its other end is open too, as on
     Linux. Not a redirection's: who made it may have finished already. Nor
     one open both ways, which is its own other end */
  if (FILE_SLOT(fd) >= 0 && files[FILE_SLOT(fd)].pipe && !redir_opening && !(flags & O_NONBLOCK) && (flags & O_ACCMODE) != O_RDWR) {
    long nap = 1;
    int can;
    while (can = pipe_ready(FILE_SLOT(fd)), (can & FS_HUNG_UP) && !(can & FS_CAN_READ)) {
      mynos_sleep(nap * 1000);
      if (nap < 16) nap *= 2;
    }
  }
  return fd;
}

/* a slot taken: from free_slot, before it is used, until its file is closed
   whole. Threads open and close at once: two were given one slot, and one
   freed too soon had its new file closed by who was closing the old */
static char slot_taken[FD_MAX];

static int free_slot(void)
{
  int slot, limit = redir_opening ? FD_MAX : FD_MAX - 3;
  for (slot = 0; slot < limit; slot++)
    if (!__atomic_load_n(&slot_taken[slot], __ATOMIC_ACQUIRE) && !files[slot].used &&
        !__atomic_exchange_n(&slot_taken[slot], 1, __ATOMIC_ACQ_REL)) {
      if (!files[slot].used) { slot_given(slot); return slot; }   /* (a program's first ones: given, not taken) */
      __atomic_store_n(&slot_taken[slot], 0, __ATOMIC_RELEASE);
    }
  return -1;
}

static void slot_free(int slot)
{
  __atomic_store_n(&slot_taken[slot], 0, __ATOMIC_RELEASE);
}

/* f: fs/1's flags besides those of flags (pipe's) */
static int open_file(const char * path, int flags, int mode, int f)
{
  char name[FS_NAMEMAX];
  wire_writer w;
  long long fd;
  int slot, s, ro, given = f;

  if ((s = resolve_ro(path, name, &ro)) < 0) return -1;
  trace_resolve(path, s, name);
  if (service(s) < 0) {
    /* no RAM disk: the kernel's own file, the bytecode ocamlrun runs, by
       its name only (the kernel gives it for any: before mountd, /home/user
       would be it, consoled's history read from it, mynos-ewyy.1) */
    if (is_memrofs(s) && !strcmp(name, KERNEL_BYTECODE))
      return result(sys3(NR_open, (long)path, flags, mode));
    errno = ENOENT;
    return -1;
  }
  if (!name[0]) { errno = EISDIR; return -1; }
  /* mounted read-only: no writes (the service may take them) */
  if (ro && ((flags & O_ACCMODE) != O_RDONLY || (flags & (O_CREAT | O_TRUNC)))) {
    errno = EROFS;
    return -1;
  }

  /* (does it take the mode? Asked once: they came together) */
  if (FS_O_MODE_OF(f)) {
    if (fservices[s].modes == 0) {
      int known;
      fs_start(&w, FS_ACCESS);
      wire_put_cstring(&w, "");
      wire_put_int(&w, 0);
      wire_put_int(&w, 0);
      known = !is_memrofs(s) && !strchr(fservices[s].name, '/') && (fs_simple(s, &w, 0) >= 0 || errno == EACCES);
      fservices[s].modes = known ? 1 : -1;
    }
    if (fservices[s].modes < 0) { errno = ENOTSUP; return -1; }
  }
  if ((flags & O_ACCMODE) != O_RDONLY) f |= FS_O_WRITE;
  if ((flags & O_ACCMODE) == O_WRONLY) f |= FS_O_NOREAD;
  if (flags & O_CREAT)  f |= FS_O_CREAT;
  if (flags & O_TRUNC)  f |= FS_O_TRUNC;
  if (flags & O_APPEND) f |= FS_O_APPEND;
  if ((flags & (O_CREAT | O_EXCL)) == (O_CREAT | O_EXCL)) f |= FS_O_EXCL;
  /* we know pipes: tmpfs makes them (told only to it: the others' opens
     stay as they were, as the recorder shows them) */
  if (!strcmp(fservices[s].name, TMPFS_SERVICE)) f |= FS_O_PIPE | ((flags & O_ACCMODE) == O_RDWR ? FS_O_BOTH : 0);
  if (!is_memrofs(s) && !__mynos_is_pager) f |= FS_O_MAPPED;
  /* another machine's (NAME/service): these two are between this one's
     programs, services and pager; there an open to read is 0 and no more
     (an ipcd that exports read-only refuses the rest) */
  if (strchr(fservices[s].name, '/')) f &= ~(FS_O_MAPPED | FS_O_LOOK | FS_O_NOREAD);
  fs_start(&w, FS_OPEN);
  wire_put_cstring(&w, name);
  wire_put_int(&w, f);
  if ((fd = fs_simple(s, &w, 1)) < 0) {
    if (is_memrofs(s) && errno == ENOENT && !strcmp(name, KERNEL_BYTECODE))
      return result(sys3(NR_open, (long)path, flags, 0));
    if (errno == ELNRNG && met.behind == (int)strlen(name)) {        /* the file itself is a link */
      if ((flags & (O_CREAT | O_EXCL)) == (O_CREAT | O_EXCL)) errno = EEXIST;
      else if (flags & O_NOFOLLOW) errno = ELOOP;
    }
    if (errno == ESTALE && (flags & O_TRUNC)) {
      /* emptied by the pager, which has its pages */
      int o = open_file(path, flags & ~O_TRUNC, mode, given);
      if (o >= 0 && ftruncate(o, 0) < 0) { int e = errno; close(o); errno = e; return -1; }
      return o;
    }
    return -1;
  }
  if ((slot = free_slot()) < 0) {
    fs_start(&w, FS_CLOSE);
    wire_put_int(&w, fd);
    fs_simple(s, &w, 0);
    errno = EMFILE;
    return -1;
  }
  files[slot].service = s;
  files[slot].fd = (int)fd;
  files[slot].path = NULL;
  files[slot].dev = DEV_NONE;
  files[slot].pipe = fd >= FS_PIPE_FD;
  if (files[slot].pipe) exit_hook = close_pipes;
  files[slot].nonblock = (flags & O_NONBLOCK) != 0;
  files[slot].given = files[slot].apart = -1;
  {
    struct stat st;
    file_number(&st, s, name);
    files[slot].dev_no = st.st_dev;
    files[slot].ino = st.st_ino;
  }
  files[slot].shared = 0;
  files[slot].track = !(flags & O_APPEND) && !files[slot].pipe;
  files[slot].ro = (flags & O_ACCMODE) == O_RDONLY;
  files[slot].oflags = flags & (O_ACCMODE | O_APPEND);
  files[slot].mro = ro;
  files[slot].pos = files[slot].spos = 0;
  files[slot].version = -1;
  files[slot].asked = files[slot].lent = files[slot].routed = files[slot].astray = 0;
  if (path[0] == '/') files[slot].path = strdup(path);
  else {
    char cwd[CWD_MAX];
    if (getcwd(cwd, sizeof cwd) != NULL && (files[slot].path = malloc(strlen(cwd) + strlen(path) + 2)))
      sprintf(files[slot].path, "%s%s%s", cwd, cwd[strlen(cwd) - 1] == '/' ? "" : "/", path);
  }
  __mynos_cloexec[FILE_NAME(slot)] = (flags & O_CLOEXEC) != 0;
  files[slot].used = 1;                 /* (all of it is there: other threads look) */
  __mynos_fork_ready();
  return FILE_NAME(slot);
}

/* what a pipe's descriptor would be answered at once (FS_CAN_READ...);
   a service that cannot say (an older one): anything */
static int pipe_ready(int slot)
{
  wire_writer w;
  long long v;
  int e = errno;
  fs_start(&w, FS_READY);
  wire_put_int(&w, files[slot].fd);
  if ((v = fs_simple(files[slot].service, &w, 1)) < 0) {
    errno = e;
    return FS_CAN_READ | FS_CAN_WRITE;
  }
  return (int)v;
}

/* A program's end closes its pipes: whoever waits at their other end is
   answered at once, not when tmpfs next looks whether we are alive. The
   files' services find that out by themselves. _Exit is what exit and
   _exit end with. (hook: set by the first pipe, so that a program without
   one does not take close along) */
static void (*exit_hook)(void);

static void close_pipes(void)
{
  int i, top = FILES_TOP;
  for (i = 0; i < top; i++)
    if (files[i].used && (files[i].pipe || files[i].temporary)) {
      wire_writer w;
      if (files[i].temporary && files[i].path) unlink(files[i].path);
      fs_start(&w, FS_CLOSE);
      wire_put_int(&w, files[i].fd);
      fs_simple(files[i].service, &w, 0);
    }
}

_Noreturn void _Exit(int status)
{
  void (*f)(void) = __atomic_exchange_n(&exit_hook, NULL, __ATOMIC_ACQ_REL);
  if (f) f();
  for (;;) sys3(NR_exit_group, status, 0, 0);
}

/* pipe: one of tmpfs's. Its name (.pipe-...) goes with its last descriptor:
   till then a program started can open it, and those it starts */
int pipe2(int p[2], int flags)
{
  int o[2], e;
  if (__mynos_pipes(o, flags) < 0) return -1;
  if ((o[0] = __mynos_number(o[0])) < 0) { e = errno; close(o[1]); errno = e; return -1; }
  if ((o[1] = __mynos_number(o[1])) < 0) { e = errno; close(o[0]); errno = e; return -1; }
  p[0] = o[0];
  p[1] = o[1];
  return 0;
}

int __mynos_pipes(int p[2], int flags)
{
  static unsigned int made;
  char name[64];
  int i, r, w, more = flags & (O_NONBLOCK | O_CLOEXEC), e;
  if (flags & ~(O_NONBLOCK | O_CLOEXEC)) { errno = EINVAL; return -1; }
  for (i = 0; i < 100; i++) {
    snprintf(name, sizeof name, "/tmp/.pipe-%d-%u", (int)getpid(),
             __atomic_fetch_add(&made, 1, __ATOMIC_RELAXED));
    r = open_file(name, O_RDONLY | O_CREAT | O_EXCL | more, 0600, FS_O_MKPIPE);
    if (r < 0 && errno == EEXIST) continue;
    if (r < 0) return -1;
    w = open_file(name, O_WRONLY | more, 0, 0);
    e = errno;
    if (w < 0) { close(r); errno = e; return -1; }
    p[0] = r;
    p[1] = w;
    return 0;
  }
  return -1;
}

int __mynos_pipe(const char * name, int flags, int make)
{
  return open_file(name, flags, 0600, make ? FS_O_MKPIPE : 0);
}

int __mynos_pipe_ready(int fd)
{
  int slot = file_slot(std_fd(fd));
  return slot < 0 ? FS_HUNG_UP : pipe_ready(slot);
}

/* a pipe with a name: of /tmp (tmpfs), there until it is removed, as POSIX
   has it (a socket's goes with its maker: __mynos_pipe); its mode the one
   asked for, less umask's (mynos-7wqy.1) */
int mkfifo(const char * path, mode_t mode)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  {
    /* (a name there already: EEXIST, before a file service that keeps no
       pipes says EPERM: ext2, pjdfstest's mkfifo/09) */
    struct stat st;
    if (lstat(path, &st) == 0) { errno = EEXIST; return -1; }
  }
  int fd = open_file(path, O_RDONLY | O_CREAT | O_EXCL, mode, FS_O_MKPIPE | FS_O_KEEP);
  if (fd < 0) return -1;
  if (!files[FILE_SLOT(fd)].pipe) { unlink(path); close(fd); errno = EPERM; return -1; }
  close(fd);
  mode &= ~__mynos_umask & 07777;
  if (mode != 0600 && chmod(path, mode) < 0) { int e = errno; unlink(path); errno = e; return -1; }
  return 0;
}

int pipe(int p[2])
{
  return pipe2(p, 0);
}

/* ---- fork ----
   A service's descriptor is its process's: the child's would be refused.
   Before a fork the parent asks the service for another descriptor of each
   open file (fs/1's share), and the child takes it as its own: a pipe never
   lacks its writer in between. As on Linux the two have one position, the
   service's from then on: neither process keeps one, nor the file's bytes,
   and what one writes the other goes on after. A service without share
   (secrets, an ssh server's files): the child opens the file again by its
   name, its position its own. Sockets go the same way (socket.c, net/1's
   take). The parent goes on once the child has them: one that ended at once
   (a daemon's) would leave the child nobody's, with nothing to take. */

/* another descriptor of an open file, with its position or one of its own */
static int fs_share(int slot, int fd, int own)
{
  wire_writer w;
  fs_start(&w, FS_SHARE);
  wire_put_int(&w, fd);
  wire_put_bool(&w, own);
  return (int)fs_simple(files[slot].service, &w, 1);
}

static int fs_take(int slot, int fd)
{
  wire_writer w;
  fs_start(&w, FS_TAKE);
  wire_put_int(&w, fd);
  wire_put_int(&w, 0);                  /* (from our parent) */
  return (int)fs_simple(files[slot].service, &w, 0);
}

/* ---- a program started (posix_spawn.c): the descriptors it is given ----
   The parent makes one for it of each (share) and names them in the child's
   environment, MYNOS_FDS=NUMBER=SERVICE:FD:FLAGS,...; once it knows its pid
   they are the child's (take). The child has them before main: from then
   on a pipe has its reader or its writer, whatever the parent closes.
   execve (exec.c) names there all that the program it becomes is to have:
   the pid is the same, so they are its already. It says also, in a way a
   program from before execve passes over (no ":"),
     NUMBER=@N       NUMBER stands for what N opened: the console's (0, 1, 2),
                     a socket's (socket.c)
     NUMBER=@-       a number closed (0, 1, 2)
     NUMBER=@DEV.FLAGS.d  one of /dev's, answered here */

int __mynos_share_fd(int fd, char * s, int size, char * path, int plen)
{
  int of = std_of(__mynos_dup_of(fd)), slot = file_slot(of), n;
  if (of >= 0 && of <= 2) return 1;
  if (slot < 0) { errno = EBADF; return -1; }
  pthread_mutex_lock(FILE_LOCK(slot));
  n = files[slot].dev || (files[slot].track && sync_pos(slot) < 0) ? -1 : fs_share(slot, files[slot].fd, 0);
  files[slot].temporary = 0;            /* (another's too: tmpfs takes its name away) */
  if (n >= 0 && !files[slot].pipe) {
    files[slot].shared = 1;
    files[slot].track = 0;
  }
  pthread_mutex_unlock(files[slot].ro ? &blocks_lock : &rw_lock[slot]);
  s[0] = path[0] = 0;
  if (n >= 0) snprintf(s, size, "%s:%d:%d%s", fservices[files[slot].service].name, n,
                       files[slot].oflags, files[slot].pipe ? "p" : "");
  if (files[slot].path) snprintf(path, plen, "%s", files[slot].path);
  return 0;
}

/* pid's from now on; pid -1: no child to have it, closed */
void __mynos_give_fd(const char * s, int pid)
{
  char name[64];
  const char * c = strchr(s, ':');
  wire_writer w;
  int sv;
  if (!c || c - s >= (int)sizeof name) return;
  memcpy(name, s, c - s);
  name[c - s] = 0;
  if ((sv = service_named(name)) < 0) return;
  fs_start(&w, pid < 0 ? FS_CLOSE : FS_TAKE);
  wire_put_int(&w, atoi(c + 1));
  if (pid >= 0) wire_put_int(&w, pid);
  fs_simple(sv, &w, 0);
}

/* a place for what a number, or a name of the program before (a socket's
   pipe: they come first), stands for: the name's own, a number's any */
static int given_slot(int number)
{
  int slot = FILE_SLOT(number);
  if (slot < 0 || files[slot].used)
    for (slot = 0; slot < FD_MAX && files[slot].used; slot++) ;
  if (slot == FD_MAX) return -1;
  memset(&files[slot], 0, sizeof files[slot]);
  slot_given(slot);
  return slot;
}

static void given_number(int number, int slot)
{
  if (number <= 2) redirected[number] = FILE_NAME(slot);
  else if (number < NUMBERS) stands[number] = FILE_NAME(slot) + 1;
  __mynos_fork_ready();
}

__attribute__((constructor)) static void take_given(void)
{
  const char * v = getenv("MYNOS_FDS");
  char * list, * p;
  if (!v || getenv("MYNOS_EXEC")) return;            /* (ld-mynos: the program's) */
  list = strdup(v);
  unsetenv("MYNOS_FDS");                /* (not our children's) */
  for (p = list; p && *p; ) {
    char * next = strchr(p, ','), * name, * end;
    int number, fd, flags, sv, slot, tries;
    if (next) *next++ = 0;
    number = strtol(p, &end, 10);
    p = next;
    if (*end != '=' || number < 0 || number >= FDS) continue;
    name = end + 1;
    if (*name == '@') {
      if (number >= NUMBERS) continue;
      if (name[1] == '-') { if (number <= 2) stands[number] = -1; continue; }
      fd = strtol(name + 1, &end, 10);
      if (*end != '.') {
        if (fd >= 0 && fd < FDS) stands[number] = fd + 1;
        continue;
      }
      flags = strtol(end + 1, &end, 10);
      if ((slot = given_slot(number)) < 0) break;
      files[slot].dev = fd;
      files[slot].oflags = flags;
      files[slot].ro = (flags & O_ACCMODE) == O_RDONLY;
      files[slot].given = files[slot].apart = -1;
      files[slot].used = 1;
      given_number(number, slot);
      continue;
    }
    if ((end = strchr(name, ':')) == NULL) continue;
    *end = 0;
    fd = strtol(end + 1, &end, 10);
    if (*end != ':' || (sv = service_named(name)) < 0) continue;
    flags = strtol(end + 1, &end, 10);
    if ((slot = given_slot(number)) < 0) break;
    files[slot].service = sv;
    files[slot].fd = fd;
    files[slot].oflags = flags & ~O_NONBLOCK;
    files[slot].nonblock = (flags & O_NONBLOCK) != 0;
    files[slot].ro = (flags & O_ACCMODE) == O_RDONLY;
    files[slot].pipe = *end == 'p';
    files[slot].shared = !files[slot].pipe;
    files[slot].given = files[slot].apart = -1;
    {
      struct stat st;
      char it[24];
      snprintf(it, sizeof it, "\001%d", fd);          /* (its name is not told) */
      file_number(&st, sv, it);
      files[slot].dev_no = st.st_dev;
      files[slot].ino = st.st_ino;
    }
    /* ours as soon as our parent knows our pid: 2 s at most */
    for (tries = 0; tries < 2000; tries++) {
      wire_writer w;
      fs_start(&w, FS_READY);
      wire_put_int(&w, fd);
      if (fs_simple(sv, &w, 1) >= 0 || errno != EACCES) break;
      mynos_sleep(1000);
    }
    files[slot].used = 1;
    if (files[slot].pipe) exit_hook = close_pipes;
    given_number(number, slot);
  }
  free(list);
}

/* ---- descriptors passed in a local socket (socket.c, SCM_RIGHTS) ----
   A file of a service: another descriptor of it, with the same position
   (share, as a fork's), offered with a secret (fs/1's take with -secret:
   it stays the sender's until another names the secret, then it is that
   one's); the record names the service, that descriptor, its flags and
   the secret, and who reads it takes it. A terminal goes by its console's
   name (pts.c), one of /dev's by its number. An AF_UNIX socket: its two
   pipes so, and its state (socket.c, "S ..."; Wine passes a new process's
   to wineserver, mynos-m3mx.14). Another socket, an eventfd: not passed
   (EOPNOTSUPP). */

int __mynos_open_hidden(const char * path, int flags, int mode)
{
  return open_named(path, flags, mode);       /* (no number of the program's) */
}

int __mynos_fd_offer(int fd, char * rec, int size)
{
  char tok[96], path[8], name[64];
  const char * pts, * c;
  int of = __mynos_dup_of(fd), s, slot, n, sv;
  unsigned int secret = 0;
  wire_writer w;
  if (of < 0 || of >= FDS) { errno = EBADF; return -1; }
  if ((pts = __mynos_pts_name(of))) { snprintf(rec, size, "C %s", pts); return 0; }
  if (SOCKET(of)) {
    if (__mynos_sock_ops && __mynos_sock_ops->offer) return __mynos_sock_ops->offer(of, rec, size);
    errno = EOPNOTSUPP;
    return -1;
  }
  if (EVENT(of)) { errno = EOPNOTSUPP; return -1; }
  s = std_of(of);
  slot = file_slot(s);
  if (CLOSED(s, slot)) { errno = EBADF; return -1; }
  if (slot < 0 && s >= 0 && s <= 2) { snprintf(rec, size, "C %s", console_name()); return 0; }
  if (slot < 0) { errno = EOPNOTSUPP; return -1; }
  /* (a directory is its path here, nothing open at a service: passed so.
     As "D" it lost the path, and fchdir to it failed: wineserver passes the
     folders its clients list, mynos-m3mx.17) */
  if (files[slot].dev == DEV_DIR) {
    if (!files[slot].path || snprintf(rec, size, "P %d %s", files[slot].oflags, files[slot].path) >= size) { errno = EOPNOTSUPP; return -1; }
    return 0;
  }
  if (files[slot].dev) { snprintf(rec, size, "D %d %d", files[slot].dev, files[slot].oflags); return 0; }
  if (__mynos_share_fd(s, tok, sizeof tok, path, sizeof path) < 0) return -1;
  if (!tok[0] || !(c = strchr(tok, ':')) || c - tok >= (int)sizeof name) { errno = EOPNOTSUPP; return -1; }
  memcpy(name, tok, c - tok);
  name[c - tok] = 0;
  n = atoi(c + 1);
  if ((sv = service_named(name)) < 0) { errno = EOPNOTSUPP; return -1; }
  while (secret < 2) {
    if (getrandom(&secret, sizeof secret, 0) != sizeof secret) secret = (unsigned)now_ms() ^ ((unsigned)getpid() << 16);
    secret &= 0x3fffffff;
  }
  fs_start(&w, FS_TAKE);
  wire_put_int(&w, n);
  wire_put_int(&w, -(int)secret);
  if (fs_simple(sv, &w, 0) < 0) {
    /* (a service without offers: its descriptor back) */
    int e = errno;
    __mynos_give_fd(tok, -1);
    errno = e == EACCES ? EOPNOTSUPP : e;
    return -1;
  }
  snprintf(rec, size, "F %s %u", tok, secret);
  return 0;
}

/* an offered one closed: sent with nothing after, or not sent */
void __mynos_fd_unoffer(const char * rec)
{
  if (rec[0] == 'S' && rec[1] == ' ') {     /* a socket: its pipes' records, after "|" */
    char part[160];
    const char * p = strchr(rec, '|');
    while (p) {
      const char * q = strchr(++p, '|');
      int k = q ? (int)(q - p) : (int)strlen(p);
      if (k > 0 && k < (int)sizeof part) { memcpy(part, p, k); part[k] = 0; __mynos_fd_unoffer(part); }
      p = q;
    }
    return;
  }
  if (rec[0] == 'F' && rec[1] == ' ') {
    char tok[96];
    const char * sp = strchr(rec + 2, ' ');
    int k = sp ? (int)(sp - rec - 2) : (int)strlen(rec + 2);
    if (k <= 0 || k >= (int)sizeof tok) return;
    memcpy(tok, rec + 2, k);
    tok[k] = 0;
    __mynos_give_fd(tok, -1);
  }
}

static int fd_take(const char * rec, int cloexec, int numbered);

int __mynos_fd_take(const char * rec, int cloexec) { return fd_take(rec, cloexec, 1); }
int __mynos_fd_take_inner(const char * rec) { return fd_take(rec, 0, 0); }

static int fd_take(const char * rec, int cloexec, int numbered)
{
  int slot, fd, flags, sv, num;
  if (rec[0] == 'S' && rec[1] == ' ' && numbered) {
    if (__mynos_sock_ops && __mynos_sock_ops->take) return __mynos_sock_ops->take(rec, cloexec);
    errno = EINVAL;
    return -1;
  }
  if (!numbered && !(rec[0] == 'F' && rec[1] == ' ')) { errno = EINVAL; return -1; }
  if (rec[0] == 'P' && rec[1] == ' ') {     /* a directory: opened again by its path */
    const char * sp = strchr(rec + 2, ' ');
    if (!sp || !sp[1]) { errno = EINVAL; return -1; }
    flags = atoi(rec + 2);
    fd = open(sp + 1, O_RDONLY | O_DIRECTORY | (cloexec ? O_CLOEXEC : 0) | (flags & O_NONBLOCK));
    return fd;
  }
  if (rec[0] == 'C' && rec[1] == ' ') {
    char name[64];
    snprintf(name, sizeof name, "%s", rec + 2);
    return __mynos_console_fd(name, cloexec ? O_CLOEXEC : 0);
  }
  if (rec[0] == 'D' && rec[1] == ' ') {
    int dev = 0;
    flags = 0;
    if (sscanf(rec + 2, "%d %d", &dev, &flags) != 2 || dev <= 0) { errno = EINVAL; return -1; }
    if ((slot = free_slot()) < 0) { errno = EMFILE; return -1; }
    memset(&files[slot], 0, sizeof files[slot]);
    files[slot].dev = dev;
    files[slot].oflags = flags;
    files[slot].ro = (flags & O_ACCMODE) == O_RDONLY;
    files[slot].given = files[slot].apart = -1;
    files[slot].used = 1;
  } else if (rec[0] == 'F' && rec[1] == ' ') {
    char name[64], kind = 0;
    unsigned int secret;
    const char * c = strchr(rec + 2, ':');
    wire_writer w;
    if (!c || c - rec - 2 >= (int)sizeof name) { errno = EINVAL; return -1; }
    memcpy(name, rec + 2, c - rec - 2);
    name[c - rec - 2] = 0;
    if (sscanf(c + 1, "%d:%d%c", &fd, &flags, &kind) < 2) { errno = EINVAL; return -1; }
    if (kind != 'p') kind = 0;
    {
      const char * sp = strchr(c + 1, ' ');
      if (!sp || sscanf(sp + 1, "%u", &secret) != 1) { errno = EINVAL; return -1; }
    }
    if ((sv = service_named(name)) < 0) { errno = EINVAL; return -1; }
    fs_start(&w, FS_TAKE);
    wire_put_int(&w, fd);
    wire_put_int(&w, -(int)secret);
    if (fs_simple(sv, &w, 0) < 0) return -1;
    if ((slot = free_slot()) < 0) { __mynos_give_fd(rec + 2, -1); errno = EMFILE; return -1; }
    memset(&files[slot], 0, sizeof files[slot]);
    files[slot].service = sv;
    files[slot].fd = fd;
    files[slot].oflags = flags & ~O_NONBLOCK;
    files[slot].nonblock = (flags & O_NONBLOCK) != 0;
    files[slot].ro = (flags & O_ACCMODE) == O_RDONLY;
    files[slot].pipe = kind == 'p';
    files[slot].shared = !files[slot].pipe;
    files[slot].given = files[slot].apart = -1;
    {
      struct stat st;
      char it[24];
      snprintf(it, sizeof it, "\001%d", fd);
      file_number(&st, sv, it);
      files[slot].dev_no = st.st_dev;
      files[slot].ino = st.st_ino;
    }
    files[slot].used = 1;
    if (files[slot].pipe) exit_hook = close_pipes;
  } else { errno = EINVAL; return -1; }
  if (!numbered) return FILE_NAME(slot);
  num = __mynos_number(FILE_NAME(slot));
  if (num >= 0) __mynos_cloexec[num] = cloexec != 0;
  return num;
}

/* ---- the program becomes another (execve, exec.c) ----
   Every service knows a descriptor's owner by its pid, which stays: what
   the new program is to have is named to it, nothing is asked of it. A
   position kept here is told to the service first. A file with more
   numbers than one gets a descriptor for each (share), so that closing one
   leaves the others, whoever the new program is. */

static void std_path(struct mynos_exec * x, int n, const char * path)
{
  static const char * const vars[3] = { "MYNOS_STDIN=", "MYNOS_STDOUT=>>", "MYNOS_STDERR=>>" };
  if ((x->std[n] = malloc(strlen(vars[n]) + strlen(path) + 1)))
    strcat(strcpy(x->std[n], vars[n]), path);
}

int __mynos_exec_fds(struct mynos_exec * x)
{
  static const char var[] = "MYNOS_FDS=";
  unsigned char keep[FDS] = { 0 }, named[FDS + 1] = { 0 }, seen[FD_MAX] = { 0 };
  char * p;
  int n, i, k;
  memset(x, 0, sizeof *x);
  redir_init();
  if ((x->fds = malloc(sizeof var + FDS * 80)) == NULL ||
      (x->more = malloc(FDS * sizeof *x->more)) == NULL) { errno = ENOMEM; return -1; }
  p = strcpy(x->fds, var) + strlen(var);
  /* a number, or what has none: a socket's pipes */
#define LIVE(n) (!__mynos_cloexec[n] && __mynos_dup_of(n) < FDS && ((n) < NUMBERS || (file_slot(n) >= 0 && !named[n])))
  /* the sockets some number keeps; theirs are told first (the pipes an
     AF_UNIX one is made of go or stay with it) */
  for (n = 0; n < NUMBERS; n++) {
    named[__mynos_dup_of(n)] = 1;
    if (LIVE(n)) keep[__mynos_dup_of(n)] = 1;
  }
  if (__mynos_sock_ops && __mynos_sock_ops->exec(keep + SOCK_FD_BASE, &x->socks) < 0) return -1;
  for (k = 0; k < FDS; k++) {           /* (the names first: given_slot) */
    int of, slot;
    n = (k + NUMBERS) % FDS;
    if (!LIVE(n)) {
      if (n <= 2) std_path(x, n, "/tmp/.null");
      if (n <= 2) p += sprintf(p, "%d=@-,", n);
      continue;
    }
    of = __mynos_dup_of(n);
    if (SOCKET(of)) {
      p += sprintf(p, "%d=@%d,", n, of);
      if (n <= 2) std_path(x, n, "/tmp/.null");       /* (one from before) */
      continue;
    }
    if (__mynos_pts_name(of)) {         /* its console; other numbers: that one */
      if (n <= 2) x->console = __mynos_pts_name(of);
      else for (i = 0; i <= 2; i++)
        if (LIVE(i) && __mynos_dup_of(i) == of) { p += sprintf(p, "%d=@%d,", n, i); break; }
      continue;
    }
    if (EVENT(of)) {                    /* (in this program's memory) */
      if (n <= 2) { std_path(x, n, "/tmp/.null"); p += sprintf(p, "%d=@-,", n); }
      continue;
    }
    /* (the file a redirected 0, 1 or 2 has: theirs, not the program's) */
    if (n > 2 && (n == redirected[0] || n == redirected[1] || n == redirected[2])) continue;
    of = std_of(of);
    if ((slot = file_slot(of)) < 0) {
      if (of >= 0 && of <= 2 && of != n) p += sprintf(p, "%d=@%d,", n, of);
      continue;
    }
    if (n <= 2 && files[slot].path) std_path(x, n, files[slot].path);
    if (files[slot].dev == DEV_DIR) continue;     /* (not given to another program) */
    if (files[slot].dev) {
      if (n > 2 || !files[slot].path) p += sprintf(p, "%d=@%d.%d.d,", n, files[slot].dev, files[slot].oflags);
      continue;
    }
    pthread_mutex_lock(FILE_LOCK(slot));
    if (files[slot].track) sync_pos(slot);
    pthread_mutex_unlock(FILE_LOCK(slot));
    i = files[slot].fd;
    if (seen[slot]) {
      int another = fs_share(slot, i, 0);
      if (another >= 0) {
        x->more[x->nmore].service = files[slot].service;
        x->more[x->nmore++].fd = i = another;
      }
    }
    seen[slot] = 1;
    p += sprintf(p, "%d=%s:%d:%d%s,", n, fservices[files[slot].service].name, i,
                 files[slot].oflags | (files[slot].nonblock ? O_NONBLOCK : 0), files[slot].pipe ? "p" : "");
  }
  if (p[-1] == ',') p[-1] = 0;
  else { free(x->fds); x->fds = NULL; }
  return 0;
}

static void fs_close(int s, int fd)
{
  wire_writer w;
  fs_start(&w, FS_CLOSE);
  wire_put_int(&w, fd);
  fs_simple(s, &w, 0);
}

/* no: the program goes on */
void __mynos_exec_undo(struct mynos_exec * x)
{
  int i;
  for (i = 0; i < x->nmore; i++) fs_close(x->more[i].service, x->more[i].fd);
  for (i = 0; i < 3; i++) free(x->std[i]);
  free(x->fds);
  free(x->socks);
  free(x->more);
}

/* yes, and nothing can go wrong any more: closed, what is not to be the new
   program's */
void __mynos_exec_close(void)
{
  int n;
  for (n = 0; n < FDS; n++) {
    int of;
    if (!__mynos_cloexec[n] || __mynos_dup_of(n) == FDS) continue;
    of = std_of(__mynos_dup_of(n));
    if (SOCKET(of) || file_slot(of) >= 0) close(n);
    __mynos_cloexec[n] = 0;
  }
  for (n = 0; n < FILES_TOP; n++)
    if (files[n].used && !files[n].dev && files[n].apart >= 0)
      fs_close(files[n].service, files[n].apart);
}

const char * __mynos_fd_path(int fd)
{
  int slot = file_slot(std_fd(fd));
  return slot < 0 ? NULL : files[slot].path;
}

#define CHILDREN 256
static int * children;                  /* the parent's, before the fork */
static int nchildren;

/* our children that live, at most CHILDREN: how many */
static int list_children(int * pids)
{
  int max = 1000, me = getpid(), n, i, k = 0;
  mynos_process_t * ps = malloc(max * sizeof *ps);
  if (ps == NULL) return 0;
  n = mynos_processes(ps, max);
  for (i = 0; i < n && k < CHILDREN; i++) if (ps[i].ppid == me) pids[k++] = ps[i].pid;
  free(ps);
  return k;
}

/* the child just made, or -1: the fork failed, or it has ended already */
static int new_child(void)
{
  int now[CHILDREN], n = list_children(now), i, j;
  for (i = 0; i < n; i++) {
    for (j = 0; j < nchildren && children[j] != now[i]; j++) ;
    if (j == nchildren) return now[i];
  }
  return -1;
}

static void before_fork(void)
{
  int i, e = errno;
  if (children || (children = malloc(CHILDREN * sizeof *children))) nchildren = list_children(children);
  if (__mynos_sock_ops) __mynos_sock_ops->fork(FORK_BEFORE, 0);
  for (i = 0; i < FILES_TOP; i++) {
    if (!files[i].used || files[i].dev) continue;
    pthread_mutex_lock(FILE_LOCK(i));
    /* the service told where we are, then the position is its own */
    files[i].given = files[i].track && sync_pos(i) < 0 ? -1
      : fs_share(i, files[i].fd, 0);
    if (files[i].given >= 0 && !files[i].pipe) {
      files[i].shared = 1;
      files[i].track = 0;
    }
    pthread_mutex_unlock(FILE_LOCK(i));
  }
  errno = e;
}

/* whether the child has taken the descriptor made for it from slot */
static int taken(int slot)
{
  wire_writer w;
  fs_start(&w, FS_READY);
  wire_put_int(&w, files[slot].given);
  return fs_simple(files[slot].service, &w, 1) < 0;      /* (not ours: denied) */
}

static void parent_forked(void)
{
  int i, last = -1, e = errno, pid, tries;
  pid = children ? new_child() : -1;
  if (pid > 0) mappings_told(pid);
  for (i = 0; i < FILES_TOP; i++) if (files[i].used && files[i].given >= 0) last = i;
  if (last < 0 && !__mynos_sock_ops) { errno = e; return; }
  /* the child takes them in order, the files then the sockets: 10 s at
     most, on a machine that has much else to do */
  for (tries = 0; pid >= 0 && tries < 10000; tries++) {
    int info;
    if ((last < 0 || taken(last)) &&
        (!__mynos_sock_ops || __mynos_sock_ops->fork(FORK_TAKEN, pid))) break;
    info = mynos_processInfo(pid);
    if (info < 0 || !(info & MYNOS_PROC_ALIVE)) { pid = -1; break; }
    mynos_sleep(1000);
  }
  for (i = 0; i < FILES_TOP; i++) {
    if (!files[i].used || files[i].given < 0) continue;
    if (pid < 0) {                      /* what no child took, closed */
      wire_writer w;
      fs_start(&w, FS_CLOSE);
      wire_put_int(&w, files[i].given);
      fs_simple(files[i].service, &w, 0);
    } else files[i].temporary = 0;            /* (the child may map it yet) */
    files[i].given = -1;
  }
  errno = e;
}

static void child_forked(void)
{
  static const pthread_mutex_t fresh = PTHREAD_MUTEX_INITIALIZER;
  int i, e = errno;
  /* (locks another thread of the parent held: nobody here gives them back) */
  blocks_lock = dups_lock = mtab_lock = fresh;
  for (i = 0; i < FILES_TOP; i++) rw_lock[i] = fresh;
  mappings_forked();
  for (i = 0; i < FILES_TOP; i++) {
    if (!files[i].used || files[i].dev) continue;
    files[i].temporary = 0;                   /* (two have it: tmpfs takes its name away) */
    files[i].apart = -1;                      /* the parent's */
    files[i].lent = files[i].routed = files[i].astray = 0;       /* (so is that) */
    if (files[i].given >= 0) {
      if (fs_take(i, files[i].given) >= 0) files[i].fd = files[i].given;
      files[i].given = -1;
    } else if (files[i].path) {
      char name[FS_NAMEMAX];
      wire_writer w;
      long long fd;
      int s, ro;
      if ((s = resolve_ro(files[i].path, name, &ro)) < 0) continue;
      fs_start(&w, FS_OPEN);
      wire_put_cstring(&w, name);
      wire_put_int(&w, ((files[i].oflags & O_ACCMODE) != O_RDONLY ? FS_O_WRITE : 0) |
                       ((files[i].oflags & O_ACCMODE) == O_WRONLY && !strchr(fservices[s].name, '/') ? FS_O_NOREAD : 0) |
                       (files[i].oflags & O_APPEND ? FS_O_APPEND : 0) |
                       (strchr(fservices[s].name, '/') ? 0 : FS_O_MAPPED));
      if ((fd = fs_simple(s, &w, 1)) < 0) continue;
      files[i].service = s;
      files[i].fd = (int)fd;
    }
    if (files[i].track) files[i].spos = -1;   /* told the position before it is used */
  }
  if (__mynos_sock_ops) __mynos_sock_ops->fork(FORK_CHILD, 0);
  errno = e;
}

void __mynos_fork_ready(void)
{
  static int done;
  if (!__atomic_exchange_n(&done, 1, __ATOMIC_RELAXED))
    pthread_atfork(before_fork, parent_forked, child_forked);
}

int close(int fd)
{
  if (fd < 0) { errno = EBADF; return -1; }
  if (fd < FDS) __mynos_cloexec[fd] = 0;
  if (__mynos_on_close) __mynos_on_close(fd);
  if ((fd = dup_close(fd)) < 0) return 0;     /* others stand for it */
  return close_opened(fd);
}

/* what a number opened, closed: no number stands for it */
static int close_opened(int fd)
{
  int slot;

  if (fd >= 0 && fd <= 2 && std_of(fd) != fd) {
    int f = redirected[fd];
    redirected[fd] = -1;
    return f > 2 ? close(f) : 0;
  }
  if (SOCKET(fd)) return __mynos_sock_ops->close(fd);
  if (EVENT(fd)) return __mynos_event_ops->close(fd);
  slot = file_slot(fd);

  if (CLOSED(fd, slot)) { errno = EBADF; return -1; }
  if (slot < 0) return result(sys3(NR_close, fd, 0, 0));
  __atomic_store_n(&slot_taken[slot], 1, __ATOMIC_RELEASE);     /* (one that was given) */
  if (files[slot].apart >= 0) {
    wire_writer w;
    fs_start(&w, FS_CLOSE);
    wire_put_int(&w, files[slot].apart);
    fs_simple(files[slot].service, &w, 0);
    files[slot].apart = -1;
  }
  if (files[slot].dev) {
    free(files[slot].path);
    memset(&files[slot], 0, sizeof files[slot]);
    slot_free(slot);
    return 0;
  }
  if (files[slot].lent) give_back(slot);
  if (files[slot].temporary && files[slot].path) unlink(files[slot].path);
  files[slot].temporary = 0;
  files[slot].used = 0;
  free(files[slot].path);
  files[slot].path = NULL;
  if (files[slot].ro && blocks_ready) {
    pthread_mutex_lock(&blocks_lock);
    forget_blocks(slot);
    pthread_mutex_unlock(&blocks_lock);
  }
  {
    wire_writer w;
    int r;
    fs_start(&w, FS_CLOSE);
    wire_put_int(&w, files[slot].fd);
    r = fs_simple(files[slot].service, &w, 0) < 0 ? -1 : 0;
    slot_free(slot);
    return r;
  }
}

static ssize_t fs_read_direct(int slot, int fd, char * buf, size_t count);
static ssize_t fs_write_direct(int slot, int fd, const char * buf, size_t count);
static ssize_t by_pager(int slot, int fd, char * buf, size_t count, int writing);
static int by_pager_first(int slot, int fd, char * buf, size_t count, int writing, ssize_t * n);
static int cut_by_pager(int slot, long long size);
static ssize_t tracked_read(int slot, char * buf, size_t count);

/* one Read request: up to FS_IOMAX bytes */
static ssize_t fs_read_from(int slot, int fd, char * buf, size_t count)
{
  ssize_t n;
  int tries = 0;
  if (by_pager_first(slot, fd, buf, count, 0, &n)) return n;
  while ((n = fs_read_direct(slot, fd, buf, count)) < 0 && errno == ESTALE)
    if ((n = by_pager(slot, fd, buf, count, 0)) >= 0 || errno != EAGAIN || ++tries == 100) break;
  return n;
}

static ssize_t fs_read_direct(int slot, int fd, char * buf, size_t count)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  const char * data;
  unsigned int n;

  fs_start(&w, FS_READ);
  wire_put_int(&w, fd);
  wire_put_int(&w, count > FS_IOMAX ? FS_IOMAX : count);
  if (fs_request(files[slot].service, &w, &r, &msg) < 0) return -1;
  data = wire_get_string(&r, &n);
  if (r.error) { mynos_freeMsg(&msg); errno = EIO; return -1; }
  if (n > count) n = count;
  memcpy(buf, data, n);
  mynos_freeMsg(&msg);
  return n;
}

static ssize_t fs_read(int slot, char * buf, size_t count)
{
  return fs_read_from(slot, files[slot].fd, buf, count);
}

/* a pipe's read, which a signal sent to the thread cuts short, as Linux's
   (mynos-m3mx.13): the request given up (tmpfs keeps the bytes), the
   handler run as the call ends; then read again with SA_RESTART, or if no
   handler ran (the signal blocked, or one of the process's), else EINTR */
static ssize_t pipe_read(int slot, char * buf, size_t count)
{
  for (;;) {
    ssize_t n;
    int e;
    __mynos_restart = 1;
    /* (counted here, so that the handler runs below, the request's buffers
       freed: one that jumps out leaves nothing. The window first: a signal
       held from the count on is told to the kernel, inside.h) */
    __mynos_intr_window = 1;
    __mynos_inside_begin();
    __mynos_intr_next = __mynos_inside;
    n = fs_read(slot, buf, count);
    __mynos_intr_next = 0;
    __mynos_intr_window = 0;
    e = errno;
    __mynos_inside_end();
    errno = e;
    if (n >= 0 || errno != EINTR || !__mynos_restart) return n;
  }
}

/* the service told the position we have, if it has another */
static int sync_pos(int slot)
{
  wire_writer w;
  long long r;
  if (files[slot].spos == files[slot].pos && !files[slot].astray) return 0;
  fs_start(&w, FS_SEEK);
  wire_put_int(&w, files[slot].fd);
  wire_put_int(&w, files[slot].pos);
  wire_put_int(&w, SEEK_SET);
  if ((r = fs_simple(files[slot].service, &w, 1)) < 0) return -1;
  files[slot].spos = r;
  files[slot].astray = 0;
  return 0;
}

/* before a read or a write at our position: the service told it, or, for a
   file that is mapped, nobody (the pager is told with the request) */
static int here(int slot)
{
  if (!files[slot].routed) return sync_pos(slot);
  files[slot].spos = files[slot].pos;
  files[slot].astray = 1;
  return 0;
}

/* block idx of a read-only file: kept, or read (NULL: an error) */
static struct block * file_block(int slot, long long idx)
{
  int b, victim = -1;
  ssize_t n;
  if (!blocks_ready) {
    for (b = 0; b < BLOCKS; b++) blocks[b].slot = -1;
    blocks_ready = 1;
  }
  for (b = 0; b < BLOCKS; b++)
    if (blocks[b].slot == slot && blocks[b].idx == idx) {
      blocks[b].used = ++block_clock;
      return &blocks[b];
    }
  for (b = 0; b < BLOCKS; b++) {        /* a free one, else the oldest */
    if (blocks[b].slot < 0) { victim = b; break; }
    if (victim < 0 || blocks[b].used < blocks[victim].used) victim = b;
  }
  if (!blocks[victim].data && !(blocks[victim].data = malloc(FS_IOMAX))) return NULL;
  blocks[victim].slot = -1;
  files[slot].pos = idx * FS_IOMAX;     /* (the caller's put back after) */
  if (here(slot) < 0) return NULL;
  if ((n = fs_read(slot, blocks[victim].data, FS_IOMAX)) < 0) return NULL;
  files[slot].spos += n;
  blocks[victim].slot = slot;
  blocks[victim].idx = idx;
  blocks[victim].len = n;
  blocks[victim].used = ++block_clock;
  return &blocks[victim];
}

static int file_identity(int slot, long long id[2]);

/* the blocks kept of a file somebody has written since: forgotten. (The
   version is asked before a block is read: one written in between is
   forgotten at the next look, never taken for new) */
static void blocks_checked(int slot)
{
  long long id[2];
  if (is_memrofs(files[slot].service)) return;
  /* (mapped by who shares it: written there without the service's knowing) */
  int said = file_identity(slot, id) == 0, elsewhere = !said && errno == ESTALE;
  if (!said) id[1] = -1;
  if (elsewhere) files[slot].routed = 1;
  if (files[slot].asked && (elsewhere || id[1] != files[slot].version)) forget_blocks(slot);
  files[slot].version = id[1];
  files[slot].asked = 1;
}

static int kept(int slot, long long idx)
{
  int b;
  for (b = 0; blocks_ready && b < BLOCKS; b++) if (blocks[b].slot == slot && blocks[b].idx == idx) return 1;
  return 0;
}

/* a read-only file's read: through its blocks */
static ssize_t blocks_read(int slot, char * buf, size_t count)
{
  size_t done = 0;
  int checked = 0;
  if (files[slot].routed) return tracked_read(slot, buf, count);      /* nothing kept */
  while (done < count) {
    long long pos = files[slot].pos, idx = pos / FS_IOMAX;
    int off = (int)(pos - idx * FS_IOMAX), n;
    struct block * k;
    if (!checked && (!files[slot].asked || kept(slot, idx))) { blocks_checked(slot); checked = 1; }
    k = file_block(slot, idx);
    files[slot].pos = pos;
    if (!k) return done ? (ssize_t)done : -1;
    if (off >= k->len) break;           /* the end of the file */
    n = k->len - off < (int)(count - done) ? k->len - off : (int)(count - done);
    memcpy(buf + done, k->data + off, n);
    files[slot].pos += n;
    done += n;
  }
  return done;
}

/* a read at our position, of a file open for writing: the service's */
static ssize_t tracked_read(int slot, char * buf, size_t count)
{
  size_t done = 0;
  if (here(slot) < 0) return -1;
  while (done < count) {
    ssize_t n = fs_read(slot, buf + done, count - done);
    if (n < 0) return done ? (ssize_t)done : -1;
    if (n == 0) break;
    files[slot].spos += n;
    files[slot].pos += n;
    done += n;
  }
  return done;
}

static ssize_t read_of(int fd, void * buf, size_t count);
int __mynos_pager_backed(const void * p, size_t n);   /* (below) */
static ssize_t write_of(int fd, const void * buf, size_t count, int std);

ssize_t read(int fd, void * buf, size_t count)
{
  int of = __mynos_dup_of(fd);
  return went(of, read_of(std_of(of), buf, count), count, POLLIN);
}

ssize_t write(int fd, const void * buf, size_t count)
{
  int of = __mynos_dup_of(fd);
  return went(of, write_of(std_of(of), buf, count, fd >= 0 && fd <= 2), count, POLLOUT);
}

/* fd: what a number opened, a redirection's file for 0-2 */
static ssize_t read_of(int fd, void * buf, size_t count)
{
  size_t done = 0;
  int slot;

  if (SOCKET(fd)) return __mynos_sock_ops->read(fd, buf, count);
  if (EVENT(fd)) return __mynos_event_ops->read(fd, buf, count);
  if (fd == 0 && service_port(console_name(), &console_cache) >= 0) {
    if (count && console_nonblock && !__mynos_console_ready(console_cache.port)) { errno = EAGAIN; return -1; }
    return console_read(console_cache.port, buf, count);
  }
  slot = file_slot(fd);
  if (CLOSED(fd, slot)) { errno = EBADF; return -1; }
  /* a terminal of its own (MYNOS_CONSOLE) that is gone: the end of the
     input, as a hang-up in Unix. The kernel's would be the system
     console's keyboard: a shell left in a closed xterm (twm's Exit) read
     it beside the console's own */
  if (slot < 0 && fd == 0 && console_owns_output()) return 0;
  if (slot < 0) return result(sys3(NR_read, fd, (long)buf, count));
  if ((files[slot].oflags & O_ACCMODE) == O_WRONLY) { errno = EBADF; return -1; }
  if (files[slot].dev) return device_read(slot, buf, count);

  if (files[slot].track && files[slot].ro) {
    ssize_t r;
    pthread_mutex_lock(&blocks_lock);
    r = blocks_read(slot, buf, count);
    pthread_mutex_unlock(&blocks_lock);
    return r;
  }
  if (files[slot].track) {
    ssize_t r;
    pthread_mutex_lock(&rw_lock[slot]);
    r = tracked_read(slot, buf, count);
    pthread_mutex_unlock(&rw_lock[slot]);
    return r;
  }
  if (files[slot].pipe) {                               /* what there is */
    if (count && files[slot].nonblock && !pipe_ready(slot)) { errno = EAGAIN; return -1; }
    return count ? pipe_read(slot, buf, count) : 0;
  }
  /* like a Linux regular file: all that was asked, unless the file ends */
  while (done < count) {
    ssize_t n = fs_read(slot, (char *)buf + done, count - done);
    if (n < 0) return done ? (ssize_t)done : -1;
    if (n == 0) break;
    done += n;
  }
  return done;
}

/* one Write request: the data in the request */
static ssize_t fs_write_to(int slot, int fd, const char * buf, size_t count)
{
  ssize_t n;
  int tries = 0;
  if (by_pager_first(slot, fd, (char *)buf, count, 1, &n)) return n;
  while ((n = fs_write_direct(slot, fd, buf, count)) < 0 && errno == ESTALE)
    if ((n = by_pager(slot, fd, (char *)buf, count, 1)) >= 0 || errno != EAGAIN || ++tries == 100) break;
  return n;
}

static ssize_t fs_write_direct(int slot, int fd, const char * buf, size_t count)
{
  wire_writer w;
  fs_start(&w, FS_WRITE);
  wire_put_int(&w, fd);
  wire_put_string(&w, buf, count > FS_IOMAX ? FS_IOMAX : count);
  return fs_simple(files[slot].service, &w, 1);
}

static ssize_t fs_write(int slot, const char * buf, size_t count)
{
  return fs_write_to(slot, files[slot].fd, buf, count);
}

static long long fs_seek(int slot, int fd, long long off, int whence)
{
  wire_writer w;
  fs_start(&w, FS_SEEK);
  wire_put_int(&w, fd);
  wire_put_int(&w, off);
  wire_put_int(&w, whence);
  return fs_simple(files[slot].service, &w, 1);
}

/* a shared file's descriptor with a position of its own (the file's lock
   held) */
static int apart(int slot)
{
  if (files[slot].apart < 0) files[slot].apart = fs_share(slot, files[slot].fd, 1);
  return files[slot].apart;
}

/* count bytes at the file's position; std: it stands for fd 0-2 */
static ssize_t file_write(int slot, const char * buf, size_t count, int std)
{
  size_t done = 0;
  if (files[slot].track && here(slot) < 0) return -1;
  while (done < count) {
    ssize_t n;
    if (files[slot].pipe && files[slot].nonblock && !pipe_ready(slot)) { errno = EAGAIN; break; }
    n = fs_write(slot, buf + done, count - done);
    /* its output goes to a pipe nobody reads (yes | head -1): the program
       ends, as SIGPIPE ends it elsewhere */
    if (n < 0 && errno == EPIPE && std) _exit(128 + 13);
    if (n < 0) break;
    if (n == 0) break;
    if (files[slot].track) files[slot].spos += n;
    done += n;
  }
  if (files[slot].track) files[slot].pos = files[slot].spos;
  if (done == 0 && count) return -1;
  return done;
}

static ssize_t write_of(int fd, const void * buf, size_t count, int std)
{
  int slot;

  if (SOCKET(fd)) return __mynos_sock_ops->write(fd, buf, count);
  if (EVENT(fd)) return __mynos_event_ops->write(fd, buf, count);
  slot = file_slot(fd);

  /* (0 too: a terminal is read and written by each, and /dev/tty is 0's:
     Emacs writes there. It went to the kernel, the text screen: under X,
     behind it) */
  if (slot < 0 && fd >= 0 && fd <= 2 && console_owns_output() &&
      service_port(console_name(), &console_cache) >= 0)
    return console_write(console_cache.port, buf, count);
  /* a service's output, to logd (its fds 1 and 2 not redirected); logd
     not there: the screen, as before */
  if (slot < 0 && (fd == 1 || fd == 2) && std && svcout[0] &&
      service_port(svcout, &svcout_cache) >= 0) {
    ssize_t n = console_write(svcout_cache.port, buf, count);
    if (n >= 0) return n;
  }
  /* (3 to 19 are nobody's: the kernel would put it on the screen) */
  if (CLOSED(fd, slot) || (slot < 0 && fd > 2)) { errno = EBADF; return -1; }
  /* (its terminal gone, as above: EIO, not the system console's screen) */
  if (slot < 0 && console_owns_output() && !(std && svcout[0])) { errno = EIO; return -1; }
  if (slot < 0) {
    /* (the kernel's screen: it refuses a buffer of pages pagerd has not
       brought yet, and does not wait for them in a call: read here, where a
       fault brings them, and again: mynos_send's, ipc.c) */
    long r = sys3(NR_write, fd, (long)buf, count);
    if (r == -EFAULT && count && __mynos_pager_backed(buf, count)) {
      volatile const char * p = buf, * end = (const char *)buf + count;
      unsigned long page;
      for (page = (unsigned long)p & ~4095UL; page < (unsigned long)end; page += 4096)
        (void)*(page < (unsigned long)p ? p : (volatile const char *)page);
      r = sys3(NR_write, fd, (long)buf, count);
    }
    return result(r);
  }
  if (files[slot].ro) { errno = EBADF; return -1; }
  if (files[slot].dev == DEV_FULL && count) { errno = ENOSPC; return -1; }
  if (files[slot].dev) return count;
  if (files[slot].track) {
    ssize_t r;
    pthread_mutex_lock(FILE_LOCK(slot));
    r = file_write(slot, buf, count, std);
    pthread_mutex_unlock(FILE_LOCK(slot));
    return r;
  }
  return file_write(slot, buf, count, std);
}

/* ---- at a place of the file, its position unmoved: threads may read and
   write one file at once ---- */

static ssize_t shared_at(int slot, char * buf, size_t count, off_t off, int writing)
{
  size_t done = 0;
  int fd, bad;
  pthread_mutex_lock(&rw_lock[slot]);
  bad = (fd = apart(slot)) < 0 || fs_seek(slot, fd, off, SEEK_SET) < 0;
  while (!bad && done < count) {
    ssize_t n = writing ? fs_write_to(slot, fd, buf + done, count - done)
                        : fs_read_from(slot, fd, buf + done, count - done);
    if (n <= 0) { bad = n < 0; break; }
    done += n;
  }
  pthread_mutex_unlock(&rw_lock[slot]);
  return bad && !done ? -1 : (ssize_t)done;
}

/* one buffer at off: count, less at the file's end, or -1 */
static ssize_t file_at(int fd, char * buf, size_t count, off_t off, int writing)
{
  int slot = file_slot(fd = std_fd(fd));
  long long pos;
  ssize_t r;
  if (slot < 0) { errno = SOCKET(fd) || EVENT(fd) || (fd >= 0 && fd <= 2) ? ESPIPE : EBADF; return -1; }
  if (off < 0) { errno = EINVAL; return -1; }
  if (files[slot].pipe) { errno = ESPIPE; return -1; }
  if (files[slot].dev) return writing ? write(fd, buf, count) : device_read(slot, buf, count);
  if (writing ? files[slot].ro : (files[slot].oflags & O_ACCMODE) == O_WRONLY) { errno = EBADF; return -1; }
  if (files[slot].shared && !(files[slot].oflags & O_APPEND))
    return shared_at(slot, buf, count, off, writing);
  if (!files[slot].track) {               /* appending: its position is the service's */
    if (writing) return file_write(slot, buf, count, 0);      /* (at the end, as Linux) */
    errno = EINVAL;
    return -1;
  }
  pthread_mutex_lock(FILE_LOCK(slot));
  pos = files[slot].pos;
  files[slot].pos = off;
  r = writing ? file_write(slot, buf, count, 0)
    : files[slot].ro ? blocks_read(slot, buf, count) : tracked_read(slot, buf, count);
  files[slot].pos = pos;
  pthread_mutex_unlock(FILE_LOCK(slot));
  return r;
}

ssize_t pread(int fd, void * buf, size_t count, off_t off)
{
  return file_at(fd, buf, count, off, 0);
}

ssize_t pwrite(int fd, const void * buf, size_t count, off_t off)
{
  return file_at(fd, (char *)buf, count, off, 1);
}

/* readv: a buffer after the other, while each comes full. The next is read
   only from a file: from the console, a socket or a pipe it could wait,
   with something already read */
ssize_t readv(int fd, const struct iovec * v, int n)
{
  size_t done = 0;
  int i, slot = file_slot(std_fd(fd));
  if (n < 0 || n > 1024) { errno = EINVAL; return -1; }
  for (i = 0; i < n; i++) {
    ssize_t r;
    if (v[i].iov_len == 0) continue;
    r = read(fd, v[i].iov_base, v[i].iov_len);
    if (r < 0) return done ? (ssize_t)done : -1;
    done += r;
    if ((size_t)r < v[i].iov_len || slot < 0 || files[slot].pipe) break;
  }
  return done;
}

/* writev: up to PIPE_BUF bytes in all, the pieces gathered and sent as one
   write, which a pipe takes whole (POSIX: no other writer's bytes among
   them); one request, not one a piece (musl's stdio writes its buffer and
   the new bytes with one writev). More than that, a write a piece */
ssize_t writev(int fd, const struct iovec * v, int n)
{
  size_t done = 0, all = 0;
  int i, some = 0;
  if (n < 0 || n > 1024) { errno = EINVAL; return -1; }
  for (i = 0; i < n && all <= PIPE_BUF; i++)
    if (v[i].iov_len) { all += v[i].iov_len > PIPE_BUF ? PIPE_BUF + 1 : v[i].iov_len; some++; }
  if (some > 1 && all <= PIPE_BUF) {
    char b[PIPE_BUF];
    for (i = 0; i < n; i++) { memcpy(b + done, v[i].iov_base, v[i].iov_len); done += v[i].iov_len; }
    return write(fd, b, done);
  }
  for (i = 0; i < n; i++) {
    ssize_t r;
    if (v[i].iov_len == 0) continue;
    r = write(fd, v[i].iov_base, v[i].iov_len);
    if (r < 0) return done ? (ssize_t)done : -1;
    done += r;
    if ((size_t)r < v[i].iov_len) break;
  }
  return done;
}

static ssize_t vector_at(int fd, const struct iovec * v, int n, off_t off, int writing)
{
  size_t done = 0;
  int i;
  if (n < 0 || n > 1024) { errno = EINVAL; return -1; }
  for (i = 0; i < n; i++) {
    ssize_t r;
    if (v[i].iov_len == 0) continue;
    r = file_at(fd, v[i].iov_base, v[i].iov_len, off + done, writing);
    if (r < 0) return done ? (ssize_t)done : -1;
    done += r;
    if ((size_t)r < v[i].iov_len) break;
  }
  return done;
}

ssize_t preadv(int fd, const struct iovec * v, int n, off_t off)
{
  return vector_at(fd, v, n, off, 0);
}

ssize_t pwritev(int fd, const struct iovec * v, int n, off_t off)
{
  return vector_at(fd, v, n, off, 1);
}

/* fsync, fdatasync: what was written, on the disk. The data are there
   already (fatfs writes them at once); the FAT and the file's entry go
   before fatfs answers any request but a read, a write or a seek: its
   root listed, as its own ticker does. As "/", not "" as opendir: so the
   service answers "io" while something is owed to the disk (sectors.mli) */
int fsync(int fd)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  char name[FS_NAMEMAX];
  int s, slot = file_slot(fd = std_fd(fd));
  if (slot < 0) { errno = fd >= 0 && fd <= 2 ? EINVAL : EBADF; return -1; }
  if (files[slot].dev == DEV_DIR) { if ((s = resolve(files[slot].path, name)) < 0) return -1; }
  else if (files[slot].ro || files[slot].pipe || files[slot].dev) return 0;
  else s = files[slot].service;
  fs_start(&w, FS_LIST);
  wire_put_cstring(&w, "/");
  if (fs_request(s, &w, &r, &msg) < 0) {
    if (errno != ENOENT) return -1;
    /* (a tmpfs of before 2026-12-24, another machine's: "" only) */
    fs_start(&w, FS_LIST);
    wire_put_cstring(&w, "");
    if (fs_request(s, &w, &r, &msg) < 0) return -1;
  }
  mynos_freeMsg(&msg);
  return 0;
}

int fdatasync(int fd)
{
  return fsync(fd);
}

/* a file's size, its position here unmoved (another thread may read it) */
static long long file_size(int slot)
{
  long long end;
  int fd;
  pthread_mutex_lock(FILE_LOCK(slot));
  fd = files[slot].shared ? apart(slot) : files[slot].fd;
  end = fd < 0 ? -1 : fs_seek(slot, fd, 0, SEEK_END);
  if (end >= 0 && files[slot].track) { files[slot].spos = end; files[slot].astray = 0; }
  pthread_mutex_unlock(FILE_LOCK(slot));
  return end;
}

/* ftruncate: a file made longer (its last byte written: the service fills
   what is before it with zeros) or cut (fs/1's truncate) */
int ftruncate(int fd, off_t size)
{
  int slot = file_slot(std_fd(fd));
  long long end;
  if (slot < 0) { errno = EBADF; return -1; }
  /* (one opened to append too: its position is the service's) */
  if (size < 0 || files[slot].ro || files[slot].pipe || files[slot].dev) { errno = EINVAL; return -1; }
  if ((end = file_size(slot)) < 0) return -1;
  if (end == size) return 0;
  if (end > size) {
    wire_writer w;
    long long r;
    pthread_mutex_lock(FILE_LOCK(slot));
    fs_start(&w, FS_TRUNCATE);
    wire_put_int(&w, files[slot].fd);
    wire_put_int(&w, size);
    r = fs_simple(files[slot].service, &w, 0);
    if (r < 0 && errno == ESTALE) r = cut_by_pager(slot, size);
    pthread_mutex_unlock(FILE_LOCK(slot));
    return r < 0 ? -1 : 0;
  }
  if (files[slot].oflags & O_APPEND) {      /* (what is written goes at its end) */
    static const char zeros[4096];
    while (end < size) {
      ssize_t n = write(fd, zeros, size - end > (long long)sizeof zeros ? sizeof zeros : (size_t)(size - end));
      if (n <= 0) return -1;
      end += n;
    }
    return 0;
  }
  return pwrite(fd, "", 1, size - 1) == 1 ? 0 : -1;
}

off_t lseek(int fd, off_t offset, int whence)
{
  wire_writer w;
  int slot;

  fd = std_fd(fd);
  if (SOCKET(fd) || EVENT(fd)) { errno = ESPIPE; return -1; }
  slot = file_slot(fd);

  if (CLOSED(fd, slot)) { errno = EBADF; return -1; }
  if (slot < 0) return result(sys3(NR_lseek, fd, (long)offset, whence));
  if (files[slot].pipe) { errno = ESPIPE; return -1; }
  if (files[slot].dev) return 0;
  if (files[slot].track && (whence == SEEK_SET || whence == SEEK_CUR)) {
    long long p;
    pthread_mutex_lock(FILE_LOCK(slot));
    p = whence == SEEK_SET ? offset : files[slot].pos + offset;
    if (p >= 0) files[slot].pos = p;    /* the service told before a read or a write */
    pthread_mutex_unlock(FILE_LOCK(slot));
    if (p < 0) { errno = EINVAL; return -1; }
    return p;
  }
  if (whence != SEEK_SET && whence != SEEK_CUR && whence != SEEK_END) {
    errno = EINVAL;                       /* (no SEEK_DATA, SEEK_HOLE) */
    return -1;
  }
  if (files[slot].track) pthread_mutex_lock(FILE_LOCK(slot));
  fs_start(&w, FS_SEEK);
  wire_put_int(&w, files[slot].fd);
  wire_put_int(&w, offset);
  wire_put_int(&w, whence);
  {
    long long r = fs_simple(files[slot].service, &w, 1);
    if (r >= 0 && files[slot].track) { files[slot].pos = files[slot].spos = r; files[slot].astray = 0; }
    if (files[slot].track) pthread_mutex_unlock(FILE_LOCK(slot));
    return r;
  }
}

int unlink(const char * path)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  return name_call(path, FS_REMOVE);
}

/* two names of one service (rename, link) */
static int two_names(int type, const char * from, const char * to)
{
  char name[FS_NAMEMAX], newname[FS_NAMEMAX];
  wire_writer w;
  int s, s2, ro, ro2;

  if ((s = resolve_ro(from, name, &ro)) < 0 || (s2 = resolve_ro(to, newname, &ro2)) < 0)
    return -1;
  if (s != s2) { errno = EXDEV; return -1; }
  if (service(s) < 0) { errno = ENOENT; return -1; }
  if (ro || ro2) { errno = EROFS; return -1; }
  if (!name[0] || !newname[0]) { errno = EBUSY; return -1; }
  fs_start(&w, type);
  wire_put_cstring(&w, name);
  wire_put_cstring(&w, newname);
  return fs_simple(s, &w, 0) < 0 ? -1 : 0;
}

struct statting { struct stat * st; int follow; char at[CWD_MAX + 1]; };
static int stat_here(const char * path, void * arg);

/* a path without links on its way (the last name may be one, or not be) */
static void settled(const char * path, struct statting * a)
{
  struct stat st;
  a->st = &st;
  a->follow = 0;
  a->at[0] = 0;
  followed(path, stat_here, a);
}

static int two_followed(int type, const char * from, const char * to)
{
  struct statting a, b;
  int r = two_names(type, from, to);
  if (r >= 0 || (errno != ELNRNG && errno != EXDEV)) return r;
  settled(from, &a);                    /* (which of the two, and where: both) */
  settled(to, &b);
  if (!a.at[0] || !b.at[0]) return -1;
  r = two_names(type, a.at, b.at);
  if (r < 0 && errno == ELNRNG) errno = ELOOP;
  return r;
}

int rename(const char * from, const char * to)
{
  if (!from || !to) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  return two_followed(FS_RENAME, from, to);
}

int link(const char * from, const char * to)
{
  if (!from || !to) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  int r = two_followed(FS_LINK_, from, to);
  if (r < 0 && errno == EINVAL) errno = EPERM;      /* (a service without) */
  return r;
}

static int symlink_here(const char * path, void * text)
{
  char name[FS_NAMEMAX];
  wire_writer w;
  int s, ro;
  if ((s = resolve_ro(path, name, &ro)) < 0) return -1;
  if (service(s) < 0) { errno = ENOENT; return -1; }
  if (ro) { errno = EROFS; return -1; }
  if (!name[0]) { errno = EEXIST; return -1; }
  fs_start(&w, FS_SYMLINK);
  wire_put_cstring(&w, text);
  wire_put_cstring(&w, name);
  if (fs_simple(s, &w, 0) >= 0) return 0;
  if (errno == EINVAL && !fservices[s].inodes) errno = EPERM;            /* (a service without) */
  return -1;
}

int symlink(const char * text, const char * path)
{
  if (!text || !path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  if (!text[0]) { errno = ENOENT; return -1; }
  return followed(path, symlink_here, (void *)text);
}

/* of a service without links: there, and not one; or not there */
static int no_link(const char * path)
{
  struct stat st;
  if (stat(path, &st) == 0) errno = EINVAL;
  return -1;
}

struct reading { char * buf; size_t n; };
static int readlink_here(const char * path, void * arg)
{
  struct reading * a = arg;
  char name[FS_NAMEMAX];
  const char * text;
  unsigned int len;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int s;
  if ((s = resolve(path, name)) < 0) return -1;
  if (is_memrofs(s) || fservices[s].plain || !name[0]) return no_link(path);
  fs_start(&w, FS_READLINK);
  wire_put_cstring(&w, name);
  if (fs_request(s, &w, &r, &msg) < 0) return errno == EINVAL && !fservices[s].inodes ? no_link(path) : -1;
  text = wire_get_string(&r, &len);
  if (r.error) { mynos_freeMsg(&msg); errno = EIO; return -1; }
  if (len > a->n) len = a->n;
  memcpy(a->buf, text, len);
  mynos_freeMsg(&msg);
  return len;
}

ssize_t __mynos_readlink(const char * path, char * buf, size_t n)
{
  struct reading a = { buf, n };
  return followed(path, readlink_here, &a);
}

/* mkdir: what exists already is EEXIST, before anything else, as on
   Linux: a service's root (/home/user, /tmp, /: their services would answer
   EBUSY or EROFS) and what the RAM disk holds (EROFS). A program that
   makes each folder of a path in turn, ignoring EEXIST (ScummVM's
   $HOME/.config/scummvm), stopped at /home/user. */
int mkdir(const char * path, mode_t mode)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  struct stat st;

  if (stat(path, &st) == 0) { errno = EEXIST; return -1; }
  if (name_call(path, FS_MKDIR) < 0) return -1;
  if ((mode &= ~__mynos_umask & 07777) != 0755) {
    int e = errno;
    /* (a folder's setgid bit is its folders' too) */
    if (stat(path, &st) == 0) mode |= st.st_mode & S_ISGID;
    __mynos_set(-1, path, 1, mode, -1, -1, -1, -1);
    errno = e;
  }
  return 0;
}

int rmdir(const char * path)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  return name_call(path, FS_RMDIR);
}

/* Linux i386 struct stat64, as the kernel fills it */
struct kstat64 {
  unsigned long long st_dev;
  unsigned char      pad0[4];
  unsigned long      st_ino32;
  unsigned int       st_mode;
  unsigned int       st_nlink;
  unsigned long      st_uid;
  unsigned long      st_gid;
  unsigned long long st_rdev;
  unsigned char      pad3[4];
  long long          st_size;
  unsigned long      st_blksize;
  unsigned long long st_blocks;
  unsigned long      st_atime_, st_atime_nsec;
  unsigned long      st_mtime_, st_mtime_nsec;
  unsigned long      st_ctime_, st_ctime_nsec;
  unsigned long long st_ino;
} __attribute__((packed));

static int device_stat(int dev, struct stat * st)
{
  memset(st, 0, sizeof *st);
  st->st_mode = S_IFCHR | 0666;
  st->st_nlink = 1;
  st->st_blksize = 4096;
  st->st_rdev = 0x0100 | (dev == DEV_NULL ? 3 : dev == DEV_ZERO ? 5 : dev == DEV_FULL ? 7 : 9);
  return 0;
}

int fstat(int fd, struct stat * st)
{
  int slot;
  fd = std_fd(fd);
  if (SOCKET(fd)) return __mynos_sock_ops->fstat(fd, st);
  if (EVENT(fd)) {
    /* an eventfd, epoll's, a timerfd, a signalfd: Linux's anonymous inode,
       mode 0600 with no type, as programs that look see it (Bun's event
       loop: a zeroed answer, blksize 0, was a division by zero) */
    memset(st, 0, sizeof(*st));
    st->st_mode = 0600;
    st->st_nlink = 1;
    st->st_blksize = 4096;
    st->st_uid = getuid();
    st->st_gid = getgid();
    return 0;
  }
  slot = file_slot(fd);
  memset(st, 0, sizeof(*st));
  if ((slot < 0 && fd >= 0 && fd <= 2) || __mynos_pts_name(fd)) {
    /* the console: a terminal, a character device (the kernel's fstat64
       knows only its bytecode file's descriptor) */
    st->st_mode = S_IFCHR | 0620;
    st->st_nlink = 1;
    st->st_blksize = 1024;
    st->st_rdev = 0x0400;                /* as Linux's /dev/tty0, 4:0 */
    return 0;
  }
  if (slot < 0) {
#if defined(__x86_64__) || defined(__aarch64__)
    struct stat k;                       /* the kernel's is the libc's */
#else
    struct kstat64 k;
#endif
    long ret = sys3(NR_fstat, fd, (long)&k, 0);
    if (ret < 0) return result(ret);
    st->st_mode = k.st_mode;
    st->st_nlink = k.st_nlink;
    st->st_size = k.st_size;
    st->st_blksize = k.st_blksize;
    st->st_blocks = k.st_blocks;
    st->st_ino = k.st_ino;
    return 0;
  } else {
    off_t cur, size;
    if (files[slot].dev == DEV_DIR) return stat(files[slot].path, st);
    if (files[slot].dev) return device_stat(files[slot].dev, st);
    if (files[slot].pipe) {
      st->st_mode = S_IFIFO | 0600;
      st->st_nlink = 1;
      st->st_blksize = 4096;
      return 0;
    }
    if (!is_memrofs(files[slot].service) && !fservices[files[slot].service].plain) {
      wire_writer w;
      fs_start(&w, FS_FSTAT);
      wire_put_int(&w, files[slot].fd);
      if (say_stat(files[slot].service, &w, st, files[slot].mro) == 0) {
        st->st_dev = files[slot].dev_no;
        if (!st->st_ino) st->st_ino = files[slot].ino;
        return 0;
      }
      if (errno != EINVAL || fservices[files[slot].service].inodes) return -1;
      fservices[files[slot].service].plain = 1;
      memset(st, 0, sizeof *st);
    }
    if (files[slot].track || files[slot].shared) {
      if ((size = file_size(slot)) < 0) return -1;
    } else {
      cur = lseek(fd, 0, SEEK_CUR);
      size = lseek(fd, 0, SEEK_END);
      if (cur < 0 || size < 0) return -1;
      lseek(fd, cur, SEEK_SET);
    }
    /* (a service that says nothing: the RAM disk's 0555, another's 0755; a
       Unix shell runs from PATH only a file with an x, mynos-7wqy.1) */
    st->st_mode = S_IFREG | (files[slot].mro ? 0555 : 0755);
    st->st_dev = files[slot].dev_no;
    st->st_ino = files[slot].ino;
    st->st_nlink = 1;
    st->st_size = size;
    st->st_blksize = 4096;
    st->st_blocks = (size + 511) / 512;
    return 0;
  }
}

static void dir_stat(struct stat * st, int writable)
{
  memset(st, 0, sizeof(*st));
  st->st_mode = S_IFDIR | (writable ? 0755 : 0555);
  st->st_nlink = 2;
}

/* a folder only by the mount points in it (/usr of /usr/local, /mnt of
   /mnt/usb0): numbers of its own, made as a service's files' are, from its
   path. It had none (device 0, number 0), which Wine takes for a drive
   that is not there: /usr became its drive A:, and no DLL was found under
   it (mynos-m3mx.16) */
static void mounts_dir_stat(struct stat * st, const char * clean)
{
  unsigned long long h = mixed(0xCBF29CE484222325ULL, "(mount points)");
  dir_stat(st, 0);
  st->st_dev = (h & 0xFFFFFF) | 1;
  st->st_ino = (mixed(h * 31, clean) >> 1) | 1;
}

/* the file system of a path, or of an open file (fd), its size and free
   space: 0 or -1 */
int __mynos_space(const char * path, int fd, long long kb[2], int * ro)
{
  char name[FS_NAMEMAX];
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int s, slot;
  if (!path && (slot = file_slot(std_fd(fd))) >= 0 && files[slot].dev == DEV_DIR) path = files[slot].path;
  if (path) { if ((s = resolve_ro(path, name, ro)) < 0) return -1; }
  else {
    if ((slot = file_slot(std_fd(fd))) < 0 || files[slot].dev) { errno = EBADF; return -1; }
    s = files[slot].service;
    *ro = files[slot].mro;
  }
  fs_start(&w, FS_SPACE);
  if (fs_request(s, &w, &r, &msg) < 0) return -1;
  kb[0] = wire_get_int(&r);
  kb[1] = wire_get_int(&r);
  mynos_freeMsg(&msg);
  if (r.error) { errno = EIO; return -1; }
  return 0;
}

/* which file an open one is (fs/1's identity), for who keeps its contents:
   its service's name, the file, its version; -1 if the service does not say */
int __mynos_identity(int fd, char * service, int size, long long id[2])
{
  int slot = file_slot(std_fd(fd));
  if (slot < 0 || files[slot].dev || files[slot].pipe) { errno = EINVAL; return -1; }
  if (file_identity(slot, id) < 0) return -1;
  snprintf(service, size, "%s", fservices[files[slot].service].name);
  return 0;
}

static int file_identity(int slot, long long id[2])
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  fs_start(&w, FS_IDENTITY);
  wire_put_int(&w, files[slot].fd);
  if (fs_request(files[slot].service, &w, &r, &msg) < 0) return -1;
  id[0] = wire_get_int(&r);
  id[1] = wire_get_int(&r);
  mynos_freeMsg(&msg);
  if (r.error) { errno = EIO; return -1; }
  return 0;
}

/* a file opened by the library for a moment, not by the program: its close
   must leave the locks the process has on the file (POSIX's stat and
   truncate open nothing). SQLite asks stat of its database at each
   transaction, and lost its lock there */
int __mynos_open_look(const char * path, int flags)
{
  int n;
  struct opening o = { flags, 0, 1 };
  return device(path, &n) ? open(path, flags) : open_followed(path, &o);
}

/* what a service that knows FS_STAT says of a file: 0, or -1 */
static int say_stat(int s, wire_writer * w, struct stat * st, int ro)
{
  wire_reader r;
  mynos_msg_t * msg;
  double size, at, mt, ct;
  if (fs_request(s, w, &r, &msg) < 0) return -1;
  memset(st, 0, sizeof *st);
  st->st_mode = (mode_t)wire_get_int(&r);
  st->st_uid = (uid_t)wire_get_int(&r);
  st->st_gid = (gid_t)wire_get_int(&r);
  size = wire_get_float(&r);
  st->st_nlink = wire_get_int(&r);
  st->st_ino = wire_get_int(&r);
  at = wire_get_float(&r); mt = wire_get_float(&r); ct = wire_get_float(&r);
  mynos_freeMsg(&msg);
  if (r.error) { errno = EIO; return -1; }
  if (ro) st->st_mode &= ~0222;
  if (st->st_ino) fservices[s].inodes = 1;
  st->st_size = (off_t)size;
  st->st_blksize = 4096;
  st->st_blocks = (st->st_size + 511) / 512;
  st->st_atim.tv_sec = (time_t)at;
  st->st_mtim.tv_sec = (time_t)mt;
  st->st_ctim.tv_sec = (time_t)ct;
  return 0;
}

static int stat_asked(const char * path, struct stat * st);

static int stat_here(const char * path, void * arg)
{
  struct statting * a = arg;
  char name[FS_NAMEMAX], clean[CWD_MAX];
  struct stat number;
  wire_writer w;
  int n, s, ro, dev = device(path, &n);
  if (strlen(path) < sizeof a->at) strcpy(a->at, path);
  if (dev) return dev == DEV_NUMBER ? fstat(n, a->st) : device_stat(dev, a->st);
  if ((s = resolve_ro(path, name, &ro)) < 0) return -1;
  if (is_memrofs(s) || fservices[s].plain || service(s) < 0) return stat_asked(path, a->st);
  fs_start(&w, FS_STAT);
  wire_put_cstring(&w, name);
  wire_put_bool(&w, a->follow);
  if (say_stat(s, &w, a->st, ro) == 0) {
    file_number(&number, s, name);
    a->st->st_dev = number.st_dev;
    if (!a->st->st_ino) a->st->st_ino = number.st_ino;
    return 0;
  }
  if (errno == EINVAL && !fservices[s].inodes) {      /* (built before it) */
    fservices[s].plain = 1;
    return stat_asked(path, a->st);
  }
  /* a folder only by the mount points in it (/mnt of /mnt/usb0) */
  if (errno == ENOENT && absolute(path, clean, sizeof clean) == 0 && above_mount(clean)) {
    mounts_dir_stat(a->st, clean);
    return 0;
  }
  return -1;
}

int stat(const char * path, struct stat * st)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  struct statting a = { st, 1, "" };
  return followed(path, stat_here, &a);
}

int lstat(const char * path, struct stat * st)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  struct statting a = { st, 0, "" };
  return followed(path, stat_here, &a);
}

/* mode, owner, dates (seconds) of an open file, or of a path (fd < 0): -1 as it
   is, a date -2 now. 0; or -1: ENOSYS, a service that keeps none */
struct setting { int follow; long mode, uid, gid; double at, mt; };
static int set_asked(int s, int fd, const char * name, const struct setting * a)
{
  wire_writer w;
  fs_start(&w, FS_SET);
  wire_put_int(&w, fd);
  wire_put_cstring(&w, name);
  wire_put_bool(&w, a->follow);
  wire_put_int(&w, a->mode); wire_put_int(&w, a->uid); wire_put_int(&w, a->gid);
  wire_put_float(&w, a->at); wire_put_float(&w, a->mt);
  if (fs_simple(s, &w, 0) >= 0) return 0;
  if (errno == EINVAL && !fservices[s].inodes) errno = ENOSYS;
  return -1;
}
static int set_here(const char * path, void * arg)
{
  char name[FS_NAMEMAX];
  int s, ro;
  if ((s = resolve_ro(path, name, &ro)) < 0) return -1;
  if (is_memrofs(s) || fservices[s].plain || service(s) < 0) { errno = ENOSYS; return -1; }
  if (ro) { errno = EROFS; return -1; }
  return set_asked(s, -1, name, arg);
}
int __mynos_set(int fd, const char * path, int follow, long mode, long uid, long gid, double at, double mt)
{
  struct setting a = { follow, mode, uid, gid, at, mt };
  int slot;
  if (path) return followed(path, set_here, &a);
  slot = file_slot(std_fd(fd));
  if (slot >= 0 && files[slot].mro) { errno = EROFS; return -1; }
  if (slot >= 0 && files[slot].dev == DEV_DIR) return followed(files[slot].path, set_here, &a);
  if (slot < 0 || files[slot].dev || files[slot].pipe || is_memrofs(files[slot].service) || fservices[files[slot].service].plain) {
    if (slot >= 0 || fcntl(fd, F_GETFL) >= 0) errno = ENOSYS;
    return -1;
  }
  return set_asked(files[slot].service, files[slot].fd, "", &a);
}

/* the same of a service that does not: the file opened, its size asked */
static int stat_asked(const char * path, struct stat * st)
{
  {
    int n, dev = device(path, &n);
    if (dev) return dev == DEV_NUMBER ? fstat(n, st) : device_stat(dev, st);
  }
  char name[FS_NAMEMAX], clean[CWD_MAX];
  int fd, ret, s, ro;

  if ((s = resolve_ro(path, name, &ro)) < 0) return -1;
  if (!name[0] && service(s) >= 0) {   /* a service's root */
    dir_stat(st, !ro);
    file_number(st, s, name);
    return 0;
  }
  fd = __mynos_open_look(path, O_RDONLY);
  if (fd < 0) {
    if (errno == EISDIR) {             /* a directory inside a service */
      dir_stat(st, !ro);
      file_number(st, s, name);
      return 0;
    }
    /* a folder only by the mount points in it (/mnt of /mnt/usb0) */
    if (errno == ENOENT && absolute(path, clean, sizeof clean) == 0 && above_mount(clean)) {
      mounts_dir_stat(st, clean);
      return 0;
    }
    return -1;
  }
  ret = fstat(fd, st);
  close(fd);
  return ret;
}

/* pathconf's _PC_PATH_MAX: what a path may have from PATH on, as POSIX
   lets it say ("relative to the named directory"): a service takes a path
   of FS_NAMEMAX bytes at most, from its own root, so what PATH's own part
   takes is not left (pjdfstest's long paths, made as long as this said:
   4096, musl's constant, were ENAMETOOLONG). The rest is musl's. */
long pathconf(const char * path, int name)
{
  if (name == _PC_PATH_MAX && path) {
    char inside[FS_NAMEMAX];
    int ro, n;
    if (resolve_ro(path, inside, &ro) < 0) return -1;
    n = (int)strlen(inside);
    return FS_NAMEMAX - n - (n ? 1 : 0);
  }
  if (name == _PC_NAME_MAX) return 255;
  return fpathconf(-1, name);
}

/* access: the file's service says, as it would of an open (FS_ACCESS: whose
   the file is and its mode on an ext2 system disk, each user's home on FAT;
   doc/decisions/users.md, step 5). One that does not know the question: a file
   can be read if it exists, and run; it can be written unless its service is
   read only, as stat's modes say (the RAM disk's 0555): EROFS, as Linux on a
   read-only mount. An x asked for is the mode's; spawn does not ask for it. musl's
   would make a call the kernel does not have (access, faccessat on
   AArch64): ENOSYS, and programs that ask (ScummVM's files) take every
   file for unreadable. */
int access(const char * path, int mode)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  struct stat st;
  struct statting a = { &st, 1, "" };           /* (at: where its links lead) */

  if (mode & ~(R_OK | W_OK | X_OK)) { errno = EINVAL; return -1; }
  if (followed(path, stat_here, &a) < 0) return -1;
  if (a.at[0]) path = a.at;
  if (mode != F_OK) {
    char name[FS_NAMEMAX];
    int n, ro, s = device(path, &n) ? -1 : resolve_ro(path, name, &ro);
    if (s >= 0 && !is_memrofs(s) && service(s) >= 0) {
      wire_writer w;
      fs_start(&w, FS_ACCESS);
      wire_put_cstring(&w, name);
      wire_put_int(&w, mode);                 /* (R_OK 4, W_OK 2, X_OK 1: FS_A_* are the same) */
      wire_put_int(&w, 0);
      if (fs_simple(s, &w, 0) < 0 && (errno == EACCES || errno == EROFS || errno == ENOENT)) return -1;
    }
  }
  /* (a file's own permissions stop nobody: doc/decisions/ext2.md, 2) */
  if ((mode & W_OK) && !(st.st_mode & S_IWUSR)) {
    char name[FS_NAMEMAX];
    int n, ro = 1, s = device(path, &n) ? -1 : resolve_ro(path, name, &ro);
    if (s < 0 || ro || is_memrofs(s) || fservices[s].plain) { errno = EROFS; return -1; }
  }
  return 0;
}

/* ---- directories ---- */

struct __dirstream {
  int service;
  char name[FS_NAMEMAX];   /* the directory inside the service */
  char path[CWD_MAX];      /* the folder, clean ("": the root) */
  int index;               /* next entry to list */
  int mounts_listed;       /* the mount points in it, listed after its
                              entries: the next of the table to look at, + 1 */
  int loaded;              /* the entries came (one List request) */
  int count;
  int fd;                  /* dirfd's descriptor + 1, once asked for */
  char * names;            /* count names, each with its final 0 */
  char * dirs;             /* count flags: a directory */
  struct dirent entry;
};

static int dir_load(DIR * d);

DIR * opendir(const char * path)
{
  if (!path) { errno = EFAULT; return NULL; }   /* (a NULL path, as Linux: EFAULT) */
  char name[FS_NAMEMAX], clean[CWD_MAX];
  int s;
  DIR * d;

  if ((s = resolve(path, name)) < 0 || absolute(path, clean, sizeof clean) < 0) return NULL;
  if (service(s) < 0) {
    errno = is_memrofs(s) ? ENOSYS : ENOENT;
    return NULL;
  }
  if (name[0]) {
    struct stat st;
    struct statting a = { &st, 1, "" };
    if (followed(path, stat_here, &a) < 0) return NULL;
    if (!S_ISDIR(st.st_mode)) { errno = ENOTDIR; return NULL; }
    /* (where its links led) */
    if (a.at[0] && ((s = resolve(a.at, name)) < 0 || absolute(a.at, clean, sizeof clean) < 0)) return NULL;
  }
  if ((d = calloc(1, sizeof(*d))) == NULL) { errno = ENOMEM; return NULL; }
  d->service = s;
  strcpy(d->name, name);
  strcpy(d->path, clean);
  /* the entries now: a disk that cannot read the folder says it here. From
     readdir it came as an end, which few look at (OCaml's Sys.readdir does
     not): the folder seemed empty (mynos-mii0). And one that may not be listed */
  if (dir_load(d) < 0 && (errno == EIO || errno == EACCES)) {
    int e = errno;
    free(d);
    errno = e;
    return NULL;
  }
  if (!d->names) d->loaded = 0;           /* (another error: readdir's to say) */
  return d;
}

DIR * fdopendir(int fd)
{
  const char * path = __mynos_dir_path(fd);
  DIR * d = path ? opendir(path) : NULL;
  if (d) close(fd);                     /* (the DIR's now: closedir closes both, elsewhere) */
  return d;
}

static struct dirent * dir_entry(DIR * d, const char * name, int len,
				 int is_dir)
{
  memset(&d->entry, 0, sizeof(d->entry));
  if (len > (int)sizeof(d->entry.d_name) - 1)
    len = sizeof(d->entry.d_name) - 1;
  memcpy(d->entry.d_name, name, len);
  d->entry.d_ino = d->index + 1;
  d->entry.d_reclen = sizeof(d->entry);
#ifdef _DIRENT_HAVE_D_TYPE
  d->entry.d_type = is_dir == 1 ? DT_DIR : is_dir ? DT_UNKNOWN : DT_REG;
#else
  (void)is_dir;
#endif
  return &d->entry;
}

/* whether the folder's service listed a name already */
static int dir_has(DIR * d, const char * name, int len)
{
  const char * n = d->names;
  int i;
  for (i = 0; n && i < d->count; i++, n += strlen(n) + 1)
    if ((int)strlen(n) == len && !memcmp(n, name, len)) return 1;
  return 0;
}

/* a folder also shows the mount points in it (the first folder of a
   deeper one: /mnt in / for /mnt/usb0), once each, after its entries */
static struct dirent * next_mount(DIR * d)
{
  int l = strlen(d->path);
  pthread_mutex_lock(&mtab_lock);
  while (d->mounts_listed - 1 < mtab_n) {
    int i = d->mounts_listed++ - 1, j, len;
    const char * p = mtab[i].path, * c;
    if ((int)strlen(p) <= l || (l && (strncmp(p, d->path, l) || p[l] != '/'))) continue;
    c = p + (l ? l + 1 : 0);
    len = strcspn(c, "/");
    if (dir_has(d, c, len)) continue;
    if (!strcmp(p, "home/user")) continue;    /* (one's own home by a second name: users.md) */
    for (j = 0; j < i; j++) {             /* another one's already */
      const char * q = mtab[j].path;
      if ((int)strlen(q) > l && (!l || (!strncmp(q, d->path, l) && q[l] == '/')) &&
          (int)strcspn(q + (l ? l + 1 : 0), "/") == len && !memcmp(q + (l ? l + 1 : 0), c, len))
        break;
    }
    if (j < i) continue;
    pthread_mutex_unlock(&mtab_lock);
    return dir_entry(d, c, len, 1);
  }
  pthread_mutex_unlock(&mtab_lock);
  return NULL;
}

/* the directory's entries, with one List request: 0 or -1 */
static int dir_load(DIR * d)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  long long n, i;
  size_t used = 0;

  d->loaded = 1;
  fs_start(&w, FS_LIST);
  wire_put_cstring(&w, d->name);
  if (fs_request(d->service, &w, &r, &msg) < 0) return -1;
  n = wire_get_int(&r);
  if (r.error || n < 0 || n > (long long)msg->size) { mynos_freeMsg(&msg); errno = EIO; return -1; }
  d->names = malloc(msg->size + 1);
  d->dirs = malloc(n + 1);
  if (!d->names || !d->dirs) { mynos_freeMsg(&msg); errno = ENOMEM; return -1; }
  for (i = 0; i < n; i++) {
    unsigned int len;
    const char * name = wire_get_string(&r, &len);
    long long size = wire_get_int(&r);
    if (r.error) break;
    memcpy(d->names + used, name, len);
    d->names[used + len] = 0;
    used += len + 1;
    d->dirs[i] = size == -1 ? 1 : fservices[d->service].inodes ? 2 : 0;   /* (2: a file, or a link) */
  }
  d->count = r.error ? (int)i : (int)n;
  mynos_freeMsg(&msg);
  return 0;
}

struct dirent * readdir(DIR * d)
{
  const char * name;
  int i;

  if (d->mounts_listed) return next_mount(d);
  if (!d->loaded && dir_load(d) < 0) {
    /* a folder only by its mount points (/mnt): none of its own */
    if (errno != ENOENT || !above_mount(d->path)) return NULL;
    d->count = 0;
  }
  if (d->index >= d->count) {             /* the end: errno unchanged */
    d->mounts_listed = 1;
    return next_mount(d);
  }
  name = d->names;
  for (i = 0; i < d->index; i++) name += strlen(name) + 1;
  d->index++;
  return dir_entry(d, name, strlen(name), d->dirs[d->index - 1]);
}

void rewinddir(DIR * d)
{
  d->index = 0;
  d->mounts_listed = 0;
  d->loaded = 0;                          /* listed again */
  free(d->names); d->names = NULL;
  free(d->dirs); d->dirs = NULL;
}

/* the folder's descriptor (fchdir, fstatat...), opened when first asked for;
   closedir's to close */
int dirfd(DIR * d)
{
  char whole[CWD_MAX + 1];
  if (!d->fd) {
    int fd;
    snprintf(whole, sizeof whole, "/%s", d->path);
    if ((fd = open(whole, O_RDONLY | O_DIRECTORY | O_CLOEXEC)) < 0) return -1;
    d->fd = fd + 1;
  }
  return d->fd - 1;
}

int closedir(DIR * d)
{
  if (d->fd) close(d->fd - 1);
  free(d->names);
  free(d->dirs);
  free(d);
  return 0;
}

/* ---- mmap of a file: through the external pager (pagerd, pager/1) ----

   The kernel maps memory (MAP_ANONYMOUS); a file is mapped by pagerd,
   which gives the pages a region of our memory waits for, each read from
   the file when first touched (appendix B.14). Read-only; with PROT_WRITE,
   MAP_SHARED writes back to the file (msync, munmap), MAP_PRIVATE keeps
   the changes ours. A mapping's address is pagerd's choice: addr is a
   hint MyNOS does not take. */

extern void * __mmap(void *, size_t, int, int, int, off_t);
extern int __munmap(void *, size_t);
extern int __mprotect(void *, size_t, int);

#define PAGER_PROTOCOL "pager/1"
/* a process's mappings through pagerd: up to PAGER_MAPS, looked at up to
   pmaps_top, the highest taken yet (a program that maps a few files touches
   a page of the table, not its 56 KB; mynos-m3mx.20: a Windows program's
   DLLs, each a mapping a section) */
#define PAGER_MAPS 1024
static int pmaps_top;
static struct svc pager_cache = { -2, 0 };
static struct {
  char * at;
  size_t len;
  long page;
  int serial;                   /* the open file it is of, if private (else 0) */
  long long off;
  const char * from, * to;      /* its part that may not be the file's any more:
                                   written, or something else mapped there */
} pmaps[PAGER_MAPS];

/* this program and its libc mapped through pagerd by ld-mynos, before we
   were there to note it (AT_BASE: the libc's place, which ld-mynos tells a
   dynamic program): pagerd has regions of ours that pmaps does not list.
   A fork's child must have them too, even if it never maps a file itself
   (mynos-m3mx.3) */
static int loader_mapped;

__attribute__((constructor)) static void loader_maps(void)
{
  if (getauxval(AT_BASE)) {
    loader_mapped = 1;
    __mynos_fork_ready();
  }
}

/* whether [p, p + n) is all memory pagerd gives, page by page: a file this
   program mapped (pmaps), or, a dynamic one, a segment ld-mynos and the
   loader mapped (the program's, its libraries'). The kernel refuses such
   pages in a call before they are there (it does not wait in one): read
   then, they come, and the call is made again (mynos_send, write). Memory
   that is neither, a bad pointer, is left as it is: its call's error
   stands (tests/stress's "bad pointers are refused") */
static int segment_has(struct dl_phdr_info * info, size_t size, void * range)
{
  const char * const * r = range;
  int i;
  (void)size;
  for (i = 0; i < info->dlpi_phnum; i++) {
    const ElfW(Phdr) * ph = &info->dlpi_phdr[i];
    const char * lo = (const char *)(info->dlpi_addr + ph->p_vaddr);
    if (ph->p_type == PT_LOAD && r[0] >= lo && r[1] <= lo + ph->p_memsz) return 1;
  }
  return 0;
}

int __mynos_pager_backed(const void * p, size_t n)
{
  const char * a = p, * range[2] = { a, a + n };
  int i;
  if (!p || a + n < a) return 0;
  for (i = 0; i < pmaps_top; i++)
    if (pmaps[i].at && a >= pmaps[i].at && a + n <= pmaps[i].at + ((pmaps[i].len + 4095) & ~(size_t)4095)) return 1;
  return loader_mapped && dl_iterate_phdr(segment_has, range);
}

/* whether pagerd has regions of ours */
static int pager_mapped(void)
{
  int i;
  if (loader_mapped) return 1;
  for (i = 0; i < pmaps_top; i++) if (pmaps[i].at != NULL) return 1;
  return 0;
}

#define PAGES_UP(n) (((n) + 4095) & ~(size_t)4095)

/* of the mappings that have some of it: not the file's any more, there */
void __mynos_mapping_changed(const void * addr, size_t len)
{
  const char * from = addr, * to = from + PAGES_UP(len);
  int i;
  for (i = 0; i < pmaps_top; i++) {
    if (pmaps[i].at == NULL || to <= pmaps[i].at || from >= pmaps[i].at + PAGES_UP(pmaps[i].len)) continue;
    if (pmaps[i].from == NULL || from < pmaps[i].from) pmaps[i].from = from;
    if (pmaps[i].to == NULL || to > pmaps[i].to) pmaps[i].to = to;
  }
}

/* whether [addr, addr + len) is the file's from off on already: a piece of a
   private mapping of the same open file, as it was mapped. (A loader maps a
   library whole, then each segment over it: a protection to change, not a
   request to pagerd for each) */
static int mapped_already(const char * addr, size_t len, int serial, long long off)
{
  int i;
  for (i = 0; i < pmaps_top; i++) {
    const char * at = pmaps[i].at;
    if (at == NULL || pmaps[i].serial != serial || addr < at ||
        addr + PAGES_UP(len) > at + PAGES_UP(pmaps[i].len)) continue;
    if (pmaps[i].off + (addr - at) == off &&
        (pmaps[i].from == NULL || addr >= pmaps[i].to || addr + PAGES_UP(len) <= pmaps[i].from)) return 1;
  }
  return 0;
}

/* a pager/1 request: on Ok, r reads its value (the caller frees *msg) */
static int pager_request(wire_writer * w, wire_reader * r, mynos_msg_t ** msg)
{
  int port = service_port("pager", &pager_cache), ret;
  if (w->error || port < 0) { wire_writer_free(w); errno = port < 0 ? ENODEV : ENOMEM; return -1; }
  ret = call(port, w->buf, w->len, msg, NULL);
  wire_writer_free(w);
  if (ret < 0) { errno = EIO; return -1; }
  wire_reader_init(r, (*msg)->start, (*msg)->size);
  if (wire_get_int(r) != 0) {
    unsigned int len;
    const char * m = wire_get_string(r, &len);
    errno = r->error ? EINVAL : status_errno(error_status(m, len));
    mynos_freeMsg(msg);
    return -1;
  }
  return 0;
}

/* ---- a file that processes share in their memory (doc/decisions/pager.md,
   "One file, written and mapped") ----

   pagerd has its pages: what a program writes with write must be seen in
   them, and what is written in them by a read. The file's service knows
   that it is mapped, and answers our reads and writes "mapped"; we ask
   pagerd instead, of a descriptor of ours that the service has lent it (it
   does for us what we may do, no more). When nobody shares the file any
   more pagerd says so, and we go back to the service. Nothing of this is
   asked of a file that is not mapped. */

static int lend(int slot)
{
  static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
  wire_writer w;
  long long n;
  int ret;
  pthread_mutex_lock(&lock);
  if (!files[slot].lent) {
    fs_start(&w, FS_LEND);
    wire_put_int(&w, files[slot].fd);
    if ((n = fs_simple(files[slot].service, &w, 1)) >= 0) files[slot].lent = (int)n + 1;
  }
  ret = files[slot].lent - 1;
  pthread_mutex_unlock(&lock);
  return ret;
}

static void pager_start(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, PAGER_PROTOCOL);
  wire_put_int(w, kind);
}

static void lent_start(wire_writer * w, int kind, int slot, int n)
{
  pager_start(w, kind);
  wire_put_cstring(w, fservices[files[slot].service].name);
  wire_put_int(w, n);
}

static void give_back(int slot)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int e = errno;
  lent_start(&w, 13, slot, files[slot].lent - 1);
  files[slot].lent = files[slot].routed = 0;
  if (pager_request(&w, &r, &msg) == 0) mynos_freeMsg(&msg);
  errno = e;
}

/* pagerd's answer was an error: EAGAIN if the service is to be asked again
   (not mapped any more; another pagerd, that has been lent nothing) */
static int not_by_pager(int slot)
{
  files[slot].routed = 0;
  if (errno == EINVAL || errno == EBADF || errno == EIO || errno == ENODEV) { files[slot].lent = 0; mynos_sleep(1000); errno = EAGAIN; }
  else if (errno == ENOENT) errno = EAGAIN;
  return -1;
}

static ssize_t by_pager(int slot, int fd, char * buf, size_t count, int writing)
{
  const int append = writing && (files[slot].oflags & O_APPEND);
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  /* (our position is ours to say; one the service has, after a fork or of
     pread's there, is asked of it) */
  const int ours = files[slot].track && fd == files[slot].fd;
  long long off = append ? -1 : ours ? files[slot].spos : fs_seek(slot, fd, 0, SEEK_CUR);
  int n = lend(slot);
  if (n < 0 || (!append && off < 0)) return not_by_pager(slot);
  if (count > FS_IOMAX) count = FS_IOMAX;
  lent_start(&w, writing ? 11 : 10, slot, n);
  wire_put_int(&w, off);
  if (writing) wire_put_string(&w, buf, count);
  else wire_put_int(&w, count);
  if (pager_request(&w, &r, &msg) < 0) return not_by_pager(slot);
  if (!writing) {
    unsigned int len;
    const char * data = wire_get_string(&r, &len);
    if (!r.error && len <= count) memcpy(buf, data, len);
    count = len;
  }
  mynos_freeMsg(&msg);
  if (r.error) { errno = EIO; return -1; }
  if (ours) files[slot].routed = files[slot].astray = 1;
  else if (!append && count && fs_seek(slot, fd, off + count, SEEK_SET) < 0) return -1;
  return count;
}

/* a file that was mapped when last seen: the pager at once. 0: no more, the
   service, told where we are */
static int by_pager_first(int slot, int fd, char * buf, size_t count, int writing, ssize_t * n)
{
  if (!files[slot].routed || !files[slot].track || fd != files[slot].fd) return 0;
  if ((*n = by_pager(slot, fd, buf, count, writing)) >= 0 || errno != EAGAIN) return 1;
  if (files[slot].astray && fs_seek(slot, fd, files[slot].spos, SEEK_SET) >= 0) files[slot].astray = 0;
  return 0;
}

static int cut_by_pager(int slot, long long size)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int tries, n;
  for (tries = 0; tries < 100; tries++) {
    if ((n = lend(slot)) >= 0) {
      lent_start(&w, 12, slot, n);
      wire_put_int(&w, size);
      if (pager_request(&w, &r, &msg) == 0) { mynos_freeMsg(&msg); return 0; }
    }
    not_by_pager(slot);
    if (errno != EAGAIN) return -1;
    fs_start(&w, FS_TRUNCATE);
    wire_put_int(&w, files[slot].fd);
    wire_put_int(&w, size);
    if (fs_simple(files[slot].service, &w, 0) >= 0) return 0;
    if (errno != ESTALE) return -1;
  }
  return -1;
}

/* the pager's: a descriptor lent to us, as a file of ours; who lent it, and
   whether it may write (hold: see FS_LENT) */
int __mynos_adopt(const char * service, int fd)
{
  int slot, s = service_named(service);
  if (s < 0 || (slot = free_slot()) < 0) { errno = EMFILE; return -1; }
  files[slot].service = s;
  files[slot].fd = fd;
  files[slot].path = NULL;
  files[slot].dev = DEV_NONE;
  files[slot].pipe = files[slot].nonblock = files[slot].shared = files[slot].ro = files[slot].mro = 0;
  files[slot].temporary = files[slot].serial = files[slot].lent = files[slot].asked = 0;
  files[slot].routed = files[slot].astray = 0;
  files[slot].given = files[slot].apart = -1;
  files[slot].oflags = O_RDWR;
  files[slot].track = 1;
  files[slot].pos = files[slot].spos = 0;
  files[slot].version = -1;
  files[slot].used = 1;
  return __mynos_number(FILE_NAME(slot));
}

int __mynos_lent(int fd, int hold, int * writable)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int slot = file_slot(std_fd(fd)), pid;
  if (slot < 0 || files[slot].dev || files[slot].pipe) { errno = EINVAL; return -1; }
  fs_start(&w, FS_LENT);
  wire_put_int(&w, files[slot].fd);
  wire_put_bool(&w, hold);
  if (fs_request(files[slot].service, &w, &r, &msg) < 0) return -1;
  pid = (int)wire_get_int(&r);
  *writable = wire_get_bool(&r);
  mynos_freeMsg(&msg);
  if (r.error) { errno = EIO; return -1; }
  return pid;
}

static int pager_page_call(int kind, long page)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  wire_writer_init(&w);
  wire_put_cstring(&w, PAGER_PROTOCOL);
  wire_put_int(&w, kind);
  wire_put_int(&w, page);
  if (pager_request(&w, &r, &msg) < 0) return -1;
  mynos_freeMsg(&msg);
  return 0;
}

static int pager_map_of(const void * a)
{
  int i;
  for (i = 0; i < pmaps_top; i++)
    if (pmaps[i].at != NULL && (const char *)a >= pmaps[i].at && (const char *)a < pmaps[i].at + pmaps[i].len)
      return i;
  return -1;
}

/* a place for a mapping, taken at once (two threads mapping at the same time
   had the same one), nowhere until it is written; -1 (ENOMEM): none.
   pmaps_top goes past it. pmap_leave: not used after all */
#define NOWHERE ((char *)1)
static int pmap_take(void)
{
  int i;
  for (i = 0; i < PAGER_MAPS; i++) {
    char * none = NULL;
    if (__atomic_compare_exchange_n(&pmaps[i].at, &none, NOWHERE, 0, __ATOMIC_ACQ_REL, __ATOMIC_RELAXED)) {
      int top = __atomic_load_n(&pmaps_top, __ATOMIC_RELAXED);
      pmaps[i].len = 0;
      while (top <= i && !__atomic_compare_exchange_n(&pmaps_top, &top, i + 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_RELAXED)) ;
      return i;
    }
  }
  errno = ENOMEM;
  return -1;
}
static void * pmap_leave(int i) { pmaps[i].at = NULL; return MAP_FAILED; }

/* the mappings all inside [addr, addr + len) go, for pagerd too (a shared
   one's changes written first); of one that is there in part, that part
   only, and pagerd keeps the rest until the program ends. munmap's, and
   MAP_FIXED's, which replaces what was there: Wine gives a DLL's view back
   with an anonymous PROT_NONE mmap over it, and each left pagerd a region
   and pmaps an entry until the program ended (mynos-m3mx.20). (The range
   itself stays taken: pagerd forgets it, the kernel does not free it) */
static void pager_unmap_inside(const void * addr, size_t len)
{
  const char * from = addr, * to = from + PAGES_UP(len);
  int i;
  for (i = 0; i < pmaps_top; i++) {
    char * at = pmaps[i].at;
    if (at != NULL && at != NOWHERE && at >= from && at + pmaps[i].len <= to) {
      pager_page_call(1, pmaps[i].page);
      pmaps[i].at = NULL;
    }
  }
}

/* MAP_SHARED | MAP_ANONYMOUS: memory a fork leaves to both, pagerd's */
static void * shared_memory(size_t len)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int i;
  long page;
  if ((i = pmap_take()) < 0) return MAP_FAILED;
  wire_writer_init(&w);
  wire_put_cstring(&w, PAGER_PROTOCOL);
  wire_put_int(&w, 6);                               /* shared_memory */
  wire_put_int(&w, (len + 4095) / 4096);
  if (pager_request(&w, &r, &msg) < 0) return pmap_leave(i);
  page = wire_get_int(&r);
  mynos_freeMsg(&msg);
  if (r.error) { errno = EIO; return pmap_leave(i); }
  pmaps[i].serial = 0;
  pmaps[i].off = 0;
  pmaps[i].from = pmaps[i].to = NULL;
  pmaps[i].len = len;
  pmaps[i].page = page;
  __atomic_store_n(&pmaps[i].at, (char *)((unsigned long)page << 12), __ATOMIC_RELEASE);
  __mynos_fork_ready();
  return pmaps[i].at;
}

/* a fork's child: pagerd told that its parent's mappings are its too (what
   is there already it has from the fork; the rest is asked for) */
static void mappings_forked(void)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  if (!pager_mapped()) return;
  wire_writer_init(&w);
  wire_put_cstring(&w, PAGER_PROTOCOL);
  wire_put_int(&w, 7);                               /* forked */
  if (pager_request(&w, &r, &msg) == 0) mynos_freeMsg(&msg);
}

/* the parent, in its fork: pagerd told that the child has our mappings
   too, while we are there yet. The child tells it as well (above), but a
   parent that ends at once (a server gone to the background) may be gone
   by then, and its regions with it, the child still using their pages
   (mynos-m3mx.3). A pagerd of before forked_child refuses it: the
   child's word then, as before */
static void mappings_told(int child)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  if (!pager_mapped()) return;
  wire_writer_init(&w);
  wire_put_cstring(&w, PAGER_PROTOCOL);
  wire_put_int(&w, 14);                              /* forked_child */
  wire_put_int(&w, child);
  if (pager_request(&w, &r, &msg) == 0) mynos_freeMsg(&msg);
}

/* memory with a descriptor, without a name for others: a file of tmpfs,
   which takes it away by its name (.memfd-...) with its last descriptor,
   pagerd's too while it is mapped, however its programs ended. While it is
   this program's alone the name goes at its close or at our end already (a
   tmpfs from before 2026-12-23 does not take it away) */
int memfd_create(const char * name, unsigned flags)
{
  static unsigned int made;
  char path[80];
  int fd;
  (void)name;
  if (flags & ~(MFD_CLOEXEC | MFD_ALLOW_SEALING)) { errno = EINVAL; return -1; }
  snprintf(path, sizeof path, "/tmp/.memfd-%d-%u", (int)getpid(),
           __atomic_fetch_add(&made, 1, __ATOMIC_RELAXED));
  if ((fd = open(path, O_RDWR | O_CREAT | O_EXCL | (flags & MFD_CLOEXEC ? O_CLOEXEC : 0), 0600)) >= 0) {
    files[file_slot(__mynos_dup_of(fd))].temporary = 1;
    exit_hook = close_pipes;
  }
  return fd;
}

/* POSIX's shared memory: a file of tmpfs, /tmp/.shm-NAME. (musl's name for
   the function that says which, its sem_open's too: buf has NAME_MAX + 10
   bytes, and the file's name no more than NAME_MAX) */
char * __shm_mapname(const char * name, char * buf)
{
  size_t n;
  while (*name == '/') name++;
  n = strlen(name);
  if (n == 0 || strchr(name, '/')) { errno = EINVAL; return NULL; }
  if (n > 255 - 5) { errno = ENAMETOOLONG; return NULL; }
  memcpy(buf, "/tmp/.shm-", 10);
  memcpy(buf + 10, name, n + 1);
  return buf;
}

int shm_open(const char * name, int flags, mode_t mode)
{
  if (!name) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char path[265];
  return __shm_mapname(name, path) ? open(path, flags, mode) : -1;
}

int shm_unlink(const char * name)
{
  if (!name) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char path[265];
  return __shm_mapname(name, path) ? unlink(path) : -1;
}

/* a file's pages through pagerd (map_at): len bytes, past the file's end too
   (touched there, the program ends, as Linux's SIGBUS). MAP_FIXED: what was
   there goes first, a piece of another mapping as well. Shared and read
   only, it stays so (mprotect); private, it may be made writable, as Linux's:
   asked as such, its protection given after */
void * mmap(void * addr, size_t len, int prot, int flags, int fd, off_t off)
{
  const int fixed = flags & (MAP_FIXED | MAP_FIXED_NOREPLACE);
  const int shared = (flags & MAP_TYPE) != MAP_PRIVATE;
  static int serials;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int slot, i;
  long page;
  if ((flags & MAP_ANONYMOUS) && (flags & MAP_TYPE) == MAP_SHARED && len && !fixed) {
    void * p = shared_memory(len);
    /* (no pagerd: a process's alone, as it was) */
    if (p != MAP_FAILED) return p;
  }
  if ((flags & MAP_ANONYMOUS) || fd < 0) {
    if (flags & MAP_FIXED) {
      pager_unmap_inside(addr, len);
      __mynos_mapping_changed(addr, len);
    }
    return __mmap(addr, len, prot, flags, fd, off);
  }
  if ((slot = file_slot(std_fd(fd))) < 0) { errno = EBADF; return MAP_FAILED; }
  if (files[slot].dev == DEV_ZERO) return mmap(addr, len, prot, flags | MAP_ANONYMOUS, -1, 0);
  if (files[slot].dev) { errno = ENODEV; return MAP_FAILED; }
  if ((files[slot].oflags & O_ACCMODE) == O_WRONLY) { errno = EACCES; return MAP_FAILED; }   /* (as POSIX: to read) */
  /* (a descriptor received, SCM_RIGHTS, has no path: lent, below, it is
     mapped all the same, Wine's sections: mynos-m3mx.4) */
  if (len == 0 || (off & 4095) || (fixed && ((uintptr_t)addr & 4095))) { errno = EINVAL; return MAP_FAILED; }
  if (!files[slot].serial) files[slot].serial = __atomic_add_fetch(&serials, 1, __ATOMIC_RELAXED);
  if ((flags & MAP_FIXED) && !shared && mapped_already(addr, len, files[slot].serial, off))
    return mprotect(addr, len, prot) < 0 ? MAP_FAILED : addr;
  if ((i = pmap_take()) < 0) return MAP_FAILED;
  {
    /* lent, a descriptor for this mapping alone (pagerd's then): what we may
       do with the file, in whatever namespace; pagerd knows the file by the
       service's word, the path is for its messages. A service that lends
       nothing (the RAM disk, an older one), or of another machine: by its
       path; one with none of those, EINVAL, before anything is unmapped */
    wire_writer l;
    long long n = -1;
    if (!is_memrofs(files[slot].service) && !strchr(fservices[files[slot].service].name, '/')) {
      fs_start(&l, FS_LEND);
      wire_put_int(&l, files[slot].fd);
      n = fs_simple(files[slot].service, &l, 1);
    }
    if (n < 0 && files[slot].path == NULL) { errno = EINVAL; return pmap_leave(i); }
    /* what is there goes, and the range stays ours, reserved, till pagerd
       fills it: free for a moment, it was given to another thread's malloc
       (ten threads loading Perl's IO.so: memory gone under them) */
    if (flags & MAP_FIXED) {
      pager_unmap_inside(addr, len);
      __mynos_mapping_changed(addr, len);
      if (__mmap(addr, len, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0) == MAP_FAILED) return pmap_leave(i);
    }
    if (n >= 0) lent_start(&w, 9, slot, (int)n);      /* map_lent */
    else pager_start(&w, 8);                          /* map_at */
  }
  wire_put_cstring(&w, files[slot].path ? files[slot].path : "(a descriptor received)");
  wire_put_int(&w, off);
  wire_put_int(&w, len);
  wire_put_int(&w, !shared ? 2 : (prot & PROT_WRITE) ? 1 : 0);
  wire_put_bool(&w, (prot & PROT_EXEC) != 0);
  wire_put_int(&w, fixed ? (long)((uintptr_t)addr >> 12) : 0);
  if (pager_request(&w, &r, &msg) < 0) goto failed;
  page = wire_get_int(&r);
  mynos_freeMsg(&msg);
  if (r.error) { errno = EIO; goto failed; }
  addr = (void *)((unsigned long)page << 12);
  pmaps[i].from = pmaps[i].to = NULL;
  pmaps[i].len = len;
  pmaps[i].page = page;
  pmaps[i].serial = shared ? 0 : files[slot].serial;
  pmaps[i].off = off;
  __atomic_store_n(&pmaps[i].at, (char *)addr, __ATOMIC_RELEASE);
  __mynos_fork_ready();
  if (!shared && (prot & PROT_WRITE)) __mynos_mapping_changed(addr, len);
  else if (!shared && __mprotect(addr, len, prot) < 0) { munmap(addr, len); return MAP_FAILED; }
  return addr;
failed:
  /* (the range it was to fill, let go) */
  if (flags & MAP_FIXED) { int e = errno; __munmap(addr, len); errno = e; }
  return pmap_leave(i);
}

int munmap(void * addr, size_t len)
{
  pager_unmap_inside(addr, len);
  __mynos_mapping_changed(addr, len);
  return __munmap(addr, len);
}

int msync(void * addr, size_t len, int flags)
{
  int i = pager_map_of(addr);
  (void)len; (void)flags;
  if (i < 0) return 0;                              /* memory of the kernel's */
  return pager_page_call(4, pmaps[i].page);         /* sync */
}

