/*
 * reboot and sync, for Unix's programs (BusyBox's poweroff, halt, reboot;
 * MyNOX's shutdown): the kernel has neither call. reboot asks init's power
 * service (power/1: init/init.ml), which any process may ask: init has
 * each disk write what it keeps, then turns the machine off or restarts
 * it. sync asks each file service of /mnt something: fatfs writes what its
 * writes left (the FAT, the files' entries) before it answers, as init
 * does at its power off.
 */

#define _GNU_SOURCE
#include <errno.h>
#include <string.h>
#include <stdio.h>
#include <unistd.h>
#include <dirent.h>
#include <sys/reboot.h>
#include <mynos.h>
#include <mynos_wire.h>
#include "inside.h"

/* one request of power/1 (0: shutdown, 1: reboot); 0, or -1 with errno */
static int power_call(int kind)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg = NULL;
  int port = mynos_registryLookUp((char *)"power"), ch, ok;
  if (port < 0) { errno = ENOSYS; return -1; }
  __mynos_inside_begin();               /* (the request, connection to end: inside.h) */
  if ((ch = mynos_connectToPort(port)) < 0) { __mynos_inside_end(); errno = EIO; return -1; }
  wire_writer_init(&w);
  wire_put_cstring(&w, "power/1");
  wire_put_int(&w, kind);
  ok = !w.error && mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &msg, 0, 0) >= 0;
  wire_writer_free(&w);
  mynos_freeChannel(ch);
  __mynos_inside_end();
  if (!ok) { errno = EIO; return -1; }
  wire_reader_init(&r, msg->start, msg->size);
  ok = wire_get_int(&r) == 0 && !r.error;
  if (!ok) {                            /* init said why: its log has it */
    unsigned int n = 0;
    const char * m = wire_get_string(&r, &n);
    char line[160];
    snprintf(line, sizeof line, "reboot: init's power service: %.*s", r.error ? 0 : (int)(n < 120 ? n : 120), m ? m : "");
    mynos_log("%s", line);
  }
  mynos_freeMsg(&msg);
  if (!ok) { errno = EPERM; return -1; }
  return 0;
}

/* Linux's commands: off, halt (off too: there is nothing to halt to),
   restart; Ctrl-Alt-Del's two do nothing here */
int reboot(int cmd)
{
  int i;
  switch (cmd) {
  case RB_POWER_OFF: case RB_HALT_SYSTEM:
    if (power_call(0) < 0) return -1;
    break;
  case RB_AUTOBOOT:
    if (power_call(1) < 0) return -1;
    break;
  case RB_ENABLE_CAD: case RB_DISABLE_CAD:
    return 0;
  default:
    errno = EINVAL;
    return -1;
  }
  /* init acts once it has answered, the disks written first: this does
     not come back (a minute at most, then it says so) */
  for (i = 0; i < 600; i++) usleep(100000);
  errno = EIO;
  return -1;
}

void sync(void)
{
  DIR * mnt = opendir("/mnt"), * d;
  struct dirent * e;
  char path[300];
  if (!mnt) return;
  while ((e = readdir(mnt)) != NULL) {
    if (e->d_name[0] == '.') continue;
    strcpy(path, "/mnt/");
    strncat(path, e->d_name, sizeof path - 6);
    if ((d = opendir(path)) != NULL) { readdir(d); closedir(d); }
  }
  closedir(mnt);
}

int syncfs(int fd)
{
  (void)fd;
  sync();
  return 0;
}
