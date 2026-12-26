/*
 * mynox-etc: what Unix's programs read in /etc and MyNOS's disk has not
 * (mynos-7wqy.12), made at each boot by init (init.rc):
 *   /etc/resolv.conf  the name server netd got by DHCP (nslookup, and any
 *                     program with a resolver of its own), written each
 *                     boot: the network may change
 *   /etc/shells       made only where missing (a person may edit it)
 * The users are userd's, as MyNOS's (doc/decisions/users.md): libmynos's
 * getpwnam and its kin ask it, and BusyBox asks libmynos. The /etc/passwd,
 * /etc/group and /etc/gitconfig this program made before MyNOX had users
 * (one user, uid 0) are taken away where they are as it made them: their
 * lines came first, and said user 0. One a person wrote stays.
 * /etc is the disk's, MyNOS's too.
 */

#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <mynos.h>
#include <mynos_wire.h>

/* netd's configuration: its DNS server's address, or "" (not yet) */
static void dns_server(char * out, size_t size)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg = NULL;
  int port = mynos_registryLookUp((char *)"net"), ch, ok, i;
  out[0] = 0;
  if (port < 0 || (ch = mynos_connectToPort(port)) < 0) return;
  wire_writer_init(&w);
  wire_put_cstring(&w, "net/1");
  wire_put_int(&w, 0);                    /* config */
  ok = !w.error && mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &msg, 0, 0) >= 0;
  wire_writer_free(&w);
  mynos_freeChannel(ch);
  if (!ok) return;
  wire_reader_init(&r, msg->start, msg->size);
  if (wire_get_int(&r) == 0) {
    char s[64];
    for (i = 0; i < 5 && !r.error; i++) {   /* mac, address, netmask, gateway, dns */
      unsigned int n;
      const char * v = wire_get_string(&r, &n);
      if (r.error) break;
      if (n >= sizeof s) n = sizeof s - 1;
      memcpy(s, v, n); s[n] = 0;
      if (i == 1 && !strcmp(s, "0.0.0.0")) break;     /* no address yet */
      if (i == 4 && strcmp(s, "0.0.0.0")) snprintf(out, size, "%s", s);
    }
  }
  mynos_freeMsg(&msg);
}

/* a file as it was made here, removed (another, a person's, left) */
static void gone_if_ours(const char * path, const char * text)
{
  char b[512];
  size_t n;
  FILE * f = fopen(path, "r");
  if (!f) return;
  n = fread(b, 1, sizeof b - 1, f);
  b[n] = 0;
  fclose(f);
  if (!strcmp(b, text)) unlink(path);
}

static void made_if_missing(const char * path, const char * text)
{
  FILE * f;
  struct stat st;
  if (stat(path, &st) == 0) return;
  if ((f = fopen(path, "w")) == NULL) return;
  fputs(text, f);
  fclose(f);
}

int main(void)
{
  char dns[64];
  int i;
  FILE * f;
  gone_if_ours("/etc/passwd", "user:x:0:0:MyNOS's user:/home/user:/bin/sh\n"
               "root:x:0:0:root:/home/user:/bin/sh\n");
  gone_if_ours("/etc/group", "user:x:0:\nroot:x:0:\n");
  /* (git took every repository for another's while the files said 1000
     and the user 0, mynos-goer: now they agree) */
  gone_if_ours("/etc/gitconfig", "[safe]\n\tdirectory = *\n");
  made_if_missing("/etc/shells", "/bin/sh\n/bin/ash\n");
  /* X's folder of sockets, as Linux's boot makes it: an X server of a
     user's (startx) will not make it, not being root */
  mkdir("/tmp/.X11-unix", 01777);
  chmod("/tmp/.X11-unix", 01777);
  /* the name server: once DHCP has answered (a minute at most) */
  for (i = 0; i < 120; i++) {
    dns_server(dns, sizeof dns);
    if (dns[0]) break;
    usleep(500000);
  }
  /* (no network: nothing to say; 0, so that init does not start it again) */
  if (!dns[0]) { fprintf(stderr, "mynox-etc: no name server from DHCP\n"); return 0; }
  if ((f = fopen("/etc/resolv.conf", "w")) == NULL) return 0;
  fprintf(f, "# made by mynox-etc at each boot, from netd's DHCP\nnameserver %s\n", dns);
  fclose(f);
  return 0;
}
