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

/* Whether a program was started by a person, or by another program: see
   mynos.h (doc/decisions/agents.md, "Who may answer"). */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <mynos.h>

#define INIT 1                  /* init's pid; none is reused */
#define MAXPROC 1000

/* what may stand between a person's program and init: the console's
   shell, the session and the programs of it that start a terminal or a
   window, ssh's server, and vncd, which types as the person does. Each
   runs only what its person types or clicks */
static const char * const links[] =
  { "sh", "gui", "displayd", "welcome", "agents", "terminal", "nettools", "vncd", NULL };

static int among(const char * name, const char * const * names)
{
  for (; *names; names++) if (!strcmp(name, *names)) return 1;
  return 0;
}

/* whether pid is another program than the one it was started as (execve),
   which chose its own name; but not what the system's login became, once: a
   system's program (init, sshd, displayd) started it, as a user's shell or
   window (doc/decisions/users.md) */
static int became(int pid, int parent)
{
  struct mynos_identity id;
  int n = mynos_execs(pid);
  if (n == 0) return 0;
  return !(n == 1 && mynos_user(MYNOS_USER_OF, pid, &id) == 0 && id.user != 0 &&
           parent > 0 && mynos_execs(parent) == 0 &&
           mynos_user(MYNOS_USER_OF, parent, &id) == 0 && id.user == 0);
}

int mynos_notPersons(int pid, const char * const * programs, char * who, unsigned int size)
{
  mynos_process_t * ps;
  char first[16] = "";
  int n, i, depth, no = 1;
  if (pid == INIT) return 0;
  if (!(ps = malloc(MAXPROC * sizeof *ps))) { snprintf(who, size, "a program (out of memory)"); return 1; }
  n = mynos_processes(ps, MAXPROC);
  for (depth = 0; ; depth++) {
    const char * by = depth ? ", started by " : "";
    if (pid == INIT) { no = 0; break; }
    for (i = 0; i < n && ps[i].pid != pid; i++) ;
    /* (a parent that ended is 0: who started the program is not known) */
    if (pid <= 0 || i >= n || depth > 64) {
      snprintf(who, size, "%s%sa program that has ended", first, by);
      break;
    }
    /* one that became another program (execve) chose its own name */
    if (became(pid, ps[i].ppid)) {
      snprintf(who, size, "%s%s%.15s, which was another program", first, by, ps[i].name);
      break;
    }
    if (!among(ps[i].name, depth ? links : programs)) {
      snprintf(who, size, "%s%s%.15s", first, by, ps[i].name);
      break;
    }
    if (depth == 0) snprintf(first, sizeof first, "%.15s", ps[i].name);
    pid = ps[i].ppid;
  }
  free(ps);
  return no;
}
