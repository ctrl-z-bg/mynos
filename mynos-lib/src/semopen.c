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
 * sem_open, sem_close, sem_unlink: POSIX's named semaphores (mynos-7wqy.54;
 * Python's multiprocessing is made of them). musl keeps them in /dev/shm,
 * which MyNOS has not: here in /tmp/.shm-NAME, where shm_open's are.
 *
 * The file is one sem_t, mapped shared by every process that opens the name:
 * the same page, from pagerd; sem_post in one wakes sem_wait in another, for
 * the kernel knows a shared futex by its place in memory (lthreads.c). It is
 * made whole under another name first, then linked to its own: who opens it
 * never finds it half made. A name opened twice by a process is one address,
 * as POSIX wants: a table, by the file's inode.
 */

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <semaphore.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

char * __shm_mapname(const char * name, char * buf);        /* fileio.c */

#define NOPEN 256
static struct { dev_t dev; ino_t ino; sem_t * sem; int refs; } open_[NOPEN];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

/* the semaphore of the file at path, mapped, or found in the table; the lock
   held. SEM_FAILED: errno says */
static sem_t * open_path(const char * path)
{
  struct stat st;
  sem_t * s;
  int fd, i, free_ = -1, e;
  if ((fd = open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)) < 0) return SEM_FAILED;
  if (fstat(fd, &st) < 0) { e = errno; close(fd); errno = e; return SEM_FAILED; }
  if (st.st_size < (off_t)sizeof(sem_t)) { close(fd); errno = EINVAL; return SEM_FAILED; }
  for (i = 0; i < NOPEN; i++) {
    if (!open_[i].refs) { if (free_ < 0) free_ = i; continue; }
    if (open_[i].dev == st.st_dev && open_[i].ino == st.st_ino) {
      close(fd);
      if (open_[i].refs == INT_MAX) { errno = EMFILE; return SEM_FAILED; }
      open_[i].refs++;
      return open_[i].sem;
    }
  }
  if (free_ < 0) { close(fd); errno = EMFILE; return SEM_FAILED; }
  s = mmap(NULL, sizeof(sem_t), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  e = errno;
  close(fd);
  if (s == MAP_FAILED) { errno = e; return SEM_FAILED; }
  open_[free_].dev = st.st_dev;
  open_[free_].ino = st.st_ino;
  open_[free_].sem = s;
  open_[free_].refs = 1;
  return s;
}

sem_t * sem_open(const char * name, int flags, ...)
{
  static unsigned int made;
  char path[NAME_MAX + 10], tmp[64];
  mode_t mode = 0;
  unsigned int value = 0;
  sem_t new_, * s;
  int fd, e, tries;

  if (!name) { errno = EFAULT; return SEM_FAILED; }
  if (!__shm_mapname(name, path)) return SEM_FAILED;
  if (flags & O_CREAT) {
    va_list ap;
    va_start(ap, flags);
    mode = va_arg(ap, mode_t) & 0666;
    value = va_arg(ap, unsigned int);
    va_end(ap);
    if (sem_init(&new_, 1, value) < 0) return SEM_FAILED;     /* EINVAL: too large */
  }
  pthread_mutex_lock(&lock);
  /* (taken away between our look and another's making: again, not for ever) */
  for (tries = 0; tries < 100; tries++) {
    if ((flags & (O_CREAT | O_EXCL)) != (O_CREAT | O_EXCL)) {
      s = open_path(path);
      if (s != SEM_FAILED || errno != ENOENT || !(flags & O_CREAT)) goto out;
    }
    snprintf(tmp, sizeof tmp, "/tmp/.shm-.new-%d-%u", (int)getpid(), made++);
    s = SEM_FAILED;
    if ((fd = open(tmp, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, mode)) < 0) {
      if (errno == EEXIST) continue;
      goto out;
    }
    e = write(fd, &new_, sizeof new_) == (ssize_t)sizeof new_ ? 0 : errno ? errno : EIO;
    close(fd);
    if (!e && link(tmp, path) < 0) e = errno;
    unlink(tmp);
    if (!e) {
      s = open_path(path);
      if (s != SEM_FAILED || errno != ENOENT) goto out;
    } else if (e != EEXIST || (flags & O_EXCL)) { errno = e; goto out; }
  }
  errno = EAGAIN;
out:
  e = errno;
  pthread_mutex_unlock(&lock);
  errno = e;
  return s;
}

int sem_close(sem_t * sem)
{
  int i;
  pthread_mutex_lock(&lock);
  for (i = 0; i < NOPEN && !(open_[i].refs && open_[i].sem == sem); i++) ;
  if (i == NOPEN) { pthread_mutex_unlock(&lock); errno = EINVAL; return -1; }
  if (--open_[i].refs == 0) {
    open_[i].sem = NULL;
    munmap(sem, sizeof(sem_t));
  }
  pthread_mutex_unlock(&lock);
  return 0;
}

int sem_unlink(const char * name)
{
  return shm_unlink(name);
}
