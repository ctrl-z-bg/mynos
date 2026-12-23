/* SQLite's own log on the screen, for a test program that does not ask for
   it: the system call that failed, and its errno */
#include <stdio.h>
#include "sqlite3.h"

static void line(void * p, int code, const char * text)
{
  (void)p;
  if ((code & 0xFF) != SQLITE_SCHEMA && (code & 0xFF) != SQLITE_ERROR) fprintf(stderr, "sqlite log: (%d) %s\n", code, text);
}

__attribute__((constructor)) static void start(void) { sqlite3_config(SQLITE_CONFIG_LOG, line, NULL); }
