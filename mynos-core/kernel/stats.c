/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program; if not, write to the Free Software
  Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.
*/

#include "stats.h"
#include "mem/mem.h"
#include "kstat.h"

struct kstat kstat;
uint64_t kstat_start;

void __OS_fillStats(mynos_stats_t * st) {
  if (!__mem_userArea(st, sizeof(mynos_stats_t))) return;
  st->numProcesses = numProcesses;
  st->numThreads = numThreads;
  st->pid = CURRPID;
  st->ppid = processTable[currProcess]->ppid;
  st->freeppages = __number_of_free_physical_pages;
}
