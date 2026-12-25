/*
 * displayctl: displayd's graphical session on or off, for MyNOX's X
 * session (startx, mynos-7wqy.5):
 *   displayctl start   the screen leaves text mode (display/1's start, 7)
 *   displayctl stop    back to the text console (stop, 9)
 * What MyNOS's gui does for its own session, without its desktop's
 * programs, which MyNOX has not.
 */

#include <stdio.h>
#include <string.h>
#include <mynos.h>
#include <mynos_wire.h>

int main(int argc, char ** argv)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg = NULL;
  int kind, port, ch, ok;
  if (argc != 2 || (strcmp(argv[1], "start") && strcmp(argv[1], "stop"))) {
    fprintf(stderr, "usage: displayctl start | stop\n");
    return 2;
  }
  kind = !strcmp(argv[1], "start") ? 7 : 9;
  if ((port = mynos_registryLookUp((char *)"display")) < 0 || (ch = mynos_connectToPort(port)) < 0) {
    fprintf(stderr, "displayctl: no display service (displayd)\n");
    return 1;
  }
  wire_writer_init(&w);
  wire_put_cstring(&w, "display/1");
  wire_put_int(&w, kind);
  ok = !w.error && mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &msg, 0, 0) >= 0;
  wire_writer_free(&w);
  mynos_freeChannel(ch);
  if (!ok) { fprintf(stderr, "displayctl: displayd did not answer\n"); return 1; }
  wire_reader_init(&r, msg->start, msg->size);
  if (wire_get_int(&r) != 0) {
    unsigned int n = 0;
    const char * e = wire_get_string(&r, &n);
    fprintf(stderr, "displayctl: %.*s\n", e ? (int)n : 0, e ? e : "");
    mynos_freeMsg(&msg);
    return 1;
  }
  mynos_freeMsg(&msg);
  return 0;
}
