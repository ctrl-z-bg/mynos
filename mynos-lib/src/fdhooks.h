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

#include <signal.h>
#include <sys/types.h>
#include <sys/stat.h>

/* a program's descriptors are numbers below NUMBERS (select's FD_SETSIZE);
   the names of what libmynos opened begin there (__mynos_dup_of, below):
   the files' first FD_LOW, then the sockets', the eventfds', and the files'
   others (FILE_NAME, FILE_SLOT). The names go to a program run (MYNOS_FDS,
   MYNOS_SOCKS), which may have an older libmynos: those it knew stay where
   they were when files had 256 slots (mynos-m3mx.18) */
#define NUMBERS      1024
#define FD_BASE      NUMBERS
#define FD_MAX       1024                 /* 3 of them kept for 0-2's redirections */
#define FD_LOW       256
#define SOCK_FD_BASE (FD_BASE + FD_LOW)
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
  /* a fork: FORK_BEFORE in the parent; FORK_CHILD in the child, which takes
     its parent's; FORK_TAKEN in the parent: whether the child, pid, has */
  int (*fork)(int when, int pid);
  /* an AF_UNIX socket: 1, and the pipes it is made of (-1: none); else 0 */
  int (*local)(int fd, int * in, int * out);
  /* execve: the sockets of keep (by their place) told to the new program,
     in *var ("MYNOS_SOCKS=...", malloc's; NULL: none); -1 with errno */
  int (*exec)(const unsigned char * keep, char ** var);
  /* an interface ioctl (SIOCGIF*, SIOCSIF*, SIOCADDRT) on a socket: 0
     or -1 (errno); 1: not one (mynos-7wqy.16) */
  int (*ifreq)(unsigned long req, void * arg);
  /* SCM_RIGHTS of a socket (mynos-m3mx.14): an AF_UNIX one offered as a
     record ("S ...", at most size bytes), or -1 with errno; one taken from
     such a record: its number, or -1 */
  int (*offer)(int fd, char * rec, int size);
  int (*take)(const char * rec, int cloexec);
};
#define FORK_BEFORE 0
#define FORK_CHILD  1
#define FORK_TAKEN  2

extern const struct mynos_sock_ops * __mynos_sock_ops;

/* what a fork does with the descriptors is set up (fileio.c): called when a
   program makes its first file or socket */
void __mynos_fork_ready(void);

/* a pipe of tmpfs by its name (fileio.c), made if make, and one without:
   not numbers of the program's (a socket's own); and
   what a pipe's descriptor would be answered at once (FS_CAN_READ...) */
int __mynos_pipe(const char * name, int flags, int make);
int __mynos_pipes(int p[2], int flags);
int __mynos_pipe_ready(int fd);

/* what a program started gets on its descriptors (posix_spawn.c). share: an
   open file's descriptor made for it, into s, "SERVICE:FD:FLAGS" (flags:
   open's, + "p" a pipe's), and its path; 0, 1 for a number that is the
   console's, -1 not open. give: it is the child's; drop: no child */
int __mynos_share_fd(int fd, char * s, int size, char * path, int plen);
void __mynos_give_fd(const char * s, int pid);
/* signals (signals.c). on: the program has a handler for one; run: how many
   times one sent to the process has run, own_runs: one sent to this thread,
   on it: what waits in the library looks whether their sum (runs) moved,
   and ends its wait with EINTR. A handler run on another thread for a
   signal sent to that thread ends no wait here (mynos-m3mx.11) */
extern int __mynos_signals_on;
extern unsigned int __mynos_signals_run;
extern __thread volatile unsigned int __mynos_own_runs;
extern volatile int __mynos_thread_signals;        /* (inside.h: no thread-local before) */
static inline unsigned int __mynos_runs(void)
{
  return __atomic_load_n(&__mynos_signals_run, __ATOMIC_ACQUIRE) +
         (__mynos_thread_signals ? __mynos_own_runs : 0);
}
/* the main thread waits (how: 1, 2 in a read of the console), looks whether
   a handler is offered to it (it runs here, and may not return), waits no
   more. Only with __mynos_signals_on: signals.c is not in every program */
void __mynos_wait_begin(int how) __attribute__((weak));
void __mynos_wait_look(void) __attribute__((weak));
void __mynos_wait_end(void) __attribute__((weak));
/* the calling thread's mask of signals (pthread_sigmask's, signals.c): weak,
   so that ppoll and pselect do not bring signals.c to every program */
void __mynos_mask_set(const sigset_t * set, sigset_t * old) __attribute__((weak));
/* poll (fileio.c), which ends with EINTR if a handler has run since run, a
   __mynos_runs() read before */
struct pollfd;
int __mynos_poll_since(struct pollfd * fds, unsigned long nfds, int timeout, unsigned int run);

/* a descriptor of another file's (signalfd), kept with the eventfds:
   poll's events now; a read, -1 with EAGAIN if it would wait; moved: poll
   and the reads look again */
struct mynos_source {
  short (*ready)(void * of);
  ssize_t (*read)(void * of, void * buf, size_t n, int nonblock);
  void (*close)(void * of);
  /* a terminal's (pts.c, pty.c); NULL: none */
  ssize_t (*write)(void * of, const void * buf, size_t n, int nonblock);
  int (*ioctl)(void * of, int req, void * arg);
};
int __mynos_source_fd(const struct mynos_source * s, void * of, int nonblock);
void * __mynos_source_of(int fd, const struct mynos_source * s);
/* the same of what a number opened (__mynos_dup_of's), its own closed or not */
void * __mynos_source_opened(int of, const struct mynos_source * s);
void __mynos_events_moved(void);

/* the numbers to close when the program becomes another (FD_CLOEXEC) */
extern unsigned char __mynos_cloexec[];

/* execve (exec.c), of the descriptors: the variables that tell the new
   program those it has (0, or -1 with errno: undo it then too); undone, the
   program not found or refused; and the others closed, at the last moment */
struct mynos_exec {
  char * fds, * socks, * std[3];        /* MYNOS_FDS=..., or NULL */
  const char * console;                 /* a pseudo-terminal's, on 0, 1 or 2 */
  struct { int service, fd; } * more;   /* descriptors made for it */
  int nmore;
};
int __mynos_exec_fds(struct mynos_exec * x);
void __mynos_exec_undo(struct mynos_exec * x);
void __mynos_exec_close(void);
/* the path a file was opened by, or NULL */
const char * __mynos_fd_path(int fd);
/* the variable that names the console of a program to start, into s, or ""
   (posix_spawn.c): tty's, a pseudo-terminal on its 0, 1 or 2, or the one this
   program took as its own (TIOCSCTTY), whatever envp says; else ours if envp
   names none. 1: envp's is not to be passed */
int __mynos_console_for(char * const envp[], const char * tty, char * s, int size);
/* the pseudo-terminal this program took as its own, or "" */
extern char __mynos_tty[];
/* terminals (pts.c): /dev/pts/N is the console service ptsN. A console's
   service by its port (fileio.c): read, written, asked; a terminal ioctl
   on it, its settings in *t */
struct termios;
ssize_t __mynos_console_read(int port, void * buf, size_t n);
ssize_t __mynos_console_write(int port, const void * buf, size_t n);
int __mynos_console_ready(int port);
int __mynos_console_ioctl(int port, struct termios * t, int req, void * arg);
void __mynos_console_termios(struct termios * t);
/* this process's console is name's now, its settings t */
void __mynos_console_is(const char * name, const struct termios * t);
/* a slave opened by its path, -2: not such a path; the console service a
   descriptor (what a number opened) is a slave of, or NULL */
int __mynos_pts_open(const char * path, int flags);
/* /dev/tty's terminal, if the process has a controlling one that it opened or
   took: a descriptor, -1 with errno, or -2; setsid's part (groups.c) */
int __mynos_ctty_open(int flags);
void __mynos_session_begins(void);
int __mynos_console_fd(const char * name, int flags);   /* pts.c: a console service's descriptor */
int __mynos_fd_offer(int fd, char * rec, int size);     /* fileio.c: SCM_RIGHTS */
int __mynos_fd_take(const char * rec, int cloexec);
/* the same, the descriptor kept the library's own (no number: a socket's pipe) */
int __mynos_fd_take_inner(const char * rec);
void __mynos_fd_unoffer(const char * rec);
int __mynos_open_hidden(const char * path, int flags, int mode);
const char * __mynos_pts_name(int of);
/* what the master's side does (pty.c), if it is in the program: a master
   (/dev/ptmx); a slave of a master of ours opened or closed; its size */
extern int (*__mynos_ptmx)(int flags);
extern void (*__mynos_pts_local)(const char * name, int more);
extern void (*__mynos_pts_child)(const char * name, int pid);   /* it has it */
extern int (*__mynos_pts_size)(const char * name, const void * winsize);
/* how a program's file is run (posix_spawn.c): #!, /bin/sh; 0 or errno. argv
   has room for four more */
int __mynos_command(char * path, int size, char ** argv, const char * given, int depth);
const char * __mynos_own_exe(const char * path);   /* names.c: /proc/self/exe's file, or NULL */
int __mynos_handlers_here(void);          /* signals.c */
unsigned int __mynos_handlers_cut(void);
/* the room argv must have beyond its own: a script's line adds so many at
   most, three times (a script whose interpreter is one) */
#define COMMAND_ARGS 16
#define COMMAND_ROOM (3 * COMMAND_ARGS)
const char * __mynos_umask_var(char buf[24]);            /* names.c */
/* become path's program (spawn.c), last called when nothing can fail: an
   errno value if it cannot be */
int __mynos_become(const char * path, char ** argv, char ** envp, void (*last)(void));

int __mynos_spawn_in(const char * path, char ** argv, char ** envp, const char * cwd);

/* the eventfds' names (event.c): after the sockets' */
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
  /* ms until it is ready by itself (a timerfd), or -1 */
  long (*due)(int fd);
  int (*ioctl)(int fd, int req, void * arg);
};

extern const struct mynos_event_ops * __mynos_event_ops;

/* A program's numbers are below NUMBERS, each the lowest one free when it was
   given. What libmynos opened has a name of its own, by its kind, from
   NUMBERS up to FDS: a file's, a socket's, an eventfd's. __mynos_dup_of: what
   a number stands for (FDS, which nothing is: closed); a name is itself, so
   the calls take libmynos's own names too. __mynos_number: a number for what
   was opened (what it has of O_CLOEXEC goes to the number); none left: it is
   closed, -1 */
#define FD_HIGH_BASE (EVENT_FD_BASE + EVENT_FD_MAX)
#define FDS (FD_HIGH_BASE + FD_MAX - FD_LOW)

/* a file's slot, its name, and back (-1: not a file's name) */
#define FILE_NAME(slot) ((slot) < FD_LOW ? FD_BASE + (slot) : FD_HIGH_BASE + (slot) - FD_LOW)
#define FILE_SLOT(name) ((name) >= FD_BASE && (name) < FD_BASE + FD_LOW ? (name) - FD_BASE : \
                         (name) >= FD_HIGH_BASE && (name) < FDS ? (name) - FD_HIGH_BASE + FD_LOW : -1)

int __mynos_number(int of);

/* signals.c and faults.c */
struct sigaction;
/* sigaction's: whether any of the five has a handler, and any other (then
   signals sent to a thread go to it, mynos-m3mx.9) */
void __mynos_faults_handled(int faults, int others);
/* signals.c, a record of a signal sent to this thread (faults.c): run now
   (1, then __mynos_thread_act) or held (0) */
int __mynos_thread_now(int sig, int from);
void __mynos_thread_act(int sig, int from, void * uc);   /* (a ucontext_t) */
void __mynos_thread_done(void);          /* act_in's raise lowered */
void __mynos_thread_record_done(void);   /* and the held ones run (faults.c) */

/* for epoll's edges (event.c): POLLIN or POLLOUT set for what was opened
   when a read or a write of it took or gave less than it was asked */
extern unsigned char __mynos_drained[FDS];
/* a number is closed (epoll forgets it); NULL without an epoll */
extern void (*__mynos_on_close)(int fd);
int __mynos_dup_of(int fd);

#endif
