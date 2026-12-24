/* fencetry: what a confined program reaches (doc/decisions/fence-services.md,
   mynos-belk). Run twice, the system's list handed in from outside, as an
   attacker could guess it:
     fencetry list FILE   (not confined) the services: name, port, process
     fencetry try FILE    of each: is it there by its name, and by its port's
                          number; then a signal to a process outside, and the
                          kernel's recorder
   "fence: NAME: name yes, port yes"; nothing it does changes anything: a
   service is only asked to describe itself, the signal is SIGCONT, the
   recorder is asked how it is. */
#include <stdio.h>
#include <unistd.h>
#include <string.h>
#include "mynos.h"
#include "mynos_registry.h"
#include "mynos_wire.h"

#define MAX 128
#define SIGCONT_ 18

static int answers(int port)
{
  wire_writer w;
  mynos_msg_t * msg;
  int ch = mynos_connectToPort(port), n;
  if (ch < 0) return 0;
  wire_writer_init(&w);
  wire_put_cstring(&w, WIRE_DESCRIBE);
  mynos_send(ch, w.buf, w.len, 0);
  wire_writer_free(&w);
  n = mynos_recv(ch, &msg, 0, 2000);
  if (n >= 0) mynos_freeMsg(&msg);
  mynos_freeChannel(ch);
  return 1;                             /* connected: it may not describe itself */
}

int main(int argc, char ** argv)
{
  static mynos_reg_entry_t e[MAX];
  FILE * f;
  char name[80];
  int port, pid, n, i, outside = 0;
  unsigned int info[9];
  if (argc != 3) { fprintf(stderr, "usage: fencetry list|try FILE\n"); return 2; }
  if (!strcmp(argv[1], "list")) {
    if ((f = fopen(argv[2], "w")) == NULL) { perror(argv[2]); return 1; }
    n = mynos_registryList(e, MAX);
    for (i = 0; i < n && i < MAX; i++) fprintf(f, "%s %d %d\n", e[i].name, e[i].port, e[i].owner);
    fclose(f);
    printf("fence: %d services outside\n", n);
    return 0;
  }
  if ((f = fopen(argv[2], "r")) == NULL) { perror(argv[2]); return 1; }
  while (fscanf(f, "%79s %d %d", name, &port, &pid) == 3) {
    int named = mynos_registryLookUp(name);
    printf("fence: %s: name %s, port %s\n", name, named >= 0 && answers(named) ? "yes" : "no", answers(port) ? "yes" : "no");
    if (!strcmp(name, "tmpfs")) outside = pid;
  }
  fclose(f);
  printf("fence: a signal outside: %s\n", outside && mynos_signal(outside, SIGCONT_) >= 0 ? "yes" : "no");
  printf("fence: the kernel's recorder: %s\n", mynos_trace(MYNOS_TRACE_INFO, info, 0) >= 0 ? "yes" : "no");
  printf("fence: a signal to itself: %s\n", mynos_signal(getpid(), SIGCONT_) >= 0 ? "yes" : "no");
  printf("fence: tried\n");
  return 0;
}
