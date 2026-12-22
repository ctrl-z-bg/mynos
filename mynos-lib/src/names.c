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
 * remove, tmpfile and vfork: musl's make Linux's calls themselves, which
 * MyNOS's kernel does not have, whatever unlink libmynos gives
 * (tools/posix-gaps.py found them, mynos-otuj.2). These are over fileio.c's
 * functions, and fork.
 */

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/stat.h>

/* (the memory copied, not lent: a child may do more than POSIX lets it) */
pid_t vfork(void)
{
  return fork();
}

int remove(const char * path)
{
  struct stat st;
  if (stat(path, &st) < 0) return -1;
  return S_ISDIR(st.st_mode) ? rmdir(path) : unlink(path);
}

/* a file of /tmp without a name: tmpfs keeps it until it is closed */
FILE * tmpfile(void)
{
  static unsigned int n;
  char name[64];
  int i, fd;
  for (i = 0; i < 100; i++) {
    FILE * f;
    snprintf(name, sizeof name, "/tmp/.tmpfile-%d-%u", (int)getpid(),
             __atomic_fetch_add(&n, 1, __ATOMIC_RELAXED));
    fd = open(name, O_RDWR | O_CREAT | O_EXCL, 0600);
    if (fd < 0) {
      if (errno == EEXIST) continue;
      return NULL;
    }
    unlink(name);
    if ((f = fdopen(fd, "w+"))) return f;
    close(fd);
    return NULL;
  }
  return NULL;
}
