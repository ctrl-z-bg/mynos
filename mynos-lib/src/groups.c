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
 * Process groups and sessions (doc/decisions/groups.md): the kernel keeps
 * the two numbers (native 50); a signal to a group is kill's (signals.c),
 * the group in front its console's (fileio.c).
 */

#define _GNU_SOURCE
#include <errno.h>
#include <signal.h>
#include <unistd.h>
#include "fdhooks.h"
#include <mynos.h>
#include "syscall.h"

int mynos_group(int op, int pid, int group)
{
  return (int)__mynos_syscall(50, op, pid, group, 0, 0);
}

static int said(int r, int invalid)
{
  if (r >= 0) return r;
  errno = r == MYNOS_ERR_DENY ? EPERM : invalid;
  return -1;
}

pid_t getpgid(pid_t pid) { return pid < 0 ? said(MYNOS_ERR_INVALID, ESRCH) : said(mynos_group(MYNOS_GROUP_OF, pid, 0), ESRCH); }
pid_t getpgrp(void) { return getpgid(0); }
pid_t getsid(pid_t pid) { return pid < 0 ? said(MYNOS_ERR_INVALID, ESRCH) : said(mynos_group(MYNOS_SESSION_OF, pid, 0), ESRCH); }
pid_t setsid(void)
{
  pid_t s = said(mynos_group(MYNOS_SESSION_NEW, 0, 0), EPERM);
  if (s >= 0) __mynos_session_begins(); /* (with no controlling terminal: pts.c) */
  return s;
}

int setpgid(pid_t pid, pid_t group)
{
  if (group < 0 || pid < 0) { errno = EINVAL; return -1; }
  return said(mynos_group(MYNOS_GROUP_SET, pid, group), ESRCH);
}

pid_t setpgrp(void) { return setpgid(0, 0); }

int killpg(pid_t group, int sig)
{
  if (group < 0) { errno = EINVAL; return -1; }
  return kill(-group, sig);             /* (0: ours) */
}
