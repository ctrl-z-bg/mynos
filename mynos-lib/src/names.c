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
 * remove, tmpfile and vfork: musl's make Linux's calls themselves, which
 * MyNOS's kernel does not have, whatever unlink libmynos gives
 * (tools/posix-gaps.py found them, mynos-otuj.2). These are over fileio.c's
 * functions, and fork.
 *
 * And what MyNOS's files have not: owners, permissions and dates cannot be
 * changed (chmod, chown, utimensat do nothing, if the file is there); there
 * are no links (readlink: EINVAL, as for a file that is none; symlink, link:
 * EPERM). A directory is not opened as a descriptor, so the *at functions
 * know AT_FDCWD and whole paths only.
 */

#define _GNU_SOURCE
#include <errno.h>
#include <limits.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/auxv.h>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <sys/statvfs.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/xattr.h>
#include <time.h>
#include <utime.h>
#include "own_alloc.h"

/* (the memory copied, not lent: a child may do more than POSIX lets it) */
pid_t vfork(void)
{
  return fork();
}

/* an orphan's parent is init, 1 (the kernel says 0: gone), as elsewhere */
pid_t getppid(void)
{
  long p = syscall(SYS_getppid);
  return p > 0 || getpid() == 1 ? (pid_t)p : 1;
}

/* extended attributes: no file system here has any, which is ENOTSUP. (musl's
   ask the kernel, which has no such calls: ENOSYS, and Python's shutil.copy2,
   which passes over ENOTSUP only, copied nothing: mynos-7wqy.55) */
static int no_xattrs(int found) { if (found == 0) errno = ENOTSUP; return -1; }
static int at_path(const char * p) { struct stat st; return stat(p, &st); }
static int at_link(const char * p) { struct stat st; return lstat(p, &st); }
static int at_fd(int fd) { struct stat st; return fstat(fd, &st); }
ssize_t getxattr(const char * p, const char * n, void * v, size_t l) { return no_xattrs(at_path(p)); }
ssize_t lgetxattr(const char * p, const char * n, void * v, size_t l) { return no_xattrs(at_link(p)); }
ssize_t fgetxattr(int fd, const char * n, void * v, size_t l) { return no_xattrs(at_fd(fd)); }
ssize_t listxattr(const char * p, char * b, size_t l) { return no_xattrs(at_path(p)); }
ssize_t llistxattr(const char * p, char * b, size_t l) { return no_xattrs(at_link(p)); }
ssize_t flistxattr(int fd, char * b, size_t l) { return no_xattrs(at_fd(fd)); }
int setxattr(const char * p, const char * n, const void * v, size_t l, int f) { return no_xattrs(at_path(p)); }
int lsetxattr(const char * p, const char * n, const void * v, size_t l, int f) { return no_xattrs(at_link(p)); }
int fsetxattr(int fd, const char * n, const void * v, size_t l, int f) { return no_xattrs(at_fd(fd)); }
int removexattr(const char * p, const char * n) { return no_xattrs(at_path(p)); }
int lremovexattr(const char * p, const char * n) { return no_xattrs(at_link(p)); }
int fremovexattr(int fd, const char * n) { return no_xattrs(at_fd(fd)); }

/* each clock moves by the kernel's tick, a millisecond (time.c's PIT_FREQ);
   the clocks clock_gettime has. (musl's asks the kernel, which has no such
   call: Python's asyncio did not start, mynos-7wqy.54) */
int clock_getres(clockid_t clock, struct timespec * res)
{
  if (clock < CLOCK_REALTIME || clock > CLOCK_BOOTTIME) { errno = EINVAL; return -1; }
  if (res) { res->tv_sec = 0; res->tv_nsec = 1000000; }
  return 0;
}

int remove(const char * path)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  struct stat st;
  if (stat(path, &st) < 0) return -1;
  return S_ISDIR(st.st_mode) ? rmdir(path) : unlink(path);
}

/* a file of /tmp without a name: tmpfs keeps it until it is closed */
FILE * tmpfile(void)
{
  static unsigned int n;
  char name[64];
  int i, fd;
  for (i = 0; i < 100; i++) {
    FILE * f;
    snprintf(name, sizeof name, "/tmp/.tmpfile-%d-%u", (int)getpid(),
             __atomic_fetch_add(&n, 1, __ATOMIC_RELAXED));
    fd = open(name, O_RDWR | O_CREAT | O_EXCL, 0600);
    if (fd < 0) {
      if (errno == EEXIST) continue;
      return NULL;
    }
    unlink(name);
    if ((f = fdopen(fd, "w+"))) return f;
    close(fd);
    return NULL;
  }
  return NULL;
}

int __mynos_open_look(const char * path, int flags);      /* fileio.c */

int truncate(const char * path, off_t size)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  int fd = __mynos_open_look(path, O_WRONLY), r, e;
  if (fd < 0) return -1;
  r = ftruncate(fd, size);
  e = errno;
  close(fd);
  errno = e;
  return r;
}

/* ---- the file system's space (fs/1's space, in KB) ---- */

int __mynos_space(const char * path, int fd, long long kb[2], int * ro);

static int space(const char * path, int fd, struct statvfs * v)
{
  long long kb[2];
  int ro = 0;
  if (__mynos_space(path, fd, kb, &ro) < 0) return -1;
  memset(v, 0, sizeof *v);
  v->f_bsize = 4096;
  v->f_frsize = 1024;
  v->f_blocks = kb[0];
  v->f_bfree = v->f_bavail = kb[1];
  v->f_flag = ro ? ST_RDONLY : 0;
  v->f_namemax = 255;
  return 0;
}

static int as_statfs(int r, const struct statvfs * v, struct statfs * s)
{
  if (r < 0) return -1;
  memset(s, 0, sizeof *s);
  s->f_bsize = v->f_frsize;
  s->f_frsize = v->f_frsize;
  s->f_blocks = v->f_blocks;
  s->f_bfree = s->f_bavail = v->f_bfree;
  s->f_namelen = v->f_namemax;
  return 0;
}

int statvfs(const char * restrict path, struct statvfs * restrict v) { if (!path) { errno = EFAULT; return -1; } return space(path, -1, v); }
int fstatvfs(int fd, struct statvfs * v) { return space(NULL, fd, v); }
int statfs(const char * path, struct statfs * s) { struct statvfs v; if (!path) { errno = EFAULT; return -1; } return as_statfs(space(path, -1, &v), &v, s); }
int fstatfs(int fd, struct statfs * s) { struct statvfs v; return as_statfs(space(NULL, fd, &v), &v, s); }

/* ---- permissions, owners, dates: kept where the file is kept by a service
   that has room for them (ext2, tmpfs; FAT some). They stop nobody. To a
   service that has none the call is made well and does nothing ---- */

static int there(const char * path) { struct stat st; return stat(path, &st); }
static int opened(int fd) { return fcntl(fd, F_GETFL) < 0 ? -1 : 0; }

int __mynos_set(int fd, const char * path, int follow, long mode, long uid, long gid, double at, double mt);   /* fileio.c */

static int set(int fd, const char * path, int follow, long mode, long uid, long gid, double at, double mt)
{
  if (__mynos_set(fd, path, follow, mode, uid, gid, at, mt) == 0) return 0;
  return errno != ENOSYS ? -1 : path ? there(path) : opened(fd);
}

mode_t __mynos_umask = 022;

mode_t umask(mode_t m) { return __atomic_exchange_n(&__mynos_umask, m & 0777, __ATOMIC_RELAXED); }

/* a program started has its starter's umask, as POSIX has it: told in its
   environment, MYNOS_UMASK, when it is not 022 (mynos-7wqy.1: `umask 0` and
   then a program) */
const char * __mynos_umask_var(char buf[24])
{
  mode_t m = __atomic_load_n(&__mynos_umask, __ATOMIC_RELAXED);
  if (m == 022) return NULL;
  snprintf(buf, 24, "MYNOS_UMASK=%o", (unsigned int)m);
  return buf;
}

__attribute__((constructor)) static void take_umask(void)
{
  const char * v = getenv("MYNOS_UMASK");
  char * end;
  long m;
  if (!v || getenv("MYNOS_EXEC")) return;            /* (ld-mynos: the program's) */
  m = strtol(v, &end, 8);
  if (!*end && m >= 0 && m <= 0777) __mynos_umask = m;
  unsetenv("MYNOS_UMASK");              /* (the children's from umask) */
}

/* (-1, no change, is -1 here too: uid_t's is 2^32 - 1) */
static long id(unsigned int i) { return i == (unsigned int)-1 ? -1 : (long)i; }

int chmod(const char * path, mode_t m) { if (!path) { errno = EFAULT; return -1; } return set(-1, path, 1, m & 07777, -1, -1, -1, -1); }
int fchmod(int fd, mode_t m) { return set(fd, NULL, 1, m & 07777, -1, -1, -1, -1); }
int chown(const char * path, uid_t u, gid_t g) { if (!path) { errno = EFAULT; return -1; } return set(-1, path, 1, -1, id(u), id(g), -1, -1); }
int lchown(const char * path, uid_t u, gid_t g) { if (!path) { errno = EFAULT; return -1; } return set(-1, path, 0, -1, id(u), id(g), -1, -1); }
int fchown(int fd, uid_t u, gid_t g) { return set(fd, NULL, 1, -1, id(u), id(g), -1, -1); }

static double date(const struct timespec * t)
{
  return t->tv_nsec == UTIME_NOW ? -2 : t->tv_nsec == UTIME_OMIT ? -1 : (double)t->tv_sec;
}
int futimens(int fd, const struct timespec t[2])
{
  return set(fd, NULL, 1, -1, -1, -1, t ? date(&t[0]) : -2, t ? date(&t[1]) : -2);
}
int utimes(const char * path, const struct timeval t[2])
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  return set(-1, path, 1, -1, -1, -1, t ? (double)t[0].tv_sec : -2, t ? (double)t[1].tv_sec : -2);
}
int utime(const char * path, const struct utimbuf * t)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  return set(-1, path, 1, -1, -1, -1, t ? (double)t->actime : -2, t ? (double)t->modtime : -2);
}

ssize_t __mynos_readlink(const char * path, char * buf, size_t n);                  /* fileio.c */

/* the program's own file, a static one's: spawn says it (MYNOS_SELF), and
   the variable is not its children's */
static char * self_file;

__attribute__((constructor)) static void take_self(void)
{
  const char * v = getenv("MYNOS_SELF");
  if (!v || getenv("MYNOS_EXEC")) return;            /* (ld-mynos: the program's) */
  self_file = strdup(v);
  unsetenv("MYNOS_SELF");
}

/* /proc/self/exe, /proc/PID/exe of our own pid */
static int is_own_exe(const char * path)
{
  char own[32];
  if (!strcmp(path, "/proc/self/exe")) return 1;
  snprintf(own, sizeof own, "/proc/%d/exe", (int)getpid());
  return !strcmp(path, own);
}

/* the program's own file, if path is /proc/self/exe or its pid's: ld-mynos
   says which (AT_EXECFN), spawn to a static one (MYNOS_SELF); NULL if
   path is not, or it is not known. Another's is not told (procfs) */
const char * __mynos_own_exe(const char * path)
{
  const char * exe;
  if (strncmp(path, "/proc/", 6) || !is_own_exe(path)) return NULL;
  exe = (const char *)getauxval(AT_EXECFN);
  if (!exe || exe[0] != '/') exe = self_file;
  return exe && exe[0] == '/' ? exe : NULL;
}

ssize_t __mynos_fd_link(int fd, char * buf, size_t n);   /* fileio.c */

ssize_t readlink(const char * restrict path, char * restrict buf, size_t n)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  if (!strncmp(path, "/proc/", 6) && is_own_exe(path)) {
    const char * exe = __mynos_own_exe(path);
    size_t len = exe ? strlen(exe) : 0;
    if (len == 0) { errno = ENOENT; return -1; }
    if (len > n) len = n;
    memcpy(buf, exe, len);
    return len;
  }
  /* /proc/self/fd/N, /proc/PID/fd/N of our own: the path it was opened by */
  if (!strncmp(path, "/proc/", 6)) {
    char own[32];
    const char * q = NULL, * e;
    long fd;
    snprintf(own, sizeof own, "/proc/%d/fd/", (int)getpid());
    if (!strncmp(path, "/proc/self/fd/", 14)) q = path + 14;
    else if (!strncmp(path, own, strlen(own))) q = path + strlen(own);
    if (q && *q >= '0' && *q <= '9' && (fd = strtol(q, (char **)&e, 10)) >= 0 && !*e && fd < INT_MAX)
      return __mynos_fd_link((int)fd, buf, n);
  }
  return __mynos_readlink(path, buf, n);
}

/* ---- from a directory: the current one's, one that is open, or a whole
   path ---- */

const char * __mynos_dir_path(int fd);                   /* fileio.c */

/* the path to use: path itself, or made in buf; NULL (errno) */
static const char * from(int dir, const char * path, char buf[PATH_MAX])
{
  const char * d;
  if (dir == AT_FDCWD || path[0] == '/') return path;
  if (!(d = __mynos_dir_path(dir))) return NULL;
  if (!path[0]) { errno = ENOENT; return NULL; }
  if (snprintf(buf, PATH_MAX, "%s/%s", d[1] ? d : "", path) >= PATH_MAX) { errno = ENAMETOOLONG; return NULL; }
  return buf;
}

int openat(int dir, const char * path, int flags, ...)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  int mode = 0;
  char buf[PATH_MAX];
  if (flags & O_CREAT) {
    va_list ap;
    va_start(ap, flags);
    mode = va_arg(ap, int);
    va_end(ap);
  }
  return (path = from(dir, path, buf)) ? open(path, flags, mode) : -1;
}

int fstatat(int dir, const char * restrict path, struct stat * restrict st, int flags)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char buf[PATH_MAX];
  const char * p;
  if (!path[0] && (flags & AT_EMPTY_PATH)) return fstat(dir, st);
  if (!(p = from(dir, path, buf))) return -1;
  return flags & AT_SYMLINK_NOFOLLOW ? lstat(p, st) : stat(p, st);
}

int unlinkat(int dir, const char * path, int flags)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char buf[PATH_MAX];
  return !(path = from(dir, path, buf)) ? -1 : flags & AT_REMOVEDIR ? rmdir(path) : unlink(path);
}

int mkdirat(int dir, const char * path, mode_t m)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char buf[PATH_MAX];
  return (path = from(dir, path, buf)) ? mkdir(path, m) : -1;
}

int mkfifoat(int dir, const char * path, mode_t m)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char buf[PATH_MAX];
  return (path = from(dir, path, buf)) ? mkfifo(path, m) : -1;
}

/* mknod: a pipe only (mkfifo's); MyNOS's devices are not made, they are
   services (EPERM, as Linux to who may not) */
int mknodat(int dir, const char * path, mode_t m, dev_t dev)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  (void)dev;
  if (S_ISFIFO(m)) return mkfifoat(dir, path, m & 07777);
  {
    /* (a name there already: EEXIST first, as POSIX orders them) */
    struct stat st;
    if (fstatat(dir, path, &st, AT_SYMLINK_NOFOLLOW) == 0) { errno = EEXIST; return -1; }
  }
  errno = EPERM;
  return -1;
}

int mknod(const char * path, mode_t m, dev_t dev)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  return mknodat(AT_FDCWD, path, m, dev);
}

int renameat(int a, const char * old, int b, const char * new)
{
  if (!old || !new) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char one[PATH_MAX], two[PATH_MAX];
  return (old = from(a, old, one)) && (new = from(b, new, two)) ? rename(old, new) : -1;
}

int faccessat(int dir, const char * path, int how, int flags)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char buf[PATH_MAX];
  (void)flags;
  return (path = from(dir, path, buf)) ? access(path, how) : -1;
}

int fchmodat(int dir, const char * path, mode_t m, int flags)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char buf[PATH_MAX];
  (void)flags;
  return (path = from(dir, path, buf)) ? chmod(path, m) : -1;
}

int fchownat(int dir, const char * path, uid_t u, gid_t g, int flags)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char buf[PATH_MAX];
  if (!path[0] && (flags & AT_EMPTY_PATH)) return fchown(dir, u, g);
  if (!(path = from(dir, path, buf))) return -1;
  return flags & AT_SYMLINK_NOFOLLOW ? lchown(path, u, g) : chown(path, u, g);
}

int utimensat(int dir, const char * path, const struct timespec t[2], int flags)
{
  char buf[PATH_MAX];
  if (!path) return futimens(dir, t);
  if (!(path = from(dir, path, buf))) return -1;
  return set(-1, path, !(flags & AT_SYMLINK_NOFOLLOW), -1, -1, -1, t ? date(&t[0]) : -2, t ? date(&t[1]) : -2);
}

ssize_t readlinkat(int dir, const char * restrict path, char * restrict buf, size_t n)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char whole[PATH_MAX];
  const char * p = from(dir, path, whole);
  return p ? readlink(p, buf, n) : -1;
}

int symlinkat(const char * text, int dir, const char * path)
{
  if (!text || !path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char buf[PATH_MAX];
  return (path = from(dir, path, buf)) ? symlink(text, path) : -1;
}

int linkat(int a, const char * old, int b, const char * new, int flags)
{
  if (!old || !new) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  char one[PATH_MAX], two[PATH_MAX];
  (void)flags;
  return (old = from(a, old, one)) && (new = from(b, new, two)) ? link(old, new) : -1;
}
