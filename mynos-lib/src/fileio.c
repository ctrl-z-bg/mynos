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
 *     descriptors from FD_BASE up. /tmp/NAME is NAME on tmpfs (writable,
 *     in memory), /disk/PATH is PATH on fatfs (the FAT disk); any other
 *     path is on memrofs, the read-only RAM disk, whose root also lists
 *     the mount points;
 *   - sockets (socket.c, over the network service) get descriptors from
 *     SOCK_FD_BASE up: read, write and close pass them on (fdhooks.h);
 *   - everything else (stdout, stderr, and the kernel's own single file
 *     when there is no memrofs) goes to the kernel.
 * The C library's stdio reaches them too (stdio.c replaces its internal
 * I/O functions); the OCaml runtime uses open/read/write/lseek/close/stat
 * directly.
 */

#include <dirent.h>
#include <poll.h>
#include <signal.h>
#include <sys/select.h>
#include <sys/resource.h>
#include <errno.h>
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
#include <termios.h>
#include <mynos.h>
#include <mynos_console.h>
#include <mynos_fs.h>
#include <mynos_wire.h>
#include "fdhooks.h"

#define FD_BASE 20
#define FD_MAX  256                /* 3 of them kept for 0-2's redirections */

/* the sockets' (socket.c), once a program has made one */
const struct mynos_sock_ops * __mynos_sock_ops;
#define SOCKET(fd) (__mynos_sock_ops && __mynos_sock_ops->owns(fd))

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
   up. A service not found is looked up again, once, every 2 s: init may
   start it later. */
static struct svc * caches[8];
static int ncaches;

static int service_port(const char * name, struct svc * cache)
{
  int i;
  for (i = 0; i < ncaches && caches[i] != cache; i++) ;
  if (i == ncaches && ncaches < 8) caches[ncaches++] = cache;
  if (cache->port == -2) {
    int tries;
    cache->port = -1;
    for (tries = 0; tries < 50; tries++) {
      long t0 = now_ms();
      int p = mynos_registryLookUp((char *)name);
      if (p >= 0) { cache->port = p; break; }
      if (p != MYNOS_ERR_INVALID || now_ms() - t0 > 1000) break;
      mynos_sleep(20000);
    }
    cache->retry_at = now_ms() + 2000;
  } else if (cache->port == -1 && now_ms() >= cache->retry_at) {
    int p = mynos_registryLookUp((char *)name);
    if (p >= 0) cache->port = p;
    cache->retry_at = now_ms() + 2000;
  }
  return cache->port;
}

static struct svc console_cache = { -2, 0 };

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

static int call(int port, const void * req, int len, mynos_msg_t ** reply,
		int * channel_out)
{
  int channel = mynos_connectToPort(port);
  if (channel < 0) { forget_port(port); return -2; }   /* not delivered */
  if (mynos_send(channel, (void *)req, len, 0) < 0 ||
      mynos_recv(channel, reply, 0, 0) < 0) {
    mynos_freeChannel(channel);
    return -1;
  }
  if (channel_out) *channel_out = channel;
  else mynos_freeChannel(channel);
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
  if (wire_get_int(r) != 0 || r->error) { mynos_freeMsg(msg); return -1; }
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
  unsigned int n;

  console_start(&w, CONSOLE_READ);
  wire_put_int(&w, count);
  /* a console that has gone (its terminal closed): the end of the input,
     as a hang-up is in Unix, so that programs reading it end */
  if (console_request(port, &w, &r, &msg) < 0) return 0;
  data = wire_get_string(&r, &n);
  if (r.error) n = 0;
  if (n > count) n = count;
  memcpy(buf, data, n);
  mynos_freeMsg(&msg);
  return n;
}

/* the terminal settings of fds 0-2 (termios), kept here: consoled gets
   what it uses (line editing, echo, VMIN, VTIME) */
static struct termios tio;
static int tio_ready = 0;

static void tio_init(void)
{
  if (tio_ready) return;
  tio_ready = 1;
  memset(&tio, 0, sizeof(tio));
  tio.c_iflag = ICRNL;
  tio.c_oflag = OPOST | ONLCR;
  tio.c_cflag = CS8 | CREAD;
  tio.c_lflag = ICANON | ECHO | ECHOE | ISIG | IEXTEN;
  tio.c_cc[VMIN] = 1;
  tio.c_cc[VTIME] = 0;
  tio.c_cc[VEOF] = 4;
  tio.c_cc[VERASE] = 127;
  tio.c_cc[VINTR] = 3;
}

/* key releases asked for (mynos_consoleKeyReleases), scan codes
   (mynos_consoleKeyScancodes): raw mode only */
static int key_releases = 0, key_scancodes = 0;

/* set the console's mode: line editing and echo, Ctrl-C an interrupt or a
   character, and for raw reads VMIN and VTIME; -1 without a console */
/* output as written (termios without OPOST or ONLCR): CONSOLE_RAWOUT */
static int raw_output = 0;

static int console_mode(int canon, int echo, int isig, int vmin, int vtime)
{
  wire_writer w;
  if (service_port(console_name(), &console_cache) < 0) return -1;
  console_start(&w, CONSOLE_MODE);
  wire_put_int(&w, (canon ? CONSOLE_CANON : 0) | (echo ? CONSOLE_ECHO : 0)
               | (isig ? 0 : CONSOLE_NOSIG)
               | (!canon && key_releases ? CONSOLE_RELEASES : 0)
               | (!canon && key_scancodes ? CONSOLE_SCANCODES : 0)
               | (raw_output ? CONSOLE_RAWOUT : 0));
  wire_put_int(&w, vmin);
  wire_put_int(&w, vtime);
  if (console_simple(console_cache.port, &w) < 0) return -1;
  tio_init();
  if (canon) tio.c_lflag |= ICANON; else tio.c_lflag &= ~ICANON;
  if (echo) tio.c_lflag |= ECHO; else tio.c_lflag &= ~ECHO;
  if (isig) tio.c_lflag |= ISIG; else tio.c_lflag &= ~ISIG;
  tio.c_cc[VMIN] = vmin;
  tio.c_cc[VTIME] = vtime;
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

/* ioctl: the terminal requests on fds 0-2 (tcgetattr, tcsetattr, the
   window size), the rest to the kernel */
#define IOCTL_REQ int             /* as musl declares ioctl */

static int std_fd(int fd);
static int is_tty(int fd);
static int console_ready(void);

int ioctl(int fd, IOCTL_REQ req, ...)
{
  va_list ap;
  void * arg;
  va_start(ap, req);
  arg = va_arg(ap, void *);
  va_end(ap);
  if (SOCKET(fd) && (req == FIONBIO || req == FIONREAD)) {
    if (req == FIONREAD) { *(int *)arg = 0; return 0; }   /* not known */
    {
      int fl = __mynos_sock_ops->fcntl(fd, F_GETFL, 0);
      if (fl < 0) return -1;
      return __mynos_sock_ops->fcntl(fd, F_SETFL, *(int *)arg ? fl | O_NONBLOCK
                                                     : fl & ~O_NONBLOCK);
    }
  }
  if (fd >= 0 && fd <= 2 && std_fd(fd) != fd) {   /* redirected to a file */
    errno = ENOTTY;
    return -1;
  }
  if (((fd >= 0 && fd <= 2) || is_tty(fd)) && service_port(console_name(), &console_cache) >= 0) {
    switch (req) {
    case TCGETS:
      tio_init();
      memcpy(arg, &tio, sizeof(tio));
      return 0;
    case TCSETS: case TCSETSW: case TCSETSF: {
      const struct termios * t = arg;
      /* the console's interrupt is Ctrl-C (and Ctrl-Z stops): a program
         that chose other keys (GNU Emacs: C-g) gets every key as typed */
      int isig = (t->c_lflag & ISIG) && t->c_cc[VINTR] == 3;
      raw_output = !(t->c_oflag & OPOST) || !(t->c_oflag & ONLCR);
      if (console_mode((t->c_lflag & ICANON) != 0, (t->c_lflag & ECHO) != 0,
		       isig, t->c_cc[VMIN], t->c_cc[VTIME]) < 0) {
	errno = EIO;
	return -1;
      }
      tio_init();
      tio = *t;
      return 0;
    }
    case FIONREAD:
      /* what a read would get at once: the console says whether there is
         something, not how much (GNU Emacs asks, and takes a failure for
         its terminal gone) */
      *(int *)arg = console_ready() ? 1 : 0;
      return 0;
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
      if (console_request(console_cache.port, &ww, &rr, &msg) == 0) {
        int c = wire_get_int(&rr), rw = wire_get_int(&rr);
        if (!rr.error && c > 0 && rw > 0) { w->ws_col = c; w->ws_row = rw; }
        mynos_freeMsg(&msg);
      }
      return 0;
    }
    }
  }
  return result(sys3(NR_ioctl, fd, req, (long)arg));
}

/* ---- file services ---- */

int stat(const char * path, struct stat * st);

enum { MEMROFS, TMPFS, FATFS, NSERVICES };
static const char * service_name[NSERVICES] =
  { MEMROFS_SERVICE, TMPFS_SERVICE, FATFS_SERVICE };
static const char * service_mount[NSERVICES] =
  { "", TMPFS_MOUNT, FATFS_MOUNT };
static struct svc service_cache[NSERVICES] = { { -2, 0 }, { -2, 0 }, { -2, 0 } };

static int service(int s)
{
  return service_port(service_name[s], &service_cache[s]);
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

/* the current directory, absolute and clean ("/", "/disk/src"...). A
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

/* a path made absolute (against the current directory) and clean, without
   its leading "/"; -1 (errno set) if too long */
static int absolute(const char * path, char * out, int size)
{
  char full[2 * CWD_MAX];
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
  int n;
  cwd_init();
  n = strlen(cwd) + 1;
  if (!buf) {
    if (size == 0) size = n;
    if ((buf = malloc(size)) == NULL) { errno = ENOMEM; return NULL; }
  }
  if ((int)size < n) { errno = ERANGE; return NULL; }
  memcpy(buf, cwd, n);
  return buf;
}

int chdir(const char * path)
{
  char clean[CWD_MAX];
  struct stat st;
  if (absolute(path, clean, sizeof(clean)) < 0) return -1;
  if (stat(path, &st) < 0) return -1;
  if (!S_ISDIR(st.st_mode)) { errno = ENOTDIR; return -1; }
  cwd[0] = '/';
  strcpy(cwd + 1, clean);
  cwd_ready = 1;
  return 0;
}

/* where a path lives: the service, and the path inside it, in name
   (FS_NAMEMAX bytes; "" for its root). A relative path starts at the
   current directory. -1 (errno set) if too long. */
static int resolve(const char * path, char * name)
{
  char clean[CWD_MAX];
  int s;

  if (absolute(path, clean, sizeof(clean)) < 0) return -1;
  for (s = 1; s < NSERVICES; s++) {
    int n = strlen(service_mount[s]);
    if (!strncmp(clean, service_mount[s], n) &&
	(clean[n] == 0 || clean[n] == '/')) {
      const char * rest = clean[n] ? clean + n + 1 : clean + n;
      if (strlen(rest) >= FS_NAMEMAX) { errno = ENAMETOOLONG; return -1; }
      strcpy(name, rest);
      return s;
    }
  }
  if (strlen(clean) >= FS_NAMEMAX) { errno = ENAMETOOLONG; return -1; }
  strcpy(name, clean);
  return MEMROFS;
}

/* open files: service and its descriptor; used = 0 for a free slot */
/* each open file: its service, its descriptor there, and its path, made
   absolute (for mmap: pagerd opens it again) */
/* An open file. Unless it appends, its position is kept here (pos) as
   well as where its service has it (spos): a seek sends nothing, and the
   service is told the position before a read or a write only when they
   differ (a program that seeks before every small read, as GNU ld does,
   sent a request each time, ftell's too). Reads up to a request's most
   (stdio's refills) go through a block of the file kept here (cache: clen bytes from
   offset coff), refilled with one request and forgotten on a write; a
   file opened read only, in blocks (below). What another process writes
   into the bytes kept meanwhile is not seen until they are read again. */
static struct {
  int used, service, fd;
  char * path;
  int track;                    /* not appending: pos, spos, the cache */
  int ro;                       /* read only: the blocks below */
  int pipe;                     /* tmpfs's: no position, nothing kept */
  int dir;                      /* a directory: no descriptor of its service;
                                   fstat, close, and the *at functions' start */
  int tty;                      /* /dev/tty: the console, as 0 and 1 are */
  long long pos, spos, coff;
  int clen;
  char * cache;
} files[FD_MAX];

/* A file opened read only is read in aligned blocks of FS_IOMAX, the
   last BLOCKS of them kept (the least recently used goes; a file's go
   when it closes): a reader that jumps about (GNU ld in its archives)
   asks its service for each block once. */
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

static int file_slot(int fd)
{
  if (fd < FD_BASE || fd >= FD_BASE + FD_MAX || !files[fd - FD_BASE].used)
    return -1;
  return fd - FD_BASE;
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
  if (ret < 0) { errno = EIO; return -1; }
  wire_reader_init(r, (*msg)->start, (*msg)->size);
  if (wire_get_int(r) != 0) {              /* Error: its message */
    unsigned int len;
    const char * m = wire_get_string(r, &len);
    errno = r->error ? EIO : status_errno(error_status(m, len));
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

/* a request on a name (REMOVE, MKDIR, RMDIR): 0 or -1 with errno */
static int name_call(const char * path, int type)
{
  char name[FS_NAMEMAX];
  wire_writer w;
  int s;

  if ((s = resolve(path, name)) < 0) return -1;
  if (service(s) < 0) { errno = ENOENT; return -1; }
  if (!name[0]) { errno = s == MEMROFS ? EROFS : EBUSY; return -1; }
  fs_start(&w, type);
  wire_put_cstring(&w, name);
  return fs_simple(s, &w, 0) < 0 ? -1 : 0;
}

/* getrlimit: the descriptors a program may open, as MyNOS has them here
   (the kernel has no such call: musl's getrlimit got ENOSYS, and its
   sysconf(_SC_OPEN_MAX) an undefined limit). GNU ld's BFD keeps an
   eighth of them open and closes the rest; with no limit it kept all
   its inputs open and ran out (camlboy's 79 objects, mynos-ejb8). The
   main thread's stack: the kernel's 8 MB. The other limits: none. */
int getrlimit(int resource, struct rlimit * rl)
{
  if (!rl) { errno = EFAULT; return -1; }
  rl->rlim_cur = rl->rlim_max =
    resource == RLIMIT_NOFILE ? (rlim_t)(FD_MAX - 3) :
    resource == RLIMIT_STACK ? (rlim_t)MYNOS_STACK_BYTES : RLIM_INFINITY;
  return 0;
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

int open(const char * path, int flags, ...);

int close(int fd);

static void redir_close(void)
{
  int i;
  /* stdio's buffers first: atexit handlers run before the C library
     flushes them at exit, and a redirected stdout would lose what is still
     buffered (all of it but the first line, in a file) */
  fflush(NULL);
  for (i = 0; i < 3; i++)
    if (redirected[i] >= 0) { close(redirected[i]); redirected[i] = -1; }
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
    if (!v || !v[0]) continue;
    append = v[0] == '>' && v[1] == '>';
    if (append) v += 2;
    redir_opening = 1;
    if (i == 0)
      redirected[0] = open(v, O_RDONLY);
    else
      redirected[i] = open(v, O_WRONLY | O_CREAT |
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

/* fd, or the file standing for it when it is a redirected 0, 1 or 2 */
static int std_fd(int fd)
{
  if (fd < 0 || fd > 2) return fd;
  redir_init();
  return redirected[fd] >= 0 ? redirected[fd] : fd;
}

/* ---- waiting on several descriptors: poll, select (mynos-x8i) ---- */

/* whether a Read of the console would answer at once; a console that
   cannot say (an older one) is taken as ready: the read waits then */
static int console_ready(void)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int ready;
  console_start(&w, CONSOLE_READY);
  if (console_request(console_cache.port, &w, &r, &msg) < 0) return 1;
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
   to wait at most POLL_SLICE_MS, then the console again. */
int poll(struct pollfd * fds, nfds_t nfds, int timeout)
{
  long deadline = timeout > 0 ? now_ms() + timeout : 0;
  int sfd[POLL_MAX], sidx[POLL_MAX];
  short sev[POLL_MAX], srev[POLL_MAX];
  if (nfds > POLL_MAX) { errno = EINVAL; return -1; }
  for (;;) {
    int count = 0, nsock = 0, console = 0, i;
    long left = timeout < 0 ? -1 : timeout == 0 ? 0 : deadline - now_ms();
    if (left < -1) left = 0;
    for (i = 0; i < (int)nfds; i++) {
      int fd = fds[i].fd, f;
      short ev = 0;
      fds[i].revents = 0;
      if (fd < 0) continue;
      f = std_fd(fd);
      if (SOCKET(f)) {
        sfd[nsock] = f;
        sev[nsock] = fds[i].events;
        sidx[nsock++] = i;
        continue;
      }
      if ((f == 0 || is_tty(f)) && service_port(console_name(), &console_cache) >= 0) {
        console = 1;
        if ((fds[i].events & (POLLIN | POLLRDNORM)) && console_ready())
          ev = POLLIN | POLLRDNORM;
      } else if (f >= FD_BASE && file_slot(f) < 0)
        ev = POLLNVAL;
      else
        ev = POLLIN | POLLRDNORM | POLLOUT | POLLWRNORM;
      fds[i].revents = ev & (fds[i].events | POLLHUP | POLLERR | POLLNVAL);
      if (fds[i].revents) count++;
    }
    if (nsock) {
      long wait = count ? 0 : console ? (left < 0 || left > POLL_SLICE_MS
                                         ? POLL_SLICE_MS : left) : left;
      if (__mynos_sock_ops->poll(sfd, sev, nsock, (int)wait, srev) < 0) return -1;
      for (i = 0; i < nsock; i++) {
        fds[sidx[i]].revents = srev[i];
        if (srev[i]) count++;
      }
    }
    if (count || timeout == 0 || (timeout > 0 && now_ms() >= deadline))
      return count;
    if (!nsock) {                       /* the console, or nothing: wait */
      long nap = POLL_SLICE_MS;
      if (timeout > 0 && deadline - now_ms() < nap) nap = deadline - now_ms();
      if (!console && timeout > 0) nap = deadline - now_ms();
      if (nap > 0) mynos_sleep(nap * 1000);
    }
  }
}

int ppoll(struct pollfd * fds, nfds_t nfds, const struct timespec * ts,
          const sigset_t * mask)
{
  (void)mask;                           /* no signals are delivered */
  return poll(fds, nfds, ts ? (int)(ts->tv_sec * 1000 + (ts->tv_nsec + 999999) / 1000000) : -1);
}

/* select, over poll */
static int select_ms(int n, fd_set * rd, fd_set * wr, fd_set * ex, int ms)
{
  struct pollfd p[POLL_MAX];
  int i, k = 0, count = 0;
  if (n < 0 || n > FD_SETSIZE) { errno = EINVAL; return -1; }
  for (i = 0; i < n; i++) {
    short ev = 0;
    if (rd && FD_ISSET(i, rd)) ev |= POLLIN;
    if (wr && FD_ISSET(i, wr)) ev |= POLLOUT;
    if (ex && FD_ISSET(i, ex)) ev |= POLLPRI;
    if (!ev) continue;
    if (k == POLL_MAX) { errno = EINVAL; return -1; }
    p[k].fd = i;
    p[k].events = ev;
    k++;
  }
  if (poll(p, k, ms) < 0) return -1;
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
                   tv ? (int)(tv->tv_sec * 1000 + (tv->tv_usec + 999) / 1000) : -1);
}

int pselect(int n, fd_set * rd, fd_set * wr, fd_set * ex,
            const struct timespec * ts, const sigset_t * mask)
{
  (void)mask;
  return select_ms(n, rd, wr, ex,
                   ts ? (int)(ts->tv_sec * 1000 + (ts->tv_nsec + 999999) / 1000000) : -1);
}

/* fcntl: a socket's flags here (O_NONBLOCK); a file's of the services
   here too: no descriptor flags to keep (MyNOS's spawn passes none of
   them: FD_CLOEXEC is so already), its status flags as it was opened; the
   rest to the kernel, as musl's would (which has no fcntl: -ENOSYS) */
int fcntl(int fd, int cmd, ...)
{
  va_list ap;
  long arg;
  va_start(ap, cmd);
  arg = va_arg(ap, long);
  va_end(ap);
  if (SOCKET(fd)) return __mynos_sock_ops->fcntl(fd, cmd, arg);
  {
    int slot = file_slot(fd);
    if (slot >= 0)
      switch (cmd) {
      case F_GETFD: return FD_CLOEXEC;
      case F_SETFD: return 0;
      case F_GETFL:
        return files[slot].dir ? O_RDONLY | O_DIRECTORY
          : (files[slot].ro ? O_RDONLY : O_RDWR) | (files[slot].track ? 0 : O_APPEND);
      case F_SETFL: return 0;
      default: errno = EINVAL; return -1;
      }
  }
  if (cmd == F_SETFL) arg |= O_LARGEFILE;
  return result(sys3(NR_fcntl, fd, cmd, arg));
}

/* ---- the replaced functions ---- */

static void dir_stat(struct stat * st, int writable)
{
  memset(st, 0, sizeof(*st));
  st->st_mode = S_IFDIR | (writable ? 0755 : 0555);
  st->st_nlink = 2;
}

static int is_tty(int fd)
{
  int slot = file_slot(fd);
  return slot >= 0 && files[slot].tty;
}

/* /dev/tty's descriptor: a slot that is the console */
static int tty_open(void)
{
  int slot;
  if (service_port(console_name(), &console_cache) < 0) { errno = ENXIO; return -1; }
  for (slot = 0; slot < FD_MAX - 3 && files[slot].used; slot++)
    ;
  if (slot == FD_MAX - 3) { errno = EMFILE; return -1; }
  memset(&files[slot], 0, sizeof files[slot]);
  files[slot].used = 1;
  files[slot].tty = 1;
  files[slot].fd = -1;
  files[slot].path = strdup("/dev/tty");
  return FD_BASE + slot;
}

/* a directory's descriptor: a slot without a service's descriptor */
static int dir_open(int s, const char * path)
{
  char abs[CWD_MAX];
  int slot;
  /* its path from the root ("/" before absolute's, which has none): its
     listing (fdopendir) and the *at functions' paths, wherever the
     current directory is */
  abs[0] = '/';
  if (absolute(path, abs + 1, sizeof abs - 1) < 0) return -1;
  for (slot = 0; slot < FD_MAX - 3 && files[slot].used; slot++)
    ;
  if (slot == FD_MAX - 3) { errno = EMFILE; return -1; }
  memset(&files[slot], 0, sizeof files[slot]);
  files[slot].used = 1;
  files[slot].dir = 1;
  files[slot].service = s;
  files[slot].fd = -1;
  files[slot].path = strdup(abs);
  return FD_BASE + slot;
}

int open(const char * path, int flags, ...)
{
  char name[FS_NAMEMAX];
  wire_writer w;
  long long fd;
  int slot, mode = 0, s, f = 0, limit;

  if (flags & O_CREAT) {
    va_list ap;
    va_start(ap, flags);
    mode = va_arg(ap, int);
    va_end(ap);
  }

  /* the terminal of the program: the console (GNU Emacs opens it) */
  if (!strcmp(path, "/dev/tty")) return tty_open();
  if ((s = resolve(path, name)) < 0) return -1;
  if (service(s) < 0) {
    if (s == MEMROFS)    /* no filesystem: the kernel's own file */
      return result(sys3(NR_open, (long)path, flags, mode));
    errno = ENOENT;
    return -1;
  }
  /* (musl's O_ACCMODE has O_PATH in it: the two bits alone, O_PATH reads) */
  if ((flags & 3) != O_RDONLY) f |= FS_O_WRITE;
  /* a directory, opened to read: a descriptor of its own, as POSIX has
     them (O_DIRECTORY, O_PATH: GNU Emacs asks so whether it is one) */
  if (!name[0]) return (f & FS_O_WRITE) ? (errno = EISDIR, -1) : dir_open(s, path);
  if (flags & O_CREAT)  f |= FS_O_CREAT;
  if (flags & O_TRUNC)  f |= FS_O_TRUNC;
  if (flags & O_APPEND) f |= FS_O_APPEND;
  if ((flags & (O_CREAT | O_EXCL)) == (O_CREAT | O_EXCL)) f |= FS_O_EXCL;
  if (s == TMPFS) f |= FS_O_PIPE;       /* we know them */
  fs_start(&w, FS_OPEN);
  wire_put_cstring(&w, name);
  wire_put_int(&w, f);
  if ((fd = fs_simple(s, &w, 1)) < 0) {
    if (s == MEMROFS && errno == ENOENT && !strcmp(name, KERNEL_BYTECODE))
      return result(sys3(NR_open, (long)path, flags, 0));
    if (errno == EISDIR && !(f & FS_O_WRITE)) return dir_open(s, path);
    return -1;
  }
  if (flags & O_DIRECTORY) {            /* a file, not what was asked */
    fs_start(&w, FS_CLOSE);
    wire_put_int(&w, fd);
    fs_simple(s, &w, 0);
    errno = ENOTDIR;
    return -1;
  }
  limit = redir_opening ? FD_MAX : FD_MAX - 3;
  for (slot = 0; slot < limit && files[slot].used; slot++)
    ;
  if (slot == limit) {
    fs_start(&w, FS_CLOSE);
    wire_put_int(&w, fd);
    fs_simple(s, &w, 0);
    errno = EMFILE;
    return -1;
  }
  files[slot].used = 1;
  files[slot].dir = 0;
  files[slot].tty = 0;
  files[slot].service = s;
  files[slot].fd = (int)fd;
  files[slot].path = NULL;
  files[slot].pipe = s == TMPFS && fd >= FS_PIPE_FD;
  files[slot].track = !(flags & O_APPEND) && !files[slot].pipe;
  files[slot].ro = (flags & 3) == O_RDONLY;
  files[slot].pos = files[slot].spos = files[slot].coff = 0;
  files[slot].clen = 0;
  files[slot].cache = NULL;
  if (path[0] == '/') files[slot].path = strdup(path);
  else {
    char cwd[CWD_MAX];
    if (getcwd(cwd, sizeof cwd) != NULL && (files[slot].path = malloc(strlen(cwd) + strlen(path) + 2)))
      sprintf(files[slot].path, "%s%s%s", cwd, cwd[strlen(cwd) - 1] == '/' ? "" : "/", path);
  }
  return FD_BASE + slot;
}

int close(int fd)
{
  int slot;

  if (fd >= 0 && fd <= 2 && std_fd(fd) != fd) {
    int f = redirected[fd];
    redirected[fd] = -1;
    return close(f);
  }
  if (SOCKET(fd)) return __mynos_sock_ops->close(fd);
  slot = file_slot(fd);

  if (CLOSED(fd, slot)) { errno = EBADF; return -1; }
  if (slot < 0) return result(sys3(NR_close, fd, 0, 0));
  files[slot].used = 0;
  free(files[slot].path);
  files[slot].path = NULL;
  if (files[slot].dir || files[slot].tty) return 0;   /* nothing open in a service */
  free(files[slot].cache);
  files[slot].cache = NULL;
  files[slot].clen = 0;
  if (files[slot].ro && blocks_ready) {
    int b;
    pthread_mutex_lock(&blocks_lock);
    for (b = 0; b < BLOCKS; b++) if (blocks[b].slot == slot) blocks[b].slot = -1;
    pthread_mutex_unlock(&blocks_lock);
  }
  {
    wire_writer w;
    fs_start(&w, FS_CLOSE);
    wire_put_int(&w, files[slot].fd);
    return fs_simple(files[slot].service, &w, 0) < 0 ? -1 : 0;
  }
}

/* one Read request: up to FS_IOMAX bytes */
static ssize_t fs_read(int slot, char * buf, size_t count)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  const char * data;
  unsigned int n;

  fs_start(&w, FS_READ);
  wire_put_int(&w, files[slot].fd);
  wire_put_int(&w, count > FS_IOMAX ? FS_IOMAX : count);
  if (fs_request(files[slot].service, &w, &r, &msg) < 0) return -1;
  data = wire_get_string(&r, &n);
  if (r.error) { mynos_freeMsg(&msg); errno = EIO; return -1; }
  if (n > count) n = count;
  memcpy(buf, data, n);
  mynos_freeMsg(&msg);
  return n;
}

/* the service told the position we have, if it has another */
static int sync_pos(int slot)
{
  wire_writer w;
  long long r;
  if (files[slot].spos == files[slot].pos) return 0;
  fs_start(&w, FS_SEEK);
  wire_put_int(&w, files[slot].fd);
  wire_put_int(&w, files[slot].pos);
  wire_put_int(&w, SEEK_SET);
  if ((r = fs_simple(files[slot].service, &w, 1)) < 0) return -1;
  files[slot].spos = r;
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
  if (sync_pos(slot) < 0) return NULL;
  if ((n = fs_read(slot, blocks[victim].data, FS_IOMAX)) < 0) return NULL;
  files[slot].spos += n;
  blocks[victim].slot = slot;
  blocks[victim].idx = idx;
  blocks[victim].len = n;
  blocks[victim].used = ++block_clock;
  return &blocks[victim];
}

/* a read-only file's read: through its blocks */
static ssize_t blocks_read(int slot, char * buf, size_t count)
{
  size_t done = 0;
  while (done < count) {
    long long pos = files[slot].pos, idx = pos / FS_IOMAX;
    int off = (int)(pos - idx * FS_IOMAX), n;
    struct block * k = file_block(slot, idx);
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

/* a read at our position: from the cached block, or the service's */
static ssize_t tracked_read(int slot, char * buf, size_t count)
{
  size_t done = 0;
  while (done < count) {
    long long end = files[slot].coff + files[slot].clen;
    ssize_t n;
    if (files[slot].clen && files[slot].pos >= files[slot].coff && files[slot].pos < end) {
      n = end - files[slot].pos < (long long)(count - done) ? end - files[slot].pos : (long long)(count - done);
      memcpy(buf + done, files[slot].cache + (files[slot].pos - files[slot].coff), n);
      files[slot].pos += n;
      done += n;
      continue;
    }
    if (sync_pos(slot) < 0) return done ? (ssize_t)done : -1;
    if (count - done <= FS_IOMAX &&     /* (stdio's refills are FS_IOMAX) */
        (files[slot].cache || (files[slot].cache = malloc(FS_IOMAX)))) {
      n = fs_read(slot, files[slot].cache, FS_IOMAX);   /* the block */
      if (n < 0) return done ? (ssize_t)done : -1;
      files[slot].spos += n;
      if (n == 0) break;
      files[slot].coff = files[slot].pos;
      files[slot].clen = n;
      continue;
    }
    n = fs_read(slot, buf + done, count - done);        /* a large read */
    if (n < 0) return done ? (ssize_t)done : -1;
    files[slot].spos += n;
    files[slot].pos += n;
    if (n == 0) break;
    done += n;
  }
  return done;
}

ssize_t read(int fd, void * buf, size_t count)
{
  size_t done = 0;
  int slot;

  fd = std_fd(fd);
  if (SOCKET(fd)) return __mynos_sock_ops->read(fd, buf, count);
  if ((fd == 0 || is_tty(fd)) && service_port(console_name(), &console_cache) >= 0)
    return console_read(console_cache.port, buf, count);
  slot = file_slot(fd);
  if (CLOSED(fd, slot)) { errno = EBADF; return -1; }
  if (slot < 0) return result(sys3(NR_read, fd, (long)buf, count));
  if (files[slot].dir) { errno = EISDIR; return -1; }

  if (files[slot].track && files[slot].ro) {
    ssize_t r;
    pthread_mutex_lock(&blocks_lock);
    r = blocks_read(slot, buf, count);
    pthread_mutex_unlock(&blocks_lock);
    return r;
  }
  if (files[slot].track) return tracked_read(slot, buf, count);
  if (files[slot].pipe) return count ? fs_read(slot, buf, count) : 0;   /* what there is */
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
static ssize_t fs_write(int slot, const char * buf, size_t count)
{
  wire_writer w;
  fs_start(&w, FS_WRITE);
  wire_put_int(&w, files[slot].fd);
  wire_put_string(&w, buf, count > FS_IOMAX ? FS_IOMAX : count);
  return fs_simple(files[slot].service, &w, 1);
}

ssize_t write(int fd, const void * buf, size_t count)
{
  size_t done = 0;
  int slot, std = fd >= 0 && fd <= 2;

  fd = std_fd(fd);
  if (SOCKET(fd)) return __mynos_sock_ops->write(fd, buf, count);
  slot = file_slot(fd);

  if (((slot < 0 && (fd == 1 || fd == 2) && console_owns_output()) || is_tty(fd)) &&
      service_port(console_name(), &console_cache) >= 0)
    return console_write(console_cache.port, buf, count);
  if (CLOSED(fd, slot)) { errno = EBADF; return -1; }
  if (slot < 0) return result(sys3(NR_write, fd, (long)buf, count));
  if (files[slot].track) {
    files[slot].clen = 0;               /* the cached block forgotten */
    if (sync_pos(slot) < 0) return -1;
  }
  while (done < count) {
    ssize_t n = fs_write(slot, (const char *)buf + done, count - done);
    /* its output goes to a pipe nobody reads (yes | head -1): the program
       ends, as SIGPIPE ends it elsewhere */
    if (n < 0 && errno == EPIPE && std) _exit(128 + 13);
    if (n < 0) break;
    if (n == 0) break;
    done += n;
  }
  if (files[slot].track) files[slot].pos = files[slot].spos += done;
  if (done == 0 && count) return -1;
  return done;
}

off_t lseek(int fd, off_t offset, int whence)
{
  wire_writer w;
  int slot;

  fd = std_fd(fd);
  if (SOCKET(fd)) { errno = ESPIPE; return -1; }
  slot = file_slot(fd);

  if (CLOSED(fd, slot)) { errno = EBADF; return -1; }
  if (slot < 0) return result(sys3(NR_lseek, fd, (long)offset, whence));
  if (files[slot].pipe || files[slot].tty) { errno = ESPIPE; return -1; }
  if (files[slot].dir) return 0;
  if (files[slot].track && (whence == SEEK_SET || whence == SEEK_CUR)) {
    long long p = whence == SEEK_SET ? offset : files[slot].pos + offset;
    if (p < 0) { errno = EINVAL; return -1; }
    return files[slot].pos = p;         /* the service told before a read or a write */
  }
  fs_start(&w, FS_SEEK);
  wire_put_int(&w, files[slot].fd);
  wire_put_int(&w, offset);
  wire_put_int(&w, whence);
  {
    long long r = fs_simple(files[slot].service, &w, 1);
    if (r >= 0 && files[slot].track) files[slot].pos = files[slot].spos = r;
    return r;
  }
}

int unlink(const char * path)
{
  return name_call(path, FS_REMOVE);
}

/* rename: within one service */
int rename(const char * from, const char * to)
{
  char name[FS_NAMEMAX], newname[FS_NAMEMAX];
  wire_writer w;
  int s, s2;

  if ((s = resolve(from, name)) < 0 || (s2 = resolve(to, newname)) < 0)
    return -1;
  if (s != s2) { errno = EXDEV; return -1; }
  if (service(s) < 0) { errno = ENOENT; return -1; }
  if (!name[0] || !newname[0]) { errno = EBUSY; return -1; }
  fs_start(&w, FS_RENAME);
  wire_put_cstring(&w, name);
  wire_put_cstring(&w, newname);
  return fs_simple(s, &w, 0) < 0 ? -1 : 0;
}

/* mkdir: what exists already is EEXIST, before anything else, as on
   Linux: a service's root (/disk, /tmp, /: their services would answer
   EBUSY or EROFS) and what the RAM disk holds (EROFS). A program that
   makes each folder of a path in turn, ignoring EEXIST (ScummVM's
   $HOME/.config/scummvm), stopped at /disk. */
int mkdir(const char * path, mode_t mode)
{
  struct stat st;

  (void)mode;
  if (stat(path, &st) == 0) { errno = EEXIST; return -1; }
  return name_call(path, FS_MKDIR);
}

int rmdir(const char * path)
{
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

int fstat(int fd, struct stat * st)
{
  int slot;
  fd = std_fd(fd);
  if (SOCKET(fd)) return __mynos_sock_ops->fstat(fd, st);
  slot = file_slot(fd);
  memset(st, 0, sizeof(*st));
  if ((slot < 0 && fd >= 0 && fd <= 2) || is_tty(fd)) {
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
    if (files[slot].dir) {
      dir_stat(st, files[slot].service != MEMROFS);
      return 0;
    }
    if (files[slot].pipe) {
      st->st_mode = S_IFIFO | 0600;
      st->st_nlink = 1;
      st->st_blksize = 4096;
      return 0;
    }
    cur = lseek(fd, 0, SEEK_CUR);
    size = lseek(fd, 0, SEEK_END);
    if (cur < 0 || size < 0) return -1;
    lseek(fd, cur, SEEK_SET);
    st->st_mode = S_IFREG | (files[slot].service == MEMROFS ? 0444 : 0644);
    st->st_nlink = 1;
    st->st_size = size;
    st->st_blksize = 4096;
    st->st_blocks = (size + 511) / 512;
    return 0;
  }
}


int stat(const char * path, struct stat * st)
{
  char name[FS_NAMEMAX];
  int fd, ret, s;

  if ((s = resolve(path, name)) < 0) return -1;
  if (!name[0] && service(s) >= 0) {   /* a service's root */
    dir_stat(st, s != MEMROFS);
    return 0;
  }
  fd = open(path, O_RDONLY);
  if (fd < 0) {
    if (errno == EISDIR) {             /* a directory inside a service */
      dir_stat(st, s != MEMROFS);
      return 0;
    }
    return -1;
  }
  ret = fstat(fd, st);
  close(fd);
  return ret;
}

int lstat(const char * path, struct stat * st)
{
  return stat(path, st);
}

/* access: MyNOS has no users and no permissions. A file can be read if it
   exists, and run (spawn decides, there is no execute bit); it can be
   written unless its service is read only, as stat's modes say (the RAM
   disk's 0444 and 0555): EROFS, as Linux on a read-only mount. musl's
   would make a call the kernel does not have (access, faccessat on
   AArch64): ENOSYS, and programs that ask (ScummVM's files) take every
   file for unreadable. */
int access(const char * path, int mode)
{
  struct stat st;

  if (mode & ~(R_OK | W_OK | X_OK)) { errno = EINVAL; return -1; }
  if (stat(path, &st) < 0) return -1;
  if ((mode & W_OK) && !(st.st_mode & S_IWUSR)) { errno = EROFS; return -1; }
  return 0;
}

/* The *at functions: the plain ones, a relative path taken from the
   directory dirfd (one open: its path) or the current one. musl's make
   calls the kernel does not have; gnulib's programs use them (GNU Emacs). */
static const char * at(int dirfd, const char * path, char * buf)
{
  int slot;
  if (dirfd == AT_FDCWD || path[0] == '/') return path;
  slot = file_slot(dirfd);
  if (slot < 0 || !files[slot].path) { errno = EBADF; return NULL; }
  if (!files[slot].dir) { errno = ENOTDIR; return NULL; }
  if (snprintf(buf, CWD_MAX, "%s/%s", files[slot].path, path) >= CWD_MAX) {
    errno = ENAMETOOLONG;
    return NULL;
  }
  return buf;
}

int openat(int dirfd, const char * path, int flags, ...)
{
  int mode = 0;
  if (flags & O_CREAT) {
    va_list ap;
    va_start(ap, flags);
    mode = va_arg(ap, int);
    va_end(ap);
  }
  char buf[CWD_MAX];
  if (!(path = at(dirfd, path, buf))) return -1;
  return open(path, flags, mode);
}

int fstatat(int dirfd, const char * path, struct stat * st, int flags)
{
  char buf[CWD_MAX];
  if ((flags & AT_EMPTY_PATH) && !path[0]) return fstat(dirfd, st);
  if (!(path = at(dirfd, path, buf))) return -1;
  return (flags & AT_SYMLINK_NOFOLLOW) ? lstat(path, st) : stat(path, st);
}

int mkdirat(int dirfd, const char * path, mode_t mode)
{
  char buf[CWD_MAX];
  if (!(path = at(dirfd, path, buf))) return -1;
  return mkdir(path, mode);
}

int unlinkat(int dirfd, const char * path, int flags)
{
  char buf[CWD_MAX];
  if (!(path = at(dirfd, path, buf))) return -1;
  return (flags & AT_REMOVEDIR) ? rmdir(path) : unlink(path);
}

int renameat(int olddirfd, const char * from, int newdirfd, const char * to)
{
  char b1[CWD_MAX], b2[CWD_MAX];
  if (!(from = at(olddirfd, from, b1)) || !(to = at(newdirfd, to, b2))) return -1;
  return rename(from, to);
}

/* faccessat: access, for a path from the current directory or absolute
   (no directory descriptors: ENOTSUP); musl's makes a call the kernel does
   not have (GNU Emacs looks for its Lisp with it) */
int faccessat(int dirfd, const char * path, int mode, int flags)
{
  char buf[CWD_MAX];
  (void)flags;                 /* AT_EACCESS, AT_SYMLINK_NOFOLLOW: the same here */
  if (!(path = at(dirfd, path, buf))) return -1;
  return access(path, mode);
}


/* MyNOS has no users and no permissions (access): a mode or an owner is
   accepted, and changes nothing, for a file that is there (GNU Emacs sets
   a file's modes after it saves it) */
int chmod(const char * path, mode_t mode)
{
  struct stat st;
  (void)mode;
  return stat(path, &st);
}

int fchmod(int fd, mode_t mode)
{
  struct stat st;
  (void)mode;
  return fstat(fd, &st);
}

int fchmodat(int dirfd, const char * path, mode_t mode, int flags)
{
  char buf[CWD_MAX];
  (void)flags;
  if (!(path = at(dirfd, path, buf))) return -1;
  return chmod(path, mode);
}

int chown(const char * path, uid_t owner, gid_t group)
{
  struct stat st;
  (void)owner; (void)group;
  return stat(path, &st);
}

int fchown(int fd, uid_t owner, gid_t group)
{
  struct stat st;
  (void)owner; (void)group;
  return fstat(fd, &st);
}

/* MyNOS's files have no symbolic links: a file that is there is not one */
ssize_t readlink(const char * path, char * buf, size_t size)
{
  struct stat st;
  (void)buf; (void)size;
  if (lstat(path, &st) < 0) return -1;
  errno = EINVAL;
  return -1;
}

ssize_t readlinkat(int dirfd, const char * path, char * buf, size_t size)
{
  char b[CWD_MAX];
  if (!(path = at(dirfd, path, b))) return -1;
  return readlink(path, buf, size);
}

/* ---- directories ---- */

struct __dirstream {
  int service;
  char name[FS_NAMEMAX];   /* the directory inside the service */
  int index;               /* next entry to list */
  int mounts_listed;       /* "/" also lists the mount points, after */
  int loaded;              /* the entries came (one List request) */
  int count;
  char * names;            /* count names, each with its final 0 */
  char * dirs;             /* count flags: a directory */
  int fd;                  /* fdopendir's: closed with it (-1: none) */
  struct dirent entry;
};

DIR * opendir(const char * path)
{
  char name[FS_NAMEMAX];
  int s;
  DIR * d;

  if ((s = resolve(path, name)) < 0) return NULL;
  if (service(s) < 0) {
    errno = s == MEMROFS ? ENOSYS : ENOENT;
    return NULL;
  }
  if (name[0]) {
    struct stat st;
    if (stat(path, &st) < 0) return NULL;
    if (!S_ISDIR(st.st_mode)) { errno = ENOTDIR; return NULL; }
  }
  if ((d = calloc(1, sizeof(*d))) == NULL) { errno = ENOMEM; return NULL; }
  d->service = s;
  d->fd = -1;
  strcpy(d->name, name);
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
  d->entry.d_type = is_dir ? DT_DIR : DT_REG;
#else
  (void)is_dir;
#endif
  return &d->entry;
}

/* the root of memrofs also shows the mount points of the other services */
static struct dirent * next_mount(DIR * d)
{
  while (d->mounts_listed < NSERVICES - 1) {
    int s = ++d->mounts_listed;
    if (service(s) >= 0)
      return dir_entry(d, service_mount[s], strlen(service_mount[s]), 1);
  }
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
    d->dirs[i] = size == -1;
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
  if (!d->loaded && dir_load(d) < 0) return NULL;
  if (d->index >= d->count) {             /* the end: errno unchanged */
    if (d->service == MEMROFS && !d->name[0]) return next_mount(d);
    return NULL;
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

/* a directory's descriptor (open, O_DIRECTORY) listed: its path's; the
   descriptor is the DIR's from then on, closed by closedir (POSIX). musl's
   reads the kernel's directory, which MyNOS's files are not */
DIR * fdopendir(int fd)
{
  int slot = file_slot(fd);
  DIR * d;
  if (slot < 0) { errno = EBADF; return NULL; }
  if (!files[slot].dir || !files[slot].path) { errno = ENOTDIR; return NULL; }
  if (!(d = opendir(files[slot].path))) return NULL;
  d->fd = fd;
  return d;
}

int dirfd(DIR * d)
{
  if (d->fd < 0) { errno = ENOTSUP; return -1; }
  return d->fd;
}

int closedir(DIR * d)
{
  if (d->fd >= 0) close(d->fd);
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

#define PAGER_PROTOCOL "pager/1"
#define PAGER_MAPS 64
static struct svc pager_cache = { -2, 0 };
static struct { char * at; size_t len; long page; } pmaps[PAGER_MAPS];

/* a pager/1 request: on Ok, r reads its value (the caller frees *msg) */
static int pager_request(wire_writer * w, wire_reader * r, mynos_msg_t ** msg)
{
  int port = service_port("pager", &pager_cache), ret;
  if (w->error || port < 0) { wire_writer_free(w); errno = port < 0 ? ENODEV : ENOMEM; return -1; }
  ret = call(port, w->buf, w->len, msg, NULL);
  wire_writer_free(w);
  if (ret < 0) { errno = EIO; return -1; }
  wire_reader_init(r, (*msg)->start, (*msg)->size);
  if (wire_get_int(r) != 0) { mynos_freeMsg(msg); errno = EINVAL; return -1; }
  return 0;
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
  for (i = 0; i < PAGER_MAPS; i++)
    if (pmaps[i].at != NULL && (const char *)a >= pmaps[i].at && (const char *)a < pmaps[i].at + pmaps[i].len)
      return i;
  return -1;
}

void * mmap(void * addr, size_t len, int prot, int flags, int fd, off_t off)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int slot, i, mode;
  long page, length;
  if ((flags & MAP_ANONYMOUS) || fd < 0) return __mmap(addr, len, prot, flags, fd, off);
  if (fd < FD_BASE || fd >= FD_BASE + FD_MAX || !files[fd - FD_BASE].used) { errno = EBADF; return MAP_FAILED; }
  slot = fd - FD_BASE;
  if (files[slot].path == NULL || len == 0 || (off & 4095)) { errno = EINVAL; return MAP_FAILED; }
  for (i = 0; i < PAGER_MAPS && pmaps[i].at != NULL; i++) ;
  if (i == PAGER_MAPS) { errno = ENOMEM; return MAP_FAILED; }
  mode = !(prot & PROT_WRITE) ? 0 : (flags & MAP_SHARED) ? 1 : 2;
  wire_writer_init(&w);
  wire_put_cstring(&w, PAGER_PROTOCOL);
  wire_put_int(&w, 0);                               /* map */
  wire_put_cstring(&w, files[slot].path);
  wire_put_int(&w, off);
  wire_put_int(&w, len);
  wire_put_int(&w, mode);
  if (pager_request(&w, &r, &msg) < 0) return MAP_FAILED;
  page = wire_get_int(&r);
  length = wire_get_int(&r);
  mynos_freeMsg(&msg);
  if (r.error) { errno = EIO; return MAP_FAILED; }
  (void)length;          /* the file may be shorter: the pages past it fault */
  pmaps[i].at = (char *)((unsigned long)page << 12);
  pmaps[i].len = len;
  pmaps[i].page = page;
  return pmaps[i].at;
}

int munmap(void * addr, size_t len)
{
  int i = pager_map_of(addr);
  if (i >= 0) {
    pager_page_call(1, pmaps[i].page);               /* unmap: written back first */
    addr = pmaps[i].at;
    len = pmaps[i].len;
    pmaps[i].at = NULL;
  }
  return __munmap(addr, len);
}

int msync(void * addr, size_t len, int flags)
{
  int i = pager_map_of(addr);
  (void)len; (void)flags;
  if (i < 0) return 0;                              /* memory of the kernel's */
  return pager_page_call(4, pmaps[i].page);         /* sync */
}

