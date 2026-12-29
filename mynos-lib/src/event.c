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
 *
 * timerfd: a time one waits for in the same way; poll ends its wait then.
 *
 * epoll: a list of descriptors kept here and given to poll at each wait,
 * so no faster than poll, and at most its 256. EPOLLET reports a descriptor
 * again once a read or a write of it has gone short (or EAGAIN), what a
 * program must go on until: data that comes before is not told twice.
 * EPOLLONESHOT as Linux. An epoll cannot wait on another epoll. What
 * another thread adds during a wait is seen within 100 ms.
 */

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/timerfd.h>
#include "fdhooks.h"
#include "inside.h"

static struct event {
  int used, nonblock, semaphore;
  uint64_t count;
  enum { COUNTER, TIMER, EPOLL, SOURCE } kind;
  const struct mynos_source * source;
  void * of;
  int clock;                    /* a timer's: when it ends (ns; 0: not set), */
  int64_t end, every;           /* then how often (0: once); count: the ends
                                   not read yet are found from the time */
  struct epoll * epoll;
} events[EVENT_FD_MAX];

struct epoll {
  int n, room;
  struct item { int fd; uint32_t want, seen; int off; epoll_data_t data; } * items;
};

static int64_t ns_now(int clock)
{
  struct timespec t;
  clock_gettime(clock, &t);
  return t.tv_sec * 1000000000LL + t.tv_nsec;
}

/* a timer's ends since the last read, counted (the lock held) */
static void timer_look(struct event * e)
{
  int64_t now;
  if (e->kind != TIMER || !e->end || (now = ns_now(e->clock)) < e->end) return;
  if (!e->every) { e->count++; e->end = 0; return; }
  e->count += (now - e->end) / e->every + 1;
  e->end += ((now - e->end) / e->every + 1) * e->every;
}

/* ms until a timer ends, rounded up; -1: never */
static long timer_ms(const struct event * e)
{
  int64_t left;
  if (e->kind != TIMER || !e->end) return -1;
  left = e->end - ns_now(e->clock);
  return left <= 0 ? 0 : (long)((left + 999999) / 1000000);
}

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
  if (events[fd - EVENT_FD_BASE].kind == SOURCE) {
    const struct mynos_source * s = events[fd - EVENT_FD_BASE].source;
    void * of = events[fd - EVENT_FD_BASE].of;
    for (;;) {
      unsigned int g = __mynos_event_ops->generation();
      ssize_t r = s->read(of, buf, n, events[fd - EVENT_FD_BASE].nonblock);
      if (r >= 0 || errno != EAGAIN || events[fd - EVENT_FD_BASE].nonblock) return r;
      if (__mynos_thread_due()) { errno = EINTR; return -1; }
      __mynos_event_ops->wait(g, -1);
      if (__mynos_thread_due()) { errno = EINTR; return -1; }
    }
  }
  if (n < sizeof v) { errno = EINVAL; return -1; }
  pthread_mutex_lock(&lock);
  while ((e = event_of(fd)) != NULL && (timer_look(e), e->count == 0) && !e->nonblock) {
    long ms = timer_ms(e);
    if (e->kind == EPOLL) break;
    if (__mynos_thread_due()) { err = EINTR; break; }    /* (cond.c) */
    if (ms < 0) pthread_cond_wait(&changed, &lock);
    else {
      struct timespec t;
      clock_gettime(CLOCK_MONOTONIC, &t);
      t.tv_sec += ms / 1000;
      t.tv_nsec += ms % 1000 * 1000000;
      if (t.tv_nsec >= 1000000000) { t.tv_nsec -= 1000000000; t.tv_sec++; }
      pthread_cond_timedwait(&changed, &lock, &t);
    }
  }
  if (err) ;
  else if (e == NULL) err = EBADF;
  else if (e->kind == EPOLL) err = EINVAL;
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
  e = &events[fd - EVENT_FD_BASE];
  if (e->kind == SOURCE && e->source->write) return e->source->write(e->of, buf, n, e->nonblock);
  if (n < sizeof v) { errno = EINVAL; return -1; }
  memcpy(&v, buf, sizeof v);
  if (v == UINT64_MAX) { errno = EINVAL; return -1; }
  pthread_mutex_lock(&lock);
  if ((e = event_of(fd)) != NULL && e->kind != COUNTER) {
    pthread_mutex_unlock(&lock);
    errno = EINVAL;
    return -1;
  }
  while ((e = event_of(fd)) != NULL && v > UINT64_MAX - 1 - e->count && !e->nonblock) {
    if (__mynos_thread_due()) { err = EINTR; break; }
    pthread_cond_wait(&changed, &lock);
  }
  if (err) ;
  else if (e == NULL) err = EBADF;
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
  if (events[fd - EVENT_FD_BASE].kind == SOURCE)
    events[fd - EVENT_FD_BASE].source->close(events[fd - EVENT_FD_BASE].of);
  if (events[fd - EVENT_FD_BASE].epoll) {
    free(events[fd - EVENT_FD_BASE].epoll->items);
    free(events[fd - EVENT_FD_BASE].epoll);
    events[fd - EVENT_FD_BASE].epoll = NULL;
  }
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

static int e_ioctl(int fd, int req, void * arg)
{
  struct event * e = &events[fd - EVENT_FD_BASE];
  if (e->kind == SOURCE && e->source->ioctl) return e->source->ioctl(e->of, req, arg);
  errno = ENOTTY;
  return -1;
}

static short e_ready(int fd)
{
  struct event * e;
  short ev;
  if (events[fd - EVENT_FD_BASE].kind == SOURCE)
    return events[fd - EVENT_FD_BASE].source->ready(events[fd - EVENT_FD_BASE].of);
  pthread_mutex_lock(&lock);
  if ((e = event_of(fd)) != NULL) timer_look(e);
  ev = e == NULL || e->kind == EPOLL ? POLLNVAL :
    e->kind == TIMER ? (e->count ? POLLIN | POLLRDNORM : 0) :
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
  while (generation == g && !__mynos_thread_due())     /* (the caller looks: poll) */
    if (ms < 0) pthread_cond_wait(&changed, &lock);
    else if (pthread_cond_timedwait(&changed, &lock, &t) != 0) break;
  pthread_mutex_unlock(&lock);
}

static long e_due(int fd)
{
  struct event * e;
  long ms;
  pthread_mutex_lock(&lock);
  ms = (e = event_of(fd)) == NULL ? -1 : timer_ms(e);
  pthread_mutex_unlock(&lock);
  return ms;
}

static const struct mynos_event_ops ops = {
  e_owns, e_read, e_write, e_close, e_fcntl, e_ready, e_generation, e_wait, e_due, e_ioctl
};

static struct event * of_kind(int fd, int kind);

/* a fork while another thread (a pty's) holds the lock: the child has it
   free, and nobody waiting */
static void changed_init(void)
{
  pthread_condattr_t a;
  pthread_condattr_init(&a);
  pthread_condattr_setclock(&a, CLOCK_MONOTONIC);
  pthread_cond_init(&changed, &a);
  pthread_condattr_destroy(&a);
}
static void before_fork(void) { pthread_mutex_lock(&lock); }
static void parent_forked(void) { pthread_mutex_unlock(&lock); }
static void child_forked(void) { pthread_mutex_unlock(&lock); changed_init(); }

static int new_event(int kind, unsigned int count, int nonblock, int semaphore, int clock,
                     struct epoll * ep)
{
  int i;
  pthread_mutex_lock(&lock);
  if (__mynos_event_ops == NULL) {
    changed_init();
    pthread_atfork(before_fork, parent_forked, child_forked);
    __mynos_event_ops = &ops;
  }
  for (i = 0; i < EVENT_FD_MAX && events[i].used; i++) ;
  if (i < EVENT_FD_MAX) {
    memset(&events[i], 0, sizeof events[i]);
    events[i].kind = kind;
    events[i].count = count;
    events[i].nonblock = nonblock;
    events[i].semaphore = semaphore;
    events[i].clock = clock;
    events[i].epoll = ep;
    events[i].used = 1;
  }
  pthread_mutex_unlock(&lock);
  if (i == EVENT_FD_MAX) { errno = EMFILE; return -1; }
  return EVENT_FD_BASE + i;
}

int __mynos_source_fd(const struct mynos_source * s, void * of, int nonblock)
{
  int fd = new_event(COUNTER, 0, nonblock, 0, 0, NULL), n = __mynos_number(fd);
  if (n < 0) return -1;                 /* (of still the caller's) */
  events[fd - EVENT_FD_BASE].of = of;
  events[fd - EVENT_FD_BASE].source = s;
  events[fd - EVENT_FD_BASE].kind = SOURCE;
  return n;
}

void * __mynos_source_of(int fd, const struct mynos_source * s)
{
  struct event * e;
  void * of;
  pthread_mutex_lock(&lock);
  e = of_kind(fd, SOURCE);
  of = e && e->source == s ? e->of : NULL;
  pthread_mutex_unlock(&lock);
  if (!of) errno = EINVAL;
  return of;
}

void * __mynos_source_opened(int of, const struct mynos_source * s)
{
  struct event * e = &events[of - EVENT_FD_BASE];
  return e_owns(of) && e->kind == SOURCE && e->source == s ? e->of : NULL;
}

void __mynos_events_moved(void)
{
  pthread_mutex_lock(&lock);
  moved();
  pthread_mutex_unlock(&lock);
}

int eventfd(unsigned int count, int flags)
{
  if (flags & ~(EFD_SEMAPHORE | EFD_NONBLOCK | EFD_CLOEXEC)) { errno = EINVAL; return -1; }
  return __mynos_number(new_event(COUNTER, count, (flags & EFD_NONBLOCK) != 0, (flags & EFD_SEMAPHORE) != 0, 0, NULL));
}

/* ---- timerfd ---- */

int timerfd_create(int clock, int flags)
{
  if ((clock != CLOCK_REALTIME && clock != CLOCK_MONOTONIC && clock != CLOCK_BOOTTIME) ||
      (flags & ~(TFD_NONBLOCK | TFD_CLOEXEC))) { errno = EINVAL; return -1; }
  return __mynos_number(new_event(TIMER, 0, (flags & TFD_NONBLOCK) != 0, 0,
                                  clock == CLOCK_REALTIME ? clock : CLOCK_MONOTONIC, NULL));
}

/* a program's number: what it opened, if it is of this kind (the lock held) */
static struct event * of_kind(int fd, int kind)
{
  fd = __mynos_dup_of(fd);
  if (!e_owns(fd)) { errno = fd < 0 || fd >= FDS ? EBADF : EINVAL; return NULL; }
  if (events[fd - EVENT_FD_BASE].kind != kind) { errno = EINVAL; return NULL; }
  return &events[fd - EVENT_FD_BASE];
}

static void timer_left(struct event * e, struct itimerspec * o)
{
  int64_t left;
  timer_look(e);
  left = e->end ? e->end - ns_now(e->clock) : 0;
  if (e->end && left <= 0) left = 1;
  o->it_value.tv_sec = left / 1000000000;
  o->it_value.tv_nsec = left % 1000000000;
  o->it_interval.tv_sec = e->every / 1000000000;
  o->it_interval.tv_nsec = e->every % 1000000000;
}

static int time_ok(const struct timespec * t)
{
  return t->tv_sec >= 0 && t->tv_nsec >= 0 && t->tv_nsec < 1000000000;
}

int timerfd_settime(int fd, int flags, const struct itimerspec * v, struct itimerspec * old)
{
  struct event * e;
  int64_t first;
  if (!time_ok(&v->it_value) || !time_ok(&v->it_interval) || (flags & ~TFD_TIMER_ABSTIME)) {
    errno = EINVAL;                       /* (no TFD_TIMER_CANCEL_ON_SET) */
    return -1;
  }
  pthread_mutex_lock(&lock);
  if ((e = of_kind(fd, TIMER)) != NULL) {
    if (old) timer_left(e, old);
    first = v->it_value.tv_sec * 1000000000LL + v->it_value.tv_nsec;
    e->count = 0;
    e->every = v->it_interval.tv_sec * 1000000000LL + v->it_interval.tv_nsec;
    e->end = !first ? 0 : flags & TFD_TIMER_ABSTIME ? first : ns_now(e->clock) + first;
    moved();                              /* (who waits looks at it again) */
  }
  pthread_mutex_unlock(&lock);
  return e ? 0 : -1;
}

int timerfd_gettime(int fd, struct itimerspec * v)
{
  struct event * e;
  pthread_mutex_lock(&lock);
  if ((e = of_kind(fd, TIMER)) != NULL) timer_left(e, v);
  pthread_mutex_unlock(&lock);
  return e ? 0 : -1;
}

/* ---- epoll ---- */

/* as many as a process may have open (each an fd's number); poll's
   array on the stack up to EPOLL_STACK, then on the heap: wineserver keeps
   all its clients' pipes in one epoll (mynos-m3mx.20) */
#define EPOLL_ITEMS FD_MAX
#define EPOLL_STACK 256

static void forget(int fd)
{
  int i, k;
  pthread_mutex_lock(&lock);
  for (i = 0; i < EVENT_FD_MAX; i++) {
    struct epoll * p = events[i].used ? events[i].epoll : NULL;
    for (k = 0; p && k < p->n; k++)
      if (p->items[k].fd == fd) p->items[k--] = p->items[--p->n];
  }
  pthread_mutex_unlock(&lock);
}

int epoll_create1(int flags)
{
  struct epoll * p;
  int fd;
  if (flags & ~EPOLL_CLOEXEC) { errno = EINVAL; return -1; }
  if ((p = calloc(1, sizeof *p)) == NULL) return -1;
  __mynos_on_close = forget;
  if ((fd = new_event(EPOLL, 0, 0, 0, 0, p)) < 0) free(p);
  return __mynos_number(fd);
}

int epoll_create(int size)
{
  if (size <= 0) { errno = EINVAL; return -1; }
  return epoll_create1(0);
}

int epoll_ctl(int ep, int op, int fd, struct epoll_event * ev)
{
  struct event * e;
  struct epoll * p;
  int i, err = 0;
  if (fcntl(fd, F_GETFL) < 0) { errno = EBADF; return -1; }
  pthread_mutex_lock(&lock);
  if ((e = of_kind(ep, EPOLL)) == NULL) err = errno;
  else {
    int of = __mynos_dup_of(fd);
    p = e->epoll;
    for (i = 0; i < p->n && p->items[i].fd != fd; i++) ;
    if (e_owns(of) && events[of - EVENT_FD_BASE].kind == EPOLL) err = EINVAL;
    else if (op == EPOLL_CTL_ADD && i < p->n) err = EEXIST;
    else if (op != EPOLL_CTL_ADD && i == p->n) err = ENOENT;
    else if (op == EPOLL_CTL_DEL) p->items[i] = p->items[--p->n];
    else if (op != EPOLL_CTL_ADD && op != EPOLL_CTL_MOD) err = EINVAL;
    else if (p->n == EPOLL_ITEMS && i == p->n) err = ENOSPC;
    else {
      if (i == p->room) {
        struct item * more = realloc(p->items, (p->room + 16) * sizeof *more);
        if (more) { p->items = more; p->room += 16; } else err = ENOMEM;
      }
      if (!err) {
        p->items[i].fd = fd;
        p->items[i].want = ev->events;
        p->items[i].seen = 0;
        p->items[i].off = 0;
        p->items[i].data = ev->data;
        if (i == p->n) p->n++;
      }
    }
  }
  pthread_mutex_unlock(&lock);
  if (err) { errno = err; return -1; }
  return 0;
}

/* (EPOLLIN... are POLLIN... by value) */
#define EVENTS (EPOLLIN | EPOLLPRI | EPOLLOUT | EPOLLRDNORM | EPOLLWRNORM | EPOLLRDHUP)

/* (run: __mynos_signals_run when the wait began: a handler that runs between
   two of its polls ends it too; *heap, *room: the array past EPOLL_STACK,
   the caller's to free) */
static int epoll_since_in(int ep, struct epoll_event * out, int max, int timeout, unsigned int run,
                          struct pollfd ** heap, int * room)
{
  int64_t end = timeout > 0 ? ns_now(CLOCK_MONOTONIC) / 1000000 + timeout : 0;
  struct pollfd on_stack[EPOLL_STACK];
  if (max <= 0) { errno = EINVAL; return -1; }
  for (;;) {
    struct pollfd * fds = on_stack;
    struct event * e;
    int i, k, n, got = 0;
    long left = timeout;
    pthread_mutex_lock(&lock);
    if ((e = of_kind(ep, EPOLL)) == NULL) { pthread_mutex_unlock(&lock); return -1; }
    n = e->epoll->n;
    if (n > EPOLL_STACK) {
      if (n > *room) {
        struct pollfd * more = realloc(*heap, n * sizeof *more);
        if (more == NULL) { pthread_mutex_unlock(&lock); errno = ENOMEM; return -1; }
        *heap = more;
        *room = n;
      }
      fds = *heap;
    }
    for (i = 0; i < n; i++) {
      struct item * t = &e->epoll->items[i];
      int of = __mynos_dup_of(t->fd);
      if (t->want & EPOLLET && of >= 0 && of < FDS) {
        unsigned char d = __atomic_exchange_n(&__mynos_drained[of], 0, __ATOMIC_ACQ_REL);
        for (k = 0; d && k < n; k++)      /* (all of this one's numbers) */
          if (__mynos_dup_of(e->epoll->items[k].fd) == of) e->epoll->items[k].seen &= ~d;
      }
    }
    for (i = 0; i < n; i++) {
      struct item * t = &e->epoll->items[i];
      uint32_t hidden = t->want & EPOLLET ? t->seen : 0;
      fds[i].fd = t->off || (hidden & (EPOLLHUP | EPOLLERR)) ? -1 : t->fd;
      fds[i].events = (t->want & EVENTS) & ~hidden;
      fds[i].revents = 0;
    }
    pthread_mutex_unlock(&lock);
    if (timeout > 0 && (left = end - ns_now(CLOCK_MONOTONIC) / 1000000) < 0) left = 0;
    if (__mynos_poll_since(fds, n, left < 0 || left > 100 ? 100 : (int)left, run) < 0) return -1;
    pthread_mutex_lock(&lock);
    if ((e = of_kind(ep, EPOLL)) == NULL) { pthread_mutex_unlock(&lock); return -1; }
    for (i = 0; i < n && got < max; i++) {
      uint32_t r = (uint16_t)fds[i].revents;
      if (fds[i].fd < 0 || !r || (r & POLLNVAL)) continue;
      for (k = 0; k < e->epoll->n && e->epoll->items[k].fd != fds[i].fd; k++) ;
      if (k == e->epoll->n || e->epoll->items[k].off) continue;     /* removed meanwhile */
      out[got].events = r;
      out[got++].data = e->epoll->items[k].data;
      e->epoll->items[k].seen |= r;
      if (e->epoll->items[k].want & EPOLLONESHOT) e->epoll->items[k].off = 1;
    }
    /* (those reported first go last: each has its turn when max is small) */
    if (got == max && e->epoll->n > 1) {
      struct item first = e->epoll->items[0];
      memmove(e->epoll->items, e->epoll->items + 1, (e->epoll->n - 1) * sizeof first);
      e->epoll->items[e->epoll->n - 1] = first;
    }
    pthread_mutex_unlock(&lock);
    if (got || timeout == 0 || (timeout > 0 && left <= 100 && ns_now(CLOCK_MONOTONIC) / 1000000 >= end))
      return got;
  }
}

static int epoll_since(int ep, struct epoll_event * out, int max, int timeout, unsigned int run)
{
  struct pollfd * heap = NULL;
  int room = 0, r = epoll_since_in(ep, out, max, timeout, run, &heap, &room);
  free(heap);
  return r;
}

int epoll_pwait(int ep, struct epoll_event * out, int max, int timeout, const sigset_t * mask)
{
  sigset_t old;
  unsigned int run = __atomic_load_n(&__mynos_signals_run, __ATOMIC_ACQUIRE);
  int r;
  if (mask && __mynos_mask_set) __mynos_mask_set(mask, &old);
  r = epoll_since(ep, out, max, timeout, run);
  if (mask && __mynos_mask_set) __mynos_mask_set(&old, NULL);
  return r;
}

int epoll_wait(int ep, struct epoll_event * out, int max, int timeout)
{
  return epoll_since(ep, out, max, timeout, __atomic_load_n(&__mynos_signals_run, __ATOMIC_ACQUIRE));
}

int eventfd_read(int fd, eventfd_t * v)
{
  return read(fd, v, sizeof *v) == sizeof *v ? 0 : -1;
}

int eventfd_write(int fd, eventfd_t v)
{
  return write(fd, &v, sizeof v) == sizeof v ? 0 : -1;
}
