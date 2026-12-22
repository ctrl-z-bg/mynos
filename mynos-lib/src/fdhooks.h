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
 * Descriptors that are not files (fileio.c): the sockets (socket.c) set
 * __mynos_sock_ops when a program makes its first one, and read, write,
 * close, lseek, fstat, poll, fcntl and ioctl pass their descriptors to it.
 * A program that makes no socket does not link socket.c. The eventfds
 * (event.c) the same way: __mynos_event_ops.
 */

#ifndef __MYNOS_FDHOOKS_H__
#define __MYNOS_FDHOOKS_H__

#include <sys/types.h>
#include <sys/stat.h>

/* the sockets' descriptors: after the files' (fileio.c: FD_BASE 20,
   FD_MAX 256) */
#define SOCK_FD_BASE 276
#define SOCK_FD_MAX  64                   /* (netd polls as many at once) */

struct mynos_sock_ops {
  int (*owns)(int fd);
  ssize_t (*read)(int fd, void * buf, size_t count);
  ssize_t (*write)(int fd, const void * buf, size_t count);
  int (*close)(int fd);
  int (*fstat)(int fd, struct stat * st);
  /* the poll events of n sockets (of those asked for, and POLLHUP,
     POLLERR, POLLNVAL), waiting up to timeout_ms (0: none, -1: no limit)
     for one of them; how many have some */
  int (*poll)(const int * fds, const short * events, int n, int timeout_ms,
              short * revents);
  /* F_GETFL, F_SETFL (O_NONBLOCK), F_GETFD, F_SETFD */
  int (*fcntl)(int fd, int cmd, long arg);
};

extern const struct mynos_sock_ops * __mynos_sock_ops;

/* the eventfds' descriptors (event.c): after the sockets' */
#define EVENT_FD_BASE (SOCK_FD_BASE + SOCK_FD_MAX)
#define EVENT_FD_MAX  256

struct mynos_event_ops {
  int (*owns)(int fd);
  ssize_t (*read)(int fd, void * buf, size_t count);
  ssize_t (*write)(int fd, const void * buf, size_t count);
  int (*close)(int fd);
  int (*fcntl)(int fd, int cmd, long arg);
  short (*ready)(int fd);                 /* its poll events now */
  /* poll's wait: the generation read before the descriptors are looked
     at, then a wait until it moves, or ms (negative: no limit) */
  unsigned int (*generation)(void);
  void (*wait)(unsigned int generation, long ms);
};

extern const struct mynos_event_ops * __mynos_event_ops;

/* the descriptors dup gives (fileio.c), after the eventfds'; every number a
   program may have is below FDS. __mynos_dup_of: what a number stands for,
   itself unless dup or dup2 gave it another's (FDS, which nothing is: closed).
   __mynos_fd_named: a number that stands for something else, or that is
   closed while others stand for what it was: not to be given again */
#define DUP_FD_BASE (EVENT_FD_BASE + EVENT_FD_MAX)
#define DUP_FD_MAX  64
#define FDS         (DUP_FD_BASE + DUP_FD_MAX)

int __mynos_fd_named(int fd);
int __mynos_dup_of(int fd);

#endif
