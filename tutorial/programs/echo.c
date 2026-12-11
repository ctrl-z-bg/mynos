/*
 * echo: the server of step 8, the IPC. It takes well-known port 5 (a
 * module may: it has the io privilege), waits for one client, and sends
 * back every message it gets, in capitals, until the client frees the
 * channel. With MyNOS's own calls, through libmynos (int $0x90).
 *
 * build: -lmynos
 */

#include <ctype.h>
#include <stdio.h>
#include <unistd.h>
#include <mynos.h>

#define PORT 5

int main(void) {
  mynos_msg_t * m;
  int c, i, n = 0;

  if (mynos_allocPortP(PORT) < 0) {
    printf("echo: port %d is taken\n", PORT);
    return 1;
  }
  printf("echo: pid %d, listening on port %d\n", getpid(), PORT);

  c = mynos_listenPort(PORT);              /* sleeps until a client comes */
  printf("echo: pid %d connected; my end of the channel is %d\n",
         mynos_channelPeer(c), c);

  while (mynos_recv(c, &m, 0, 0) >= 0) {   /* MYNOS_ERR_BROKEN: it left */
    char * s = m->start;
    printf("echo: %u bytes, %s, at 0x%x\n", m->size,
           m->isShort ? "copied" : "in pages mapped for me", (unsigned)s);
    for (i = 0; i < (int)m->size; i++)     /* a long one: copy-on-write */
      s[i] = toupper((unsigned char)s[i]);
    mynos_send(c, s, m->size, 0);
    mynos_freeMsg(&m);
    n++;
  }
  printf("echo: the client has gone, after %d messages\n", n);
  mynos_freeChannel(c);
  return 0;
}
