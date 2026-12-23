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
#include <sys/time.h>
#include <utime.h>

/* (the memory copied, not lent: a child may do more than POSIX lets it) */
pid_t vfork(void)
{
  return fork();
}

int remove(const char * path)
{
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

int statvfs(const char * restrict path, struct statvfs * restrict v) { return space(path, -1, v); }
int fstatvfs(int fd, struct statvfs * v) { return space(NULL, fd, v); }
int statfs(const char * path, struct statfs * s) { struct statvfs v; return as_statfs(space(path, -1, &v), &v, s); }
int fstatfs(int fd, struct statfs * s) { struct statvfs v; return as_statfs(space(NULL, fd, &v), &v, s); }

/* ---- what a file has not ---- */

static int there(const char * path) { struct stat st; return stat(path, &st); }
static int opened(int fd) { return fcntl(fd, F_GETFL) < 0 ? -1 : 0; }

mode_t umask(mode_t m)
{
  static mode_t mask = 022;               /* (kept, for who asks; no use of it) */
  return __atomic_exchange_n(&mask, m & 0777, __ATOMIC_RELAXED);
}

int chmod(const char * path, mode_t m) { (void)m; return there(path); }
int fchmod(int fd, mode_t m) { (void)m; return opened(fd); }
int chown(const char * path, uid_t u, gid_t g) { (void)u; (void)g; return there(path); }
int lchown(const char * path, uid_t u, gid_t g) { (void)u; (void)g; return there(path); }
int fchown(int fd, uid_t u, gid_t g) { (void)u; (void)g; return opened(fd); }
int futimens(int fd, const struct timespec t[2]) { (void)t; return opened(fd); }
int utimes(const char * path, const struct timeval t[2]) { (void)t; return there(path); }
int utime(const char * path, const struct utimbuf * t) { (void)t; return there(path); }

ssize_t readlink(const char * restrict path, char * restrict buf, size_t n)
{
  /* the program's own file, if ld-mynos started it (it says which: AT_EXECFN) */
  if (!strcmp(path, "/proc/self/exe")) {
    const char * exe = (const char *)getauxval(AT_EXECFN);
    size_t len = exe && exe[0] == '/' ? strlen(exe) : 0;
    if (len == 0) { errno = ENOENT; return -1; }
    if (len > n) len = n;
    memcpy(buf, exe, len);
    return len;
  }
  (void)buf; (void)n;
  if (there(path) < 0) return -1;
  errno = EINVAL;                         /* (not a link: realpath goes on) */
  return -1;
}

int symlink(const char * to, const char * path) { (void)to; (void)path; errno = EPERM; return -1; }
int link(const char * from, const char * to) { (void)from; (void)to; errno = EPERM; return -1; }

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
  char buf[PATH_MAX];
  const char * p;
  if (!path[0] && (flags & AT_EMPTY_PATH)) return fstat(dir, st);
  return (p = from(dir, path, buf)) ? stat(p, st) : -1;
}

int unlinkat(int dir, const char * path, int flags)
{
  char buf[PATH_MAX];
  return !(path = from(dir, path, buf)) ? -1 : flags & AT_REMOVEDIR ? rmdir(path) : unlink(path);
}

int mkdirat(int dir, const char * path, mode_t m)
{
  char buf[PATH_MAX];
  return (path = from(dir, path, buf)) ? mkdir(path, m) : -1;
}

int renameat(int a, const char * old, int b, const char * new)
{
  char one[PATH_MAX], two[PATH_MAX];
  return (old = from(a, old, one)) && (new = from(b, new, two)) ? rename(old, new) : -1;
}

int faccessat(int dir, const char * path, int how, int flags)
{
  char buf[PATH_MAX];
  (void)flags;
  return (path = from(dir, path, buf)) ? access(path, how) : -1;
}

int fchmodat(int dir, const char * path, mode_t m, int flags)
{
  char buf[PATH_MAX];
  (void)flags;
  return (path = from(dir, path, buf)) ? chmod(path, m) : -1;
}

int fchownat(int dir, const char * path, uid_t u, gid_t g, int flags)
{
  char buf[PATH_MAX];
  (void)flags;
  return (path = from(dir, path, buf)) ? chown(path, u, g) : -1;
}

int utimensat(int dir, const char * path, const struct timespec t[2], int flags)
{
  char buf[PATH_MAX];
  (void)t; (void)flags;
  if (!path) return opened(dir);
  return (path = from(dir, path, buf)) ? there(path) : -1;
}

ssize_t readlinkat(int dir, const char * restrict path, char * restrict buf, size_t n)
{
  char whole[PATH_MAX];
  const char * p = from(dir, path, whole);
  return p ? readlink(p, buf, n) : -1;
}
