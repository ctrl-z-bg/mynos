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
 * eventfd: a counter one thread of a program adds to and another waits
 * for, in poll with the program's other descriptors (mynos-2hbb: QEMU's
 * and GLib's threads wake each other so). All of it here: the threads
 * share memory, no service nor kernel call is needed but the futex under
 * the condition variable. The counters are this process's: a fork's child
 * has copies of its own.
 *
 * fileio.c's read, write, close, fcntl and poll reach it through
 * __mynos_event_ops (fdhooks.h), set by the first eventfd: a program
 * that makes none does not link this file.
 */

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/eventfd.h>
#include "fdhooks.h"

static struct event {
  int used, nonblock, semaphore;
  uint64_t count;
} events[EVENT_FD_MAX];

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed;            /* any counter moved (monotonic clock) */
static unsigned int generation;           /* how many times */

/* the counter of a descriptor, the lock held; NULL if closed */
static struct event * event_of(int fd)
{
  struct event * e = &events[fd - EVENT_FD_BASE];
  return e->used ? e : NULL;
}

static void moved(void)
{
  generation++;
  pthread_cond_broadcast(&changed);
}

static int e_owns(int fd)
{
  return fd >= EVENT_FD_BASE && fd < EVENT_FD_BASE + EVENT_FD_MAX &&
         events[fd - EVENT_FD_BASE].used;
}

static ssize_t e_read(int fd, void * buf, size_t n)
{
  struct event * e;
  uint64_t v;
  int err = 0;
  if (n < sizeof v) { errno = EINVAL; return -1; }
  pthread_mutex_lock(&lock);
  while ((e = event_of(fd)) != NULL && e->count == 0 && !e->nonblock)
    pthread_cond_wait(&changed, &lock);
  if (e == NULL) err = EBADF;
  else if (e->count == 0) err = EAGAIN;
  else {
    v = e->semaphore ? 1 : e->count;
    e->count -= v;
    moved();                              /* (a writer may wait for room) */
  }
  pthread_mutex_unlock(&lock);
  if (err) { errno = err; return -1; }
  memcpy(buf, &v, sizeof v);
  return sizeof v;
}

static ssize_t e_write(int fd, const void * buf, size_t n)
{
  struct event * e;
  uint64_t v;
  int err = 0;
  if (n < sizeof v) { errno = EINVAL; return -1; }
  memcpy(&v, buf, sizeof v);
  if (v == UINT64_MAX) { errno = EINVAL; return -1; }
  pthread_mutex_lock(&lock);
  while ((e = event_of(fd)) != NULL && v > UINT64_MAX - 1 - e->count && !e->nonblock)
    pthread_cond_wait(&changed, &lock);
  if (e == NULL) err = EBADF;
  else if (v > UINT64_MAX - 1 - e->count) err = EAGAIN;
  else if (v) { e->count += v; moved(); }
  pthread_mutex_unlock(&lock);
  if (err) { errno = err; return -1; }
  return sizeof v;
}

static int e_close(int fd)
{
  pthread_mutex_lock(&lock);
  events[fd - EVENT_FD_BASE].used = 0;
  moved();                                /* its readers: EBADF */
  pthread_mutex_unlock(&lock);
  return 0;
}

static int e_fcntl(int fd, int cmd, long arg)
{
  struct event * e = &events[fd - EVENT_FD_BASE];
  switch (cmd) {
  case F_GETFL: return O_RDWR | (e->nonblock ? O_NONBLOCK : 0);
  case F_SETFL: e->nonblock = (arg & O_NONBLOCK) != 0; return 0;
  case F_GETFD: return FD_CLOEXEC;
  case F_SETFD: return 0;
  default: errno = EINVAL; return -1;
  }
}

static short e_ready(int fd)
{
  struct event * e;
  short ev;
  pthread_mutex_lock(&lock);
  e = event_of(fd);
  ev = e == NULL ? POLLNVAL :
    (e->count ? POLLIN | POLLRDNORM : 0) |
    (e->count < UINT64_MAX - 1 ? POLLOUT | POLLWRNORM : 0);
  pthread_mutex_unlock(&lock);
  return ev;
}

static unsigned int e_generation(void)
{
  unsigned int g;
  pthread_mutex_lock(&lock);
  g = generation;
  pthread_mutex_unlock(&lock);
  return g;
}

/* until a counter moves after generation g, or ms (negative: no limit) */
static void e_wait(unsigned int g, long ms)
{
  struct timespec t;
  if (ms >= 0) {
    clock_gettime(CLOCK_MONOTONIC, &t);
    t.tv_sec += ms / 1000;
    t.tv_nsec += ms % 1000 * 1000000;
    if (t.tv_nsec >= 1000000000) { t.tv_nsec -= 1000000000; t.tv_sec++; }
  }
  pthread_mutex_lock(&lock);
  while (generation == g)
    if (ms < 0) pthread_cond_wait(&changed, &lock);
    else if (pthread_cond_timedwait(&changed, &lock, &t) != 0) break;
  pthread_mutex_unlock(&lock);
}

static const struct mynos_event_ops ops = {
  e_owns, e_read, e_write, e_close, e_fcntl, e_ready, e_generation, e_wait
};

int eventfd(unsigned int count, int flags)
{
  int i;
  if (flags & ~(EFD_SEMAPHORE | EFD_NONBLOCK | EFD_CLOEXEC)) { errno = EINVAL; return -1; }
  pthread_mutex_lock(&lock);
  if (__mynos_event_ops == NULL) {
    pthread_condattr_t a;
    pthread_condattr_init(&a);
    pthread_condattr_setclock(&a, CLOCK_MONOTONIC);
    pthread_cond_init(&changed, &a);
    pthread_condattr_destroy(&a);
    __mynos_event_ops = &ops;
  }
  for (i = 0; i < EVENT_FD_MAX && (events[i].used || __mynos_fd_named(EVENT_FD_BASE + i)); i++) ;
  if (i < EVENT_FD_MAX) {
    events[i].count = count;
    events[i].nonblock = (flags & EFD_NONBLOCK) != 0;
    events[i].semaphore = (flags & EFD_SEMAPHORE) != 0;
    events[i].used = 1;
  }
  pthread_mutex_unlock(&lock);
  if (i == EVENT_FD_MAX) { errno = EMFILE; return -1; }
  return EVENT_FD_BASE + i;
}

int eventfd_read(int fd, eventfd_t * v)
{
  return read(fd, v, sizeof *v) == sizeof *v ? 0 : -1;
}

int eventfd_write(int fd, eventfd_t v)
{
  return write(fd, &v, sizeof v) == sizeof v ? 0 : -1;
}
