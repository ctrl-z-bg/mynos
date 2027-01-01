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
 * posix_spawn, posix_spawnp, popen, pclose, system: musl's fork (vfork)
 * and execve; nothing is copied here. A program is started by mynos_spawn, and given its
 * descriptors one by one (fileio.c's __mynos_share_fd): 0, 1 and 2 as they
 * are here, and those the file actions name. No other goes to it: every
 * descriptor is as if O_CLOEXEC.
 *
 * 0, 1 and 2 go also by name, in MYNOS_STDIN... (fileio.c's redirections):
 * so a program built before this, and those that the child starts, find
 * them. The attributes (signals, groups, scheduling) have no effect.
 *
 * What is started: an ELF program; a file that begins with #!, by its
 * interpreter; /bin/sh, which is MyNOS's, /bin/sh.byte.
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/wait.h>
#include <mynos.h>
#include "fdhooks.h"
#include "inside.h"
#include "own_alloc.h"

extern char ** environ;

int __mynos_console_for(char * const envp[], const char * tty, char * s, int size)
{
  static const char var[] = "MYNOS_CONSOLE=";
  int i;
  if (!tty && __mynos_tty[0]) tty = __mynos_tty;
  if (tty) { snprintf(s, size, "%s%s", var, tty); return 1; }
  s[0] = 0;
  for (i = 0; envp[i]; i++) if (!strncmp(envp[i], var, sizeof var - 1)) return 0;
  if ((tty = getenv("MYNOS_CONSOLE")) && *tty) snprintf(s, size, "%s%s", var, tty);
  return 0;
}
const char * mynos_cwd(void);

/* musl 1.2.5's file actions (src/process/fdop.h, MIT licence): a list, the
   last added first */
struct fdop {
  struct fdop * next, * prev;
  int cmd, fd, srcfd, oflag;
  mode_t mode;
  char path[];
};
enum { FDOP_CLOSE = 1, FDOP_DUP2, FDOP_OPEN, FDOP_CHDIR, FDOP_FCHDIR };

#define GIVEN 32

struct given {
  int fd;                               /* the child's number */
  int from;                             /* ours; -1: closed */
  int opened;                           /* any number's, by an action, + 1: ours to close */
  char what[96], path[256];
};

static struct given * number(struct given * g, int * n, int fd)
{
  int i;
  for (i = 0; i < *n; i++) if (g[i].fd == fd) return &g[i];
  if (*n == GIVEN) return NULL;
  g[*n].fd = fd;
  g[*n].from = -1;
  return &g[(*n)++];
}

/* path, from the child's directory */
static void in_dir(const char * dir, const char * path, char * out, int size)
{
  if (path[0] == '/') snprintf(out, size, "%s", path);
  else snprintf(out, size, "%s/%s", dir, path);
}

/* the actions, in order: 0 or an errno value */
static int act(const posix_spawn_file_actions_t * fa, struct given * g, int * n, char * dir)
{
  struct fdop * op = fa ? fa->__actions : NULL;
  while (op && op->next) op = op->next;
  for (; op; op = op->prev) {
    struct given * d, * s;
    char path[512];
    int i;
    switch (op->cmd) {
    case FDOP_CLOSE:
      if ((d = number(g, n, op->fd)) == NULL) return EMFILE;
      d->from = -1;
      break;
    case FDOP_DUP2:
      for (s = NULL, i = 0; i < *n; i++) if (g[i].fd == op->srcfd) s = &g[i];
      if (s && s->from < 0) return EBADF;
      i = s ? s->from : op->srcfd;
      if (fcntl(i, F_GETFL) < 0) return EBADF;
      if ((d = number(g, n, op->fd)) == NULL) return EMFILE;
      d->from = i;
      break;
    case FDOP_OPEN:
      in_dir(dir, op->path, path, sizeof path);
      if ((i = open(path, op->oflag, op->mode)) < 0) return errno;
      if ((d = number(g, n, op->fd)) == NULL) { close(i); return EMFILE; }
      d->from = i;
      /* (closed at the end: another number may have it too) */
      for (s = g; s < g + GIVEN && s->opened; s++) ;
      if (s == g + GIVEN) { close(i); return EMFILE; }
      s->opened = i + 1;
      break;
    case FDOP_CHDIR:
      in_dir(dir, op->path, path, sizeof path);
      if (access(path, F_OK) < 0) return errno;
      snprintf(dir, PATH_MAX, "%s", path);
      break;
    default:
      return EINVAL;                    /* (fchdir: no directory is open here) */
    }
  }
  return 0;
}

/* A child given a socket (Bun gives its children socket pairs for their
   stdio, mynos-n1kt.3): a new process cannot be given one (its state is the
   parent's library's), but a fork keeps them and execve keeps what it has
   (fileio.c's MYNOS_FDS, @N). So, as a program without posix_spawn would:
   fork, the actions in the child in their order, execve; 127 if one fails,
   as a shell's child */
static int spawn_forked(pid_t * res, const char * path, const posix_spawn_file_actions_t * fa,
                        char * const argv[], char * const envp[])
{
  pid_t pid = fork();
  if (pid < 0) return errno;
  if (pid == 0) {
    struct fdop * op = fa ? fa->__actions : NULL;
    int fd;
    while (op && op->next) op = op->next;
    for (; op; op = op->prev)
      switch (op->cmd) {
      case FDOP_CLOSE: close(op->fd); break;
      case FDOP_DUP2:
        if (op->srcfd == op->fd) {            /* (its close-on-exec taken off) */
          int fl = fcntl(op->fd, F_GETFD);
          if (fl < 0 || fcntl(op->fd, F_SETFD, fl & ~FD_CLOEXEC) < 0) _exit(127);
        } else if (dup2(op->srcfd, op->fd) < 0) _exit(127);
        break;
      case FDOP_OPEN:
        if ((fd = open(op->path, op->oflag, op->mode)) < 0) _exit(127);
        if (fd != op->fd) { if (dup2(fd, op->fd) < 0) _exit(127); close(fd); }
        break;
      case FDOP_CHDIR: if (chdir(op->path) < 0) _exit(127); break;
      case FDOP_FCHDIR: if (fchdir(op->fd) < 0) _exit(127); break;
      }
    execve(path, argv, envp ? envp : environ);
    _exit(127);
  }
  if (res) *res = pid;
  return 0;
}
#define BY_FORK (-1)                      /* (spawn's: a socket to give) */

/* how to run path: the program for mynos_spawn, and argv; 0 or errno.
   given: path as its caller wrote it, or NULL: a script's interpreter is
   given that one, as Linux does (it is the script's $0) */
int __mynos_command(char * path, int size, char ** argv, const char * given, int depth)
{
  char line[256], * p, * arg;
  const char * own;
  int fd, n, k, i;
  /* /proc/self/exe: the program's own file, as Linux's link (BusyBox's
     tar -z runs its gzip so, Go's and Chromium's programs themselves) */
  if ((own = __mynos_own_exe(path)) && snprintf(path, size, "%s", own) >= size) return ENAMETOOLONG;
  if (!strcmp(path, "/bin/sh") && access(path, F_OK) < 0) {
    for (n = 0; argv[n]; n++) ;
    memmove(argv + 2, argv + 1, n * sizeof *argv);
    argv[0] = "ocamlrun";
    argv[1] = "/bin/sh.byte";
    if (n == 0) argv[2] = NULL;
    snprintf(path, size, "ocamlrun");
    return 0;
  }
  if (!strchr(path, '/')) return 0;     /* the system's, mynos_spawn finds it */
  if ((fd = open(path, O_RDONLY)) < 0) return errno;
  n = read(fd, line, sizeof line - 1);
  close(fd);
  if (n < 2 || line[0] != '#' || line[1] != '!') return n < 0 ? errno : 0;
  if (depth == 2) return ELOOP;
  line[n] = 0;
  if ((p = strchr(line, '\n')) == NULL) return ENOEXEC;
  while (p > line && (p[-1] == ' ' || p[-1] == '\r')) p--;
  *p = 0;
  /* "#!!PROGRAM ARGS" (a native package's command, pkg's): the program with
     those arguments, then the command's; not the script's path, as "#!" */
  if (line[2] == '!') {
    char * w[COMMAND_ARGS + 1];
    for (k = 0, p = strtok_r(line + 3, " ", &arg); p; p = strtok_r(NULL, " ", &arg)) {
      if (k > COMMAND_ARGS) return E2BIG;
      w[k++] = p;
    }
    if (!k) return ENOEXEC;
    for (n = 0; argv[n]; n++) ;
    for (i = n; i >= 1; i--) argv[i + k - 1] = argv[i];
    if (n == 0) argv[k] = NULL;
    for (i = 0; i < k; i++) argv[i] = strdup(w[i]);
    snprintf(path, size, "%s", w[0]);
    return __mynos_command(path, size, argv, NULL, depth + 1);
  }
  for (p = line + 2; *p == ' '; p++) ;
  if ((arg = strchr(p, ' ')) != NULL) { *arg++ = 0; while (*arg == ' ') arg++; }
  if (!*p) return ENOEXEC;
  for (n = 0; argv[n]; n++) ;
  k = arg && *arg ? 2 : 1;
  for (i = n; i >= 1; i--) argv[i + k] = argv[i];
  if (n == 0) argv[1 + k] = NULL;
  argv[k] = strdup(given && strchr(given, '/') ? given : path);
  if (k == 2) argv[1] = strdup(arg);
  argv[0] = strdup(p);
  /* (an interpreter of another system's path: ours of that name) */
  if (access(p, F_OK) < 0 && strcmp(p, "/bin/sh") && strrchr(p, '/')) p = strrchr(p, '/') + 1;
  snprintf(path, size, "%s", p);
  return __mynos_command(path, size, argv, NULL, depth + 1);
}

static int spawn(pid_t * res, const char * path, const posix_spawn_file_actions_t * fa,
                 char * const argv[], char * const envp[])
{
  static const char * const vars[3] = { "MYNOS_STDIN", "MYNOS_STDOUT", "MYNOS_STDERR" };
  struct given * g = calloc(GIVEN, sizeof *g);
  char ** av = NULL, ** ev = NULL, * std[3] = { 0 }, * fds = NULL, * dir = malloc(PATH_MAX);
  char prog[512], console[96], um[24];
  const char * tty = NULL;
  int n = 3, i, k, e = 0, pid = -1, argc = 0, envc = 0, own;
  if (!envp) envp = environ;
  while (argv && argv[argc]) argc++;
  while (envp[envc]) envc++;
  av = calloc(argc + 1 + COMMAND_ROOM, sizeof *av);
  ev = calloc(envc + 7, sizeof *ev);
  fds = malloc(GIVEN * 112 + 16);
  if (!g || !av || !ev || !dir || !fds) { e = ENOMEM; goto out; }
  for (i = 0; i < 3; i++) { g[i].fd = i; g[i].from = fcntl(i, F_GETFL) < 0 ? -1 : i; }
  strcpy(dir, mynos_cwd());
  if ((e = act(fa, g, &n, dir))) goto out;
  if (strchr(path, '/')) in_dir(dir, path, prog, sizeof prog);
  else snprintf(prog, sizeof prog, "%s", path);
  for (i = 0; i < argc; i++) av[i] = argv[i];
  if ((e = __mynos_command(prog, sizeof prog, av, path, 0))) goto out;

  /* the descriptors */
  k = sprintf(fds, "MYNOS_FDS=");
  for (i = 0; i < n; i++) {
    int r = 1;
    const char * pts = g[i].from >= 0 ? __mynos_pts_name(__mynos_dup_of(g[i].from)) : NULL;
    if (pts) {                          /* (its console, on 0, 1 or 2) */
      if (g[i].fd <= 2) tty = pts;
      continue;
    }
    if (g[i].from >= 0) r = __mynos_share_fd(g[i].from, g[i].what, sizeof g[i].what, g[i].path, sizeof g[i].path);
    /* (not a file, a pipe or the console: a socket, which a fork carries) */
    if (r < 0) { e = BY_FORK; goto out; }
    if (g[i].from < 0) strcpy(g[i].path, "/tmp/.null");
    if (g[i].what[0]) k += sprintf(fds + k, "%s%d=%s", fds[k - 1] == '=' ? "" : ",", g[i].fd, g[i].what);
    if (g[i].fd <= 2 && g[i].path[0] &&
        asprintf(&std[g[i].fd], "%s=%s%s", vars[g[i].fd], g[i].fd ? ">>" : "", g[i].path) < 0) std[g[i].fd] = NULL;
  }
  own = __mynos_console_for(envp, tty, console, sizeof console);
  for (i = k = 0; i < envc; i++) {
    int j;
    for (j = 0; j < 3 && (strncmp(envp[i], vars[j], strlen(vars[j])) || envp[i][strlen(vars[j])] != '='); j++) ;
    if (j == 3 && strncmp(envp[i], "MYNOS_FDS=", 10) && strncmp(envp[i], "MYNOS_UMASK=", 12) &&
        !(own && !strncmp(envp[i], "MYNOS_CONSOLE=", 14)))
      ev[k++] = envp[i];
  }
  if (console[0]) ev[k++] = console;
  for (i = 0; i < 3; i++) if (std[i]) ev[k++] = std[i];
  if (strcmp(fds, "MYNOS_FDS=")) ev[k++] = fds;
  if (__mynos_umask_var(um)) ev[k++] = um;

  pid = __mynos_spawn_in(prog, av, ev, dir);
  if (pid < 0) e = pid == MYNOS_ERR_INVALID ? ENOENT : pid == MYNOS_ERR_DENY ? EACCES : EAGAIN;
  else {
    if (tty && __mynos_pts_child) __mynos_pts_child(tty, pid);
    if (res) *res = pid;
  }
out:
  if (g)
    for (i = 0; i < GIVEN; i++) {
      if (g[i].what[0]) __mynos_give_fd(g[i].what, pid < 0 ? -1 : pid);
      if (g[i].opened) close(g[i].opened - 1);
    }
  for (i = 0; i < 3; i++) (free)(std[i]);       /* (asprintf's: own_alloc.h) */
  /* (av's few strings of an interpreter's line stay) */
  free(g); free(av); free(ev); free(fds); free(dir);
  if (e == BY_FORK) return spawn_forked(res, path, fa, argv, envp);
  return e;
}

/* the child's group, given once it is there: what it starts before that, in
   its first moments, has ours (a shell that starts jobs says it itself too) */
static void in_group(pid_t pid, const posix_spawnattr_t * attr)
{
  if (!attr) return;
  if (attr->__flags & POSIX_SPAWN_SETPGROUP)
    mynos_group(MYNOS_GROUP_SET, pid, attr->__pgrp);
}

int posix_spawn(pid_t * restrict res, const char * restrict path,
                const posix_spawn_file_actions_t * fa, const posix_spawnattr_t * restrict attr,
                char * const argv[restrict], char * const envp[restrict])
{
  pid_t pid;
  int e = spawn(&pid, path, fa, argv, envp);
  if (!e) in_group(pid, attr);
  if (!e && res) *res = pid;
  return e;
}

int posix_spawnp(pid_t * restrict res, const char * restrict file,
                 const posix_spawn_file_actions_t * fa, const posix_spawnattr_t * restrict attr,
                 char * const argv[restrict], char * const envp[restrict])
{
  const char * p = getenv("PATH");
  char full[512];
  (void)attr;
  if (strchr(file, '/')) return spawn(res, file, fa, argv, envp);
  if (!p) p = "/usr/local/bin:/bin:/sbin";
  while (*p) {
    int l = strcspn(p, ":");
    if (l && snprintf(full, sizeof full, "%.*s/%s", l, p, file) < (int)sizeof full && access(full, F_OK) == 0)
      return spawn(res, full, fa, argv, envp);
    p += l + (p[l] == ':');
  }
  if (!strcmp(file, "sh")) return spawn(res, "/bin/sh", fa, argv, envp);
  return spawn(res, file, fa, argv, envp);        /* the system's, or ENOENT */
}

/* ---- the shell ---- */

static int shell(pid_t * pid, const char * cmd, const posix_spawn_file_actions_t * fa)
{
  char * argv[4] = { "sh", "-c", (char *)cmd, NULL };
  return spawn(pid, "/bin/sh", fa, argv, environ);
}

/* its status as waitpid gives it, -1 if it did not start (OCaml's
   Sys.command; ocamlopt runs its assembler and linker so) */
int system(const char * cmd)
{
  pid_t pid;
  int st, e;
  if (!cmd) return 1;                   /* a shell there is */
  fflush(NULL);
  if ((e = shell(&pid, cmd, NULL))) { errno = e; return -1; }
  while ((e = waitpid(pid, &st, 0)) < 0 && errno == EINTR) ;
  return e < 0 ? -1 : st;
}

static struct piped { struct piped * next; FILE * f; pid_t pid; } * pipes;
static pthread_mutex_t pipes_lock = PTHREAD_MUTEX_INITIALIZER;

FILE * popen(const char * cmd, const char * mode)
{
  posix_spawn_file_actions_t fa;
  struct piped * q;
  int p[2], ours, e;
  if (*mode != 'r' && *mode != 'w') { errno = EINVAL; return NULL; }
  ours = *mode == 'w';
  if ((q = malloc(sizeof *q)) == NULL) return NULL;
  if (pipe(p) < 0) { free(q); return NULL; }
  posix_spawn_file_actions_init(&fa);
  e = posix_spawn_file_actions_adddup2(&fa, p[!ours], !ours);
  if (!e) e = (q->f = fdopen(p[ours], ours ? "w" : "r")) ? 0 : errno;
  if (!e && (e = shell(&q->pid, cmd, &fa))) { fclose(q->f); p[ours] = -1; }
  posix_spawn_file_actions_destroy(&fa);
  close(p[!ours]);
  if (e) {
    if (p[ours] >= 0) close(p[ours]);
    free(q);
    errno = e;
    return NULL;
  }
  pthread_mutex_lock(&pipes_lock);
  q->next = pipes;
  pipes = q;
  pthread_mutex_unlock(&pipes_lock);
  return q->f;
}

int pclose(FILE * f)
{
  struct piped ** l, * q;
  pid_t pid;
  int st;
  pthread_mutex_lock(&pipes_lock);
  for (l = &pipes; *l && (*l)->f != f; l = &(*l)->next) ;
  if ((q = *l)) *l = q->next;
  pthread_mutex_unlock(&pipes_lock);
  if (!q) { errno = ECHILD; return -1; }
  pid = q->pid;
  free(q);
  fclose(f);
  { int e; while ((e = waitpid(pid, &st, 0)) < 0 && errno == EINTR) ; return e < 0 ? -1 : st; }
}
