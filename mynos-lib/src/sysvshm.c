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
 * shmget, shmat, shmdt, shmctl: System V's shared memory (mynos-7wqy.60: X's
 * MIT-SHM, with which a program gives the server its frames without sending
 * them; SDL's X11 driver). musl asks the kernel, which has it not: here a
 * segment is a file of /tmp mapped shared, as shm_open's are.
 *
 * /tmp/.shm-sysv-ID holds the segment, its size rounded up to whole pages,
 * then a page of its own (struct tail). A key other than IPC_PRIVATE is a
 * file too, /tmp/.shm-sysvkey-KEY, the id in it. IPC_RMID takes the names
 * away: who has the segment attached keeps it (the file's pages live as long
 * as a mapping of them), as on Linux; but nobody attaches it any more, where
 * Linux lets one in until the last has gone.
 *
 * shm_nattch counts shmat and shmdt alone: not a fork, nor a process that
 * ends with a segment attached.
 */

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ipc.h>
#include <sys/mman.h>
#include <sys/shm.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "own_alloc.h"

#define PAGE 4096
#define ROUND(n) (((n) + PAGE - 1) & ~(size_t)(PAGE - 1))
#define MAGIC 0x73797376u               /* "sysv" */

struct tail {                           /* the page after the segment's */
  uint32_t magic, key;
  uint64_t size;
  int32_t cpid, lpid, nattch;
  int64_t ctime, atime, dtime;
};

struct at { void * addr; size_t len; struct tail * tail; struct at * next; };
static struct at * attached;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static void id_name(char * b, size_t n, int id) { snprintf(b, n, "/tmp/.shm-sysv-%d", id); }
static void key_name(char * b, size_t n, key_t key) { snprintf(b, n, "/tmp/.shm-sysvkey-%08x", (unsigned int)key); }

/* a segment's file, open, its size and its tail read; -1 with errno (EINVAL:
   no such segment) */
static int open_id(int id, int flags, struct stat * st, struct tail * t)
{
  char name[64];
  int fd;
  if (id < 0) { errno = EINVAL; return -1; }
  id_name(name, sizeof name, id);
  if ((fd = open(name, flags | O_NOFOLLOW | O_CLOEXEC)) < 0) {
    if (errno == ENOENT) errno = EINVAL;
    return -1;
  }
  if (fstat(fd, st) < 0 || st->st_size < 2 * PAGE ||
      pread(fd, t, sizeof *t, st->st_size - PAGE) != (ssize_t)sizeof *t || t->magic != MAGIC) {
    close(fd);
    errno = EINVAL;
    return -1;
  }
  return fd;
}

/* the id written in a key's file; -1 with errno */
static int id_of_key(const char * name)
{
  char b[16];
  int fd = open(name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC), n;
  if (fd < 0) return -1;
  n = read(fd, b, sizeof b - 1);
  close(fd);
  if (n <= 0) { errno = ENOENT; return -1; }
  b[n] = 0;
  return atoi(b);
}

/* a new segment: its id; -1 with errno */
static int make(key_t key, size_t size, int mode)
{
  static unsigned int made;
  char name[64];
  struct tail t = { MAGIC, (uint32_t)key, size, getpid(), 0, 0, time(NULL), 0, 0 };
  int fd = -1, id = 0, tries, e;
  for (tries = 0; tries < 1000 && fd < 0; tries++) {
    id = (int)(((unsigned int)getpid() * 4096u + made++) & 0x7FFFFFFF);
    id_name(name, sizeof name, id);
    if ((fd = open(name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600)) < 0 && errno != EEXIST) return -1;
  }
  if (fd < 0) { errno = ENOSPC; return -1; }
  if (ftruncate(fd, (off_t)(ROUND(size) + PAGE)) < 0 ||
      pwrite(fd, &t, sizeof t, (off_t)ROUND(size)) != (ssize_t)sizeof t ||
      fchmod(fd, (mode_t)mode) < 0) {
    e = errno ? errno : ENOSPC;
    close(fd);
    unlink(name);
    errno = e == EIO ? ENOSPC : e;
    return -1;
  }
  close(fd);
  return id;
}

int shmget(key_t key, size_t size, int flags)
{
  char name[64], tmp[80], b[16];
  int tries, id, fd, n, e;
  if (size > PTRDIFF_MAX - 2 * PAGE) { errno = EINVAL; return -1; }
  if (key == IPC_PRIVATE) {
    if (size == 0) { errno = EINVAL; return -1; }
    return make(key, size, flags & 0777);
  }
  key_name(name, sizeof name, key);
  for (tries = 0; tries < 100; tries++) {
    if ((id = id_of_key(name)) >= 0) {
      struct stat st;
      struct tail t;
      if ((flags & (IPC_CREAT | IPC_EXCL)) == (IPC_CREAT | IPC_EXCL)) { errno = EEXIST; return -1; }
      if ((fd = open_id(id, O_RDONLY, &st, &t)) < 0) {
        if (errno != EINVAL) return -1;
        unlink(name);                   /* (its segment taken away: a name left behind) */
        continue;
      }
      close(fd);
      if (size > t.size) { errno = EINVAL; return -1; }
      return id;
    }
    if (errno != ENOENT || !(flags & IPC_CREAT)) return -1;
    if (size == 0) { errno = EINVAL; return -1; }
    if ((id = make(key, size, flags & 0777)) < 0) return -1;
    /* the key's file whole at once: two that make the same key get one id */
    snprintf(tmp, sizeof tmp, "%s.%d", name, id);
    n = snprintf(b, sizeof b, "%d", id);
    e = 0;
    if ((fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644)) < 0) e = errno;
    else {
      if (write(fd, b, n) != n) e = ENOSPC;
      close(fd);
      if (!e && link(tmp, name) < 0) e = errno;
      unlink(tmp);
    }
    if (!e) return id;
    id_name(tmp, sizeof tmp, id);
    unlink(tmp);
    if (e != EEXIST) { errno = e; return -1; }
  }
  errno = EAGAIN;
  return -1;
}

void * shmat(int id, const void * addr, int flags)
{
  struct stat st;
  struct tail t, * tail;
  struct at * a;
  int fd, e, ro = flags & SHM_RDONLY;
  char * p, * want = (char *)addr;
  size_t len;
  if (want && flags & SHM_RND) want -= (uintptr_t)want % SHMLBA;
  if ((uintptr_t)want % PAGE) { errno = EINVAL; return (void *)-1; }
  /* (written to for the tail's count, even by who only reads the segment, if
     its mode lets it) */
  if ((fd = open_id(id, O_RDWR, &st, &t)) < 0 && ro && errno == EACCES) fd = open_id(id, O_RDONLY, &st, &t);
  if (fd < 0) return (void *)-1;
  len = (size_t)st.st_size - PAGE;
  if ((a = malloc(sizeof *a)) == NULL) { close(fd); errno = ENOMEM; return (void *)-1; }
  p = mmap(want, len, ro ? PROT_READ : PROT_READ | PROT_WRITE,
           MAP_SHARED | (want ? flags & SHM_REMAP ? MAP_FIXED : MAP_FIXED_NOREPLACE : 0), fd, 0);
  e = errno;
  if (p == MAP_FAILED) { close(fd); free(a); errno = e == EEXIST ? EINVAL : e; return (void *)-1; }
  tail = mmap(NULL, PAGE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)len);
  close(fd);
  if (tail == MAP_FAILED) tail = NULL;
  else {
    __atomic_add_fetch(&tail->nattch, 1, __ATOMIC_RELAXED);
    tail->atime = time(NULL);
    tail->lpid = getpid();
  }
  a->addr = p; a->len = len; a->tail = tail;
  pthread_mutex_lock(&lock);
  a->next = attached;
  attached = a;
  pthread_mutex_unlock(&lock);
  return p;
}

int shmdt(const void * addr)
{
  struct at ** l, * a;
  pthread_mutex_lock(&lock);
  for (l = &attached; *l && (*l)->addr != addr; l = &(*l)->next) ;
  if ((a = *l)) *l = a->next;
  pthread_mutex_unlock(&lock);
  if (a == NULL) { errno = EINVAL; return -1; }
  if (a->tail) {
    __atomic_sub_fetch(&a->tail->nattch, 1, __ATOMIC_RELAXED);
    a->tail->dtime = time(NULL);
    a->tail->lpid = getpid();
    munmap(a->tail, PAGE);
  }
  munmap(a->addr, a->len);
  free(a);
  return 0;
}

int shmctl(int id, int cmd, struct shmid_ds * ds)
{
  struct stat st;
  struct tail t;
  char name[64];
  int fd, e = 0;
  if (cmd != IPC_STAT && cmd != IPC_SET && cmd != IPC_RMID) { errno = EINVAL; return -1; }
  if ((fd = open_id(id, O_RDONLY, &st, &t)) < 0) return -1;
  if (cmd == IPC_STAT) {
    memset(ds, 0, sizeof *ds);
    ds->shm_perm.__key = (key_t)t.key;
    ds->shm_perm.uid = ds->shm_perm.cuid = st.st_uid;
    ds->shm_perm.gid = ds->shm_perm.cgid = st.st_gid;
    ds->shm_perm.mode = st.st_mode & 0777;
    ds->shm_segsz = t.size;
    ds->shm_cpid = t.cpid;
    ds->shm_lpid = t.lpid;
    ds->shm_nattch = t.nattch < 0 ? 0 : (unsigned long)t.nattch;
    ds->shm_ctime = t.ctime;
    ds->shm_atime = t.atime;
    ds->shm_dtime = t.dtime;
  } else if (cmd == IPC_SET) {
    if (fchmod(fd, ds->shm_perm.mode & 0777) < 0) e = errno;
  } else {
    id_name(name, sizeof name, id);
    if (unlink(name) < 0) e = errno;
    else if (t.key != IPC_PRIVATE) {
      key_name(name, sizeof name, (key_t)t.key);
      if (id_of_key(name) == id) unlink(name);
    }
  }
  close(fd);
  if (e) { errno = e; return -1; }
  return 0;
}
