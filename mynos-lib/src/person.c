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
    if (mynos_execs(pid) != 0) {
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
