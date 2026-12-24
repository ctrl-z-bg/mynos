/*
 * camwatch: the camera shown through mediad for a while, as a page's
 * <video> with getUserMedia's track would (media/1's camera_attach), no
 * picture kept: mediad opens the camera (uvcd's, testcam's), and when the
 * session ends closes it two seconds later; their logs then count what
 * came ("uvcd: ...: N pictures, ... packets, ... lost", "mediad: the camera
 * closed: ..."). For the camera's tests in QEMU and the hardware rounds
 * (mynos-3a9g.116.3.1.1). camwatch [SECONDS] (10).
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

static int port;
static char why[96];

/* a media/1 request with an int argument (or a string's: open): its
   answer's int (open's session), 0 (a unit), or -1 (why) */
static long long call(int kind, long long arg, const char * s)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m = NULL;
  long long v = -1;
  int ch = mynos_connectToPort(port);
  strcpy(why, "no answer");
  wire_writer_init(&w);
  wire_put_cstring(&w, "media/1");
  wire_put_int(&w, kind);
  if (s) wire_put_string(&w, s, strlen(s)); else wire_put_int(&w, arg);
  if (ch >= 0 && !w.error && mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &m, 0, 5000) >= 0 && m) {
    wire_reader_init(&r, m->start, m->size);
    if (wire_get_int(&r) != 0) wire_get_cstring(&r, why, sizeof why);
    else v = wire_at_end(&r) ? 0 : wire_get_int(&r);
    mynos_freeMsg(&m);
  }
  if (ch >= 0) mynos_freeChannel(ch);
  wire_writer_free(&w);
  return v;
}

int main(int argc, char ** argv)
{
  int secs = argc > 1 ? atoi(argv[1]) : 10;
  long long sid;
  port = mynos_registryLookUp("media");
  if (port < 0) { printf("camwatch: no mediad\n"); return 1; }
  if ((sid = call(1, 0, "camwatch")) < 0) { printf("camwatch: open: %s\n", why); return 1; }     /* open */
  if (call(22, sid, NULL) < 0) { printf("camwatch: camera_attach: %s\n", why); call(10, sid, NULL); return 1; }
  printf("camwatch: the camera shown for %d s\n", secs);
  fflush(stdout);
  mynos_sleep((long)secs * 1000000L);
  call(10, sid, NULL);                                                         /* close */
  printf("camwatch: done\n");
  return 0;
}
