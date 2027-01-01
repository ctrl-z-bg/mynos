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
 * stdio over libmynos (mynos-d6k). musl's FILE functions do their I/O
 * through five internal functions that make Linux system calls directly
 * (readv, writev, close, lseek, ioctl), and fopen opens with the raw open
 * call: that bypassed libmynos, where files and consoles are services. So
 * fopen opened the kernel's one built-in file, fgets(stdin) failed (no
 * readv), and printf in a terminal window went to the text screen.
 *
 * These are those five functions and fopen, on libmynos's open, read,
 * write, lseek, close and ioctl. They replace musl's at link time: mynos.mk
 * names them with -u, so the linker takes them from libmynos, which comes
 * before the C library. musl itself is unchanged.
 *
 * struct mynos_file is musl 1.2.5's struct _IO_FILE
 * (src/internal/stdio_impl.h, MIT licence), field for field: it must
 * follow the musl the container builds with (tests/stdio checks it).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <mynos_fs.h>

#define F_EOF 16
#define F_PERM 1
#define F_NOWR 8
#define F_ERR 32
#define F_SVB 64

struct mynos_file {
  unsigned flags;
  unsigned char *rpos, *rend;
  int (*close)(FILE *);
  unsigned char *wend, *wpos;
  unsigned char *mustbezero_1;
  unsigned char *wbase;
  size_t (*read)(FILE *, unsigned char *, size_t);
  size_t (*write)(FILE *, const unsigned char *, size_t);
  off_t (*seek)(FILE *, off_t, int);
  unsigned char *buf;
  size_t buf_size;
  FILE *prev, *next;
  int fd;
  int pipe_pid;
  long lockcount;
  int mode;
  volatile int lock;
  int lbf;
  void *cookie;
  off_t off;
  char *getln_buf;
  void *mustbezero_2;
  unsigned char *shend;
  off_t shlim, shcnt;
  FILE *prev_locked, *next_locked;
  struct __locale_struct *locale;
};

#define F(f) ((struct mynos_file *)(f))

size_t __stdio_write(FILE *, const unsigned char *, size_t);

/* A file opened by fopen gets a buffer of FS_IOMAX (16 KB, the most one
   Read or Write request carries) instead of musl's 1 KB: each refill or
   flush is a request to the file's service, and a program reading or
   writing in small pieces (GNU ld, as) made thousands. The buffer is in
   the FILE's cookie (unused by FILEs on a descriptor), freed when it
   closes; reads and writes smaller than it go through it. Terminals and
   the standard streams keep musl's way. FILEs on a regular file that
   fopen did not make get it at their first read or write (grow). */
#define FILE_BUF (FS_IOMAX + 8)          /* (musl keeps 8 bytes for ungetc) */
static unsigned char looked;            /* a cookie: looked at, no bigger buffer */
#define BIG(f) ((f)->cookie != NULL && (f)->cookie != &looked)

/* the bigger buffer for a FILE that fdopen made on a regular file (wineserver
   saves its 3 MB registry so: through musl's 1 KB, 3100 requests and 730 ms,
   mynos-m3mx.36), tmpfile's, stdout redirected to a file: at its first read
   or write, once. Not for a FILE given its own buffer or mode (setvbuf:
   F_SVB), an unbuffered or line-buffered one, a terminal, a pipe, a socket.
   Nothing is buffered then: the old buffer (musl's, in the FILE) is left. */
static void grow(struct mynos_file * f)
{
  struct stat st;
  unsigned char * b;
  if (f->cookie || (f->flags & F_SVB) || f->buf_size == 0 || f->lbf >= 0) return;
  f->cookie = &looked;
  if (fstat(f->fd, &st) || !S_ISREG(st.st_mode) || !(b = malloc(FILE_BUF))) return;
  f->cookie = b;
  f->buf = b + 8;
  f->buf_size = FILE_BUF - 8;
}

/* read: as musl's, which fills the caller's buffer and the FILE's in one
   readv; here one read, into the caller's buffer when it wants more than
   a byte (a second read could wait for a line that is not coming), else
   into the FILE's buffer */
size_t __stdio_read(FILE * ff, unsigned char * buf, size_t len)
{
  struct mynos_file * f = F(ff);
  size_t first;
  ssize_t cnt;

  if (f->rpos == f->rend) grow(f);
  first = len - !!f->buf_size;

  if (BIG(f) && len < f->buf_size) {   /* a file: its buffer refilled at once */
    size_t n;
    cnt = read(f->fd, f->buf, f->buf_size);
    if (cnt <= 0) {
      f->flags |= cnt ? F_ERR : F_EOF;
      return 0;
    }
    n = (size_t)cnt < len ? (size_t)cnt : len;
    memcpy(buf, f->buf, n);
    f->rpos = f->buf + n;
    f->rend = f->buf + cnt;
    return n;
  }
  if (first) {
    cnt = read(f->fd, buf, first);
    if (cnt <= 0) {
      f->flags |= cnt ? F_ERR : F_EOF;
      return 0;
    }
    return cnt;
  }
  cnt = read(f->fd, f->buf, f->buf_size);
  if (cnt <= 0) {
    f->flags |= cnt ? F_ERR : F_EOF;
    return 0;
  }
  f->rpos = f->buf;
  f->rend = f->buf + cnt;
  buf[len - 1] = *f->rpos++;
  return len;
}

static int write_all(int fd, const unsigned char * p, size_t n)
{
  while (n > 0) {
    ssize_t w = write(fd, p, n);
    if (w <= 0) return -1;
    p += w;
    n -= w;
  }
  return 0;
}

/* write: what is buffered, then the caller's bytes */
size_t __stdio_write(FILE * ff, const unsigned char * buf, size_t len)
{
  struct mynos_file * f = F(ff);
  size_t buffered = f->wpos - f->wbase;
  int bad, keep;
  if (!f->cookie) {                         /* the first time: a bigger buffer? */
    unsigned char * old = f->wbase;
    grow(f);
    /* (what musl's held moved into it; not at a flush, len 0: musl drops
       the buffer's pointers after it, and the bytes are written now) */
    if (BIG(f) && len) {
      if (buffered) memcpy(f->buf, old, buffered);
      f->wbase = f->buf;
      f->wpos = f->buf + buffered;
      f->wend = f->buf + f->buf_size;
      if (buffered + len < f->buf_size) {
        memcpy(f->wpos, buf, len);
        f->wpos += len;
        return len;
      }
    }
  }
  bad = (buffered && write_all(f->fd, f->wbase, buffered) < 0);
  keep = BIG(f) && len < f->buf_size;       /* a file: small writes wait */
  if (!bad && len && !keep) bad = write_all(f->fd, buf, len) < 0;
  if (bad) {
    f->wpos = f->wbase = f->wend = 0;
    f->flags |= F_ERR;
    return 0;
  }
  f->wend = f->buf + f->buf_size;
  f->wpos = f->wbase = f->buf;
  if (keep && len) {
    memcpy(f->buf, buf, len);
    f->wpos += len;
  }
  return len;
}

/* stdout: line-buffered on a terminal, fully buffered when redirected */
size_t __stdout_write(FILE * ff, const unsigned char * buf, size_t len)
{
  struct mynos_file * f = F(ff);
  struct winsize wsz;
  int e = errno;
  f->write = __stdio_write;
  if (!(f->flags & F_SVB) && ioctl(f->fd, TIOCGWINSZ, &wsz))
    f->lbf = -1;
  errno = e;
  return __stdio_write(ff, buf, len);
}

off_t __stdio_seek(FILE * f, off_t off, int whence)
{
  return lseek(F(f)->fd, off, whence);
}

int __stdio_close(FILE * f)
{
  int r = close(F(f)->fd);
  if (BIG(F(f))) free(F(f)->cookie);    /* the bigger buffer: fclose has flushed */
  F(f)->cookie = NULL;
  return r;
}

/* musl's fdopen makes Linux's fcntl itself for "e" (close-on-exec) and
   "a" (append), and MyNOS's kernel has none (its "syscall 72" lines,
   mynos-7wqy.8): fopen does them with libmynos's, then gives musl's
   fdopen the mode without them ("a": its file opened with O_APPEND,
   which libmynos's writes keep) */
static FILE * fdopen_here(int fd, const char * mode)
{
  char m[8];
  size_t i, k = 0;
  if (strchr(mode, 'e')) fcntl(fd, F_SETFD, FD_CLOEXEC);
  for (i = 0; mode[i] && k < sizeof m - 1; i++)
    if (mode[i] != 'e') m[k++] = mode[i];
  m[k] = 0;
  if (*m == 'a') m[0] = 'w';
  return fdopen(fd, m);
}

/* fopen: libmynos's open, then fdopen */
FILE * fopen(const char * restrict name, const char * restrict mode)
{
  if (!name) { errno = EFAULT; return NULL; }   /* (a NULL path, as Linux: EFAULT) */
  int flags, fd, tty, e;
  FILE * f;
  if (!strchr("rwa", *mode)) {
    errno = EINVAL;
    return 0;
  }
  flags = strchr(mode, '+') ? O_RDWR : *mode == 'r' ? O_RDONLY : O_WRONLY;
  if (*mode != 'r') flags |= O_CREAT;
  if (*mode == 'w') flags |= O_TRUNC;
  if (*mode == 'a') flags |= O_APPEND;
  if (strchr(mode, 'x')) flags |= O_EXCL;
  if ((fd = open(name, flags, 0666)) < 0) return 0;
  if ((f = fdopen_here(fd, mode)) == NULL) {
    close(fd);
    return 0;
  }
  e = errno;
  tty = isatty(fd);
  errno = e;                            /* (not a terminal: no error of the caller's) */
  if (!tty) {                           /* a file: a bigger buffer */
    unsigned char * b = malloc(FILE_BUF);
    if (b && setvbuf(f, (char *)b, _IOFBF, FILE_BUF) == 0) F(f)->cookie = b;
    else free(b);
  }
  return f;
}

FILE * fopen64(const char * restrict name, const char * restrict mode)
{
  if (!name) { errno = EFAULT; return NULL; }   /* (a NULL path, as Linux: EFAULT) */
  return fopen(name, mode);
}

/* a FILE of the caller's memory, to read: how musl opens /etc/services and
   /etc/hosts for itself. Its own made Linux's open call, which in this kernel
   opens the boot's bytecode whatever the name, and then closed that number
   with close: libmynos's, another file of the program's. Each getservbyname
   and getnameinfo closed one (mynos-7wqy.52, Perl's tests) */
FILE * __fopen_rb_ca(const char * name, FILE * ff, unsigned char * buf, size_t len)
{
  struct mynos_file * f = F(ff);
  memset(f, 0, sizeof *f);
  if ((f->fd = open(name, O_RDONLY | O_CLOEXEC)) < 0) return NULL;
  f->flags = F_NOWR | F_PERM;
  f->read = __stdio_read;
  f->seek = __stdio_seek;
  f->close = __stdio_close;
  f->buf = buf + 8;                     /* (ungetc's room) */
  f->buf_size = len - 8;
  f->lock = -1;
  return ff;
}

/* isatty: musl's makes the ioctl system call itself, which knows nothing
   of a shell's redirections; libmynos's ioctl does */
int isatty(int fd)
{
  struct winsize wsz;
  return ioctl(fd, TIOCGWINSZ, &wsz) == 0;
}

/* freopen: musl's makes Linux's fcntl and dup3 calls itself. The new file
   takes the old one's number, so that 1 stays stdout's; with no name the
   mode alone would change, which it does not here */
FILE * freopen(const char * restrict name, const char * restrict mode, FILE * restrict f)
{
  struct mynos_file * o = (struct mynos_file *)f, * n;
  FILE * g;
  fflush(f);
  if (!name) return f;
  if ((g = fopen(name, mode)) == NULL) { fclose(f); return NULL; }
  n = (struct mynos_file *)g;
  flockfile(f);
  if (dup2(n->fd, o->fd) < 0) { funlockfile(f); fclose(g); fclose(f); return NULL; }
  o->flags = (o->flags & 1) | (n->flags & ~(unsigned)1);      /* (1: static, never freed) */
  o->read = n->read;
  o->write = n->write;
  o->seek = n->seek;
  o->close = n->close;
  o->rpos = o->rend = o->wpos = o->wend = o->wbase = NULL;
  funlockfile(f);
  fclose(g);
  return f;
}
