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
 * execve (doc/decisions/exec.md): this process becomes another program, its
 * pid, its parent and its children kept. The kernel exchanges the program
 * (native 49); the descriptors, which are the library's, are told to the
 * new one in its environment, as posix_spawn's are (fileio.c, socket.c). The
 * eventfds, epolls, timerfds and signalfds, which are this program's own
 * memory, are not kept. execv, execl, execvp... are here too: musl's, taken
 * from the libc after this library, would find the libc's own execve.
 *
 * What is run: an ELF program, static or dynamic; a file that begins with
 * #!; /bin/sh, MyNOS's (posix_spawn.c's __mynos_command).
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "fdhooks.h"

const char * mynos_cwd(void);

/* one of those the library tells a program's descriptors by */
static int ours(const char * v)
{
  static const char * const names[] = { "MYNOS_FDS=", "MYNOS_STDIN=", "MYNOS_STDOUT=", "MYNOS_STDERR=",
                                        "MYNOS_SOCKS=", "MYNOS_UMASK=" };
  unsigned int i;
  for (i = 0; i < sizeof names / sizeof names[0]; i++)
    if (!strncmp(v, names[i], strlen(names[i]))) return 1;
  return 0;
}

int execve(const char * path, char * const argv[], char * const envp[])
{
  static char * const none[] = { NULL };
  struct mynos_exec x;
  char ** av, ** ev, * prog, console[96], um[24];
  int argc = 0, envc = 0, i, k = 0, own, e;
  if (!path || !*path) { errno = path ? ENOENT : EFAULT; return -1; }
  if (!argv) argv = none;
  if (!envp) envp = none;
  while (argv[argc]) argc++;
  while (envp[envc]) envc++;
  av = calloc(argc + 1 + COMMAND_ROOM, sizeof *av);
  ev = calloc(envc + 8, sizeof *ev);
  prog = malloc(PATH_MAX);
  memset(&x, 0, sizeof x);
  e = ENOMEM;
  if (!av || !ev || !prog) goto out;
  e = ENAMETOOLONG;
  if (strlen(path) + strlen(mynos_cwd()) + 2 > PATH_MAX) goto out;
  if (path[0] == '/') strcpy(prog, path);
  else strcat(strcat(strcpy(prog, mynos_cwd()), "/"), path);
  memcpy(av, argv, argc * sizeof *av);
  {
    char * given = strdup(prog);
    if (!given) goto out;
    if ((e = __mynos_command(prog, PATH_MAX, av, 0))) { free(given); if (e == EISDIR) e = EACCES; goto out; }
    __mynos_as_given(av, given, path);
    free(given);
  }

  if (__mynos_exec_fds(&x) < 0) { e = errno; goto out; }
  own = __mynos_console_for(envp, x.console, console, sizeof console);
  for (i = 0; i < envc; i++)
    if (!ours(envp[i]) && !(own && !strncmp(envp[i], "MYNOS_CONSOLE=", 14))) ev[k++] = envp[i];
  if (console[0]) ev[k++] = console;
  for (i = 0; i < 3; i++) if (x.std[i]) ev[k++] = x.std[i];
  if (x.fds) ev[k++] = x.fds;
  if (__mynos_umask_var(um)) ev[k++] = um;
  /* (a program without sockets of its own passes on those it was told of) */
  if (x.socks) ev[k++] = x.socks;
  else if (!__mynos_sock_ops)
    for (i = 0; environ && environ[i]; i++)   /* (NULL after clearenv: env -i) */
      if (!strncmp(environ[i], "MYNOS_SOCKS=", 12)) ev[k++] = environ[i];
  e = __mynos_become(prog, av, ev, __mynos_exec_close);
out:
  __mynos_exec_undo(&x);
  free(av); free(ev); free(prog);
  errno = e;
  return -1;
}

/* the file's by its path: a file opened is not mapped to run */
int fexecve(int fd, char * const argv[], char * const envp[])
{
  const char * path = __mynos_fd_path(fd);
  if (!path) { errno = fcntl(fd, F_GETFL) < 0 ? EBADF : ENOSYS; return -1; }
  return execve(path, argv, envp);
}

int execv(const char * path, char * const argv[])
{
  return execve(path, argv, environ);
}

/* file, looked for in PATH unless it has a "/" */
int execvpe(const char * file, char * const argv[], char * const envp[])
{
  const char * p = getenv("PATH");
  char full[PATH_MAX];
  int denied = 0;
  if (strchr(file, '/')) return execve(file, argv, envp);
  if (!*file) { errno = ENOENT; return -1; }
  if (!p) p = "/usr/local/bin:/bin:/sbin";
  for (;;) {
    int l = strcspn(p, ":");            /* (none: this directory) */
    if (snprintf(full, sizeof full, "%.*s%s%s", l, p, l ? "/" : "", file) < (int)sizeof full) {
      execve(full, argv, envp);
      if (errno == EACCES) denied = 1;
      else if (errno != ENOENT && errno != ENOTDIR) return -1;
    }
    if (!p[l]) break;
    p += l + 1;
  }
  if (!strcmp(file, "sh")) return execve("/bin/sh", argv, envp);
  errno = denied ? EACCES : ENOENT;
  return -1;
}

int execvp(const char * file, char * const argv[])
{
  return execvpe(file, argv, environ);
}

/* execl's arguments, up to NULL (first may be it), then execle's environment */
#define LISTED(FIRST, CALL, ENV) { \
  va_list ap; \
  int n = 1, i; \
  va_start(ap, FIRST); \
  while (FIRST && va_arg(ap, char *)) n++; \
  va_end(ap); \
  { \
    char * v[n + 1], ** envp = environ; \
    v[0] = (char *)FIRST; \
    va_start(ap, FIRST); \
    if (!FIRST) n = 0; \
    for (i = 1; i <= n; i++) v[i] = va_arg(ap, char *); \
    if (ENV) envp = va_arg(ap, char **); \
    va_end(ap); \
    return CALL; \
  } }

int execl(const char * path, const char * first, ...) LISTED(first, execve(path, v, envp), 0)
int execle(const char * path, const char * first, ...) LISTED(first, execve(path, v, envp), 1)
int execlp(const char * file, const char * first, ...) LISTED(first, execvpe(file, v, envp), 0)
