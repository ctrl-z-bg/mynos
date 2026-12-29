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
 * switch.c: the drivers' switches (mynos-t6ra.14, doc/decisions/users.md):
 * a file of a name (noradeon, athnoht...), often empty, that turns
 * something of a driver on or off. They are the machine's, so an
 * administrator's: /etc/drivers/NAME. They were in the first user's home,
 * and a disk may still have them there: looked at second, and said once in
 * the log. A folder of the name is none (a program's data may be one).
 */
#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <sys/stat.h>
#include <mynos.h>

#define OLD_PLACE "/home/user"

const char * mynos_switch(const char * name, char * word, int size)
{
  static __thread char path[96];
  static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
  static char said[256];                         /* " NAME NAME ": those said */
  struct stat st;
  int old = 0;

  if (word && size > 0) word[0] = 0;
  /* (a folder of the name is no switch: the round's clips in /home/user/uvd
     turned gpud's UVD module on at every start, round 29c) */
  snprintf(path, sizeof path, "/etc/drivers/%s", name);
  if (stat(path, &st) != 0 || S_ISDIR(st.st_mode)) {
    old = 1;
    snprintf(path, sizeof path, OLD_PLACE "/%s", name);
    if (stat(path, &st) != 0 || S_ISDIR(st.st_mode)) return NULL;
  }
  if (old) {
    char key[64];
    int first;
    snprintf(key, sizeof key, " %s ", name);
    pthread_mutex_lock(&lock);
    first = !strstr(said, key);
    if (first && strlen(said) + strlen(key) < sizeof said) strcat(said, key);
    pthread_mutex_unlock(&lock);
    if (first) mynos_log("%s: a driver's switch in its old place: move it to /etc/drivers/%s\n", path, name);
  }
  if (word && size > 1) {
    FILE * f = fopen(path, "r");
    int n = 0, c;
    if (f) {
      while ((c = fgetc(f)) != EOF && n < size - 1) {
        if (c == ' ' || c == '\n' || c == '\t' || c == '\r') { if (n) break; else continue; }
        word[n++] = (char)c;
      }
      fclose(f);
    }
    word[n] = 0;
  }
  return path;
}
