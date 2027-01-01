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
 * A pseudo-terminal's slave, /dev/pts/N (doc/decisions/pty.md): a terminal
 * whose console service is ptsN, which the program that has the master
 * serves (pty.c) in console/1 as a Terminal window does its own. A
 * descriptor of one is a source (event.c). On 0, 1 or 2 of a program
 * started, it is named in MYNOS_CONSOLE, as any program's console.
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>
#include <utmp.h>
#include <sys/ioctl.h>
#include <mynos.h>
#include <mynos_registry.h>
#include "fdhooks.h"
#include "own_alloc.h"

int (*__mynos_ptmx)(int flags);
void (*__mynos_pts_local)(const char * name, int more);
void (*__mynos_pts_child)(const char * name, int pid);
int (*__mynos_pts_size)(const char * name, const void * winsize);
char __mynos_tty[16];
/* this process's controlling terminal, the one it opened as the leader of a
   session with none (as on Linux) or took with TIOCSCTTY: a console's name,
   or "" (then /dev/tty is whichever of 0, 1, 2 is a terminal). A fork's
   child has it too, setsid leaves it (__mynos_session_begins) */
static char ctty[64];
static int new_session;

struct slave {
  char name[64];                        /* its service */
  int port;
  struct termios tio;
};

static short s_ready(void * of)
{
  struct slave * s = of;
  return (__mynos_console_ready(s->port) ? POLLIN | POLLRDNORM : 0) | POLLOUT | POLLWRNORM;
}

static ssize_t s_read(void * of, void * buf, size_t n, int nonblock)
{
  struct slave * s = of;
  if (nonblock && !__mynos_console_ready(s->port)) { errno = EAGAIN; return -1; }
  return __mynos_console_read(s->port, buf, n);
}

static ssize_t s_write(void * of, const void * buf, size_t n, int nonblock)
{
  (void)nonblock;
  return __mynos_console_write(((struct slave *)of)->port, buf, n);
}

static void s_close(void * of)
{
  struct slave * s = of;
  if (__mynos_pts_local) __mynos_pts_local(s->name, -1);
  free(s);
}

static int s_ioctl(void * of, int req, void * arg)
{
  struct slave * s = of;
  switch (req) {
  case TIOCSCTTY:                       /* this process's console from now on */
    strcpy(__mynos_tty, s->name);
    strcpy(ctty, s->name);
    __mynos_console_is(s->name, &s->tio);
    mynos_consoleForeground(getpid());
    return 0;
  case TIOCGPTN: *(unsigned int *)arg = atoi(s->name + 3); return 0;
  case TIOCSWINSZ:
    if (__mynos_pts_size && __mynos_pts_size(s->name, arg) == 0) return 0;
    errno = EINVAL;                     /* (the master's, in another program) */
    return -1;
  }
  return __mynos_console_ioctl(s->port, &s->tio, req, arg);
}

static const struct mynos_source slave_source = { s_ready, s_read, s_close, s_write, s_ioctl };

/* the service of /dev/pts/N, or 0 */
static int service_of(const char * path, char * name)
{
  int i;
  if (strncmp(path, "/dev/pts/", 9)) return 0;
  for (i = 9; path[i] >= '0' && path[i] <= '9'; i++) ;
  if (i == 9 || i > 15 || path[i]) return 0;
  strcat(strcpy(name, "pts"), path + 9);
  return 1;
}

int __mynos_console_fd(const char * name, int flags);

int __mynos_pts_open(const char * path, int flags)
{
  struct slave * s;
  char name[16];
  int port, fd;
  if (!strcmp(path, "/dev/ptmx")) {
    if (__mynos_ptmx) return __mynos_ptmx(flags);
    errno = ENOENT;                     /* (pty.c's functions not in it) */
    return -1;
  }
  /* (the names ttyname gives a console of its own: the system's, a
     Terminal window's) */
  if (!strcmp(path, "/dev/console")) return __mynos_console_fd("console", flags);
  if (!strncmp(path, "/dev/term", 9) && path[9] >= '0' && path[9] <= '9' && !strchr(path + 5, '/'))
    return __mynos_console_fd(path + 5, flags);
  if (!service_of(path, name)) return -2;
  if ((port = mynos_registryLookUp(name)) < 0) { errno = ENOENT; return -1; }
  if ((s = calloc(1, sizeof *s)) == NULL) return -1;
  strcpy(s->name, name);
  s->port = port;
  __mynos_console_termios(&s->tio);
  if ((fd = __mynos_source_fd(&slave_source, s, (flags & O_NONBLOCK) != 0)) < 0) { free(s); return -1; }
  if (__mynos_pts_local) __mynos_pts_local(name, 1);
  fcntl(fd, F_SETFD, flags & O_CLOEXEC ? FD_CLOEXEC : 0);
  if (!(flags & O_NOCTTY) && !ctty[0] && getsid(0) == getpid() &&
      (new_session || !(isatty(0) || isatty(1) || isatty(2))))
    strcpy(ctty, name);
  return fd;
}

void __mynos_session_begins(void)
{
  ctty[0] = 0;
  new_session = 1;
}

/* /dev/tty: a descriptor of the controlling terminal; -2 if there is none
   that we know, -1 with errno */
int __mynos_ctty_open(int flags)
{
  int fd;
  if (!ctty[0]) return -2;
  if ((fd = __mynos_console_fd(ctty, flags)) < 0 && errno == ENOENT) errno = ENXIO;   /* (gone) */
  return fd;
}

/* a descriptor of the console service NAME: a terminal passed in a local
   socket (SCM_RIGHTS, socket.c), a pseudo-terminal's or a window's or the
   system console's, as /dev/pts/N's */
int __mynos_console_fd(const char * name, int flags)
{
  struct slave * s;
  int port, fd;
  if (strlen(name) >= sizeof s->name) { errno = ENAMETOOLONG; return -1; }
  if ((port = mynos_registryLookUp((char *)name)) < 0) { errno = ENOENT; return -1; }
  if ((s = calloc(1, sizeof *s)) == NULL) return -1;
  strcpy(s->name, name);
  s->port = port;
  __mynos_console_termios(&s->tio);
  if ((fd = __mynos_source_fd(&slave_source, s, (flags & O_NONBLOCK) != 0)) < 0) { free(s); return -1; }
  if (__mynos_pts_local) __mynos_pts_local(name, 1);
  fcntl(fd, F_SETFD, flags & O_CLOEXEC ? FD_CLOEXEC : 0);
  return fd;
}

const char * __mynos_pts_name(int of)
{
  struct slave * s = __mynos_source_opened(of, &slave_source);
  return s ? s->name : NULL;
}

int login_tty(int fd)
{
  int i;
  setsid();
  if (ioctl(fd, TIOCSCTTY, (char *)0)) return -1;
  for (i = 0; i <= 2; i++) dup2(fd, i);
  if (fd > 2) close(fd);
  return 0;
}

int ttyname_r(int fd, char * s, size_t n)
{
  const char * name = __mynos_pts_name(__mynos_dup_of(fd));
  char path[80];
  if (!isatty(fd)) return errno = ENOTTY;
  if (!name) name = getenv("MYNOS_CONSOLE");
  /* (a console of its own: its name, not /dev/tty, which is any process's
     own terminal: tmux refuses it) */
  if (name && !strncmp(name, "pts", 3) && name[3] >= '0' && name[3] <= '9')
    snprintf(path, sizeof path, "/dev/pts/%s", name + 3);
  else if (name && name[0]) snprintf(path, sizeof path, "/dev/%s", name);
  else strcpy(path, "/dev/console");
  if (strlen(path) >= n) return errno = ERANGE;
  strcpy(s, path);
  return 0;
}

char * ttyname(int fd)
{
  static char s[80];
  return ttyname_r(fd, s, sizeof s) ? NULL : s;
}
