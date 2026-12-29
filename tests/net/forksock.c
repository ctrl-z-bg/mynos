/* Sockets after a fork (mynos-otuj.2): a server of a process for each
   connection, one of several that wait on one listening socket, a parent
   that ends at once. Over 127.0.0.1; run by the network test (net_test.ml).
   One line for each check; exits 0 if all passed. */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>
#include <ifaddrs.h>
#include <unistd.h>
#include <signal.h>
#include <time.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/wait.h>

static int failures;

static void check(const char * what, int ok)
{
  printf("forksock: %-47s %s\n", what, ok ? "ok" : "FAIL");
  fflush(stdout);
  if (!ok) failures++;
}

static int listener(int port)
{
  struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(port) };
  int s = socket(AF_INET, SOCK_STREAM, 0);
  if (bind(s, (struct sockaddr *)&a, sizeof a) < 0 || listen(s, 8) < 0) { close(s); return -1; }
  return s;
}

static int dial(int port)
{
  struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(port) };
  int s = socket(AF_INET, SOCK_STREAM, 0), i;
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  for (i = 0; i < 50; i++) {
    if (connect(s, (struct sockaddr *)&a, sizeof a) == 0) return s;
    close(s);
    s = socket(AF_INET, SOCK_STREAM, 0);
    usleep(100000);
  }
  return -1;
}

/* a line sent, the answer until the end: 1 if it is what is expected */
static int ask(int port, const char * line, const char * answer)
{
  char b[128];
  int s = dial(port), n, k = 0;
  if (s < 0) return 0;
  write(s, line, strlen(line));
  while (k < (int)sizeof b && (n = (int)read(s, b + k, sizeof b - k)) > 0) k += n;
  close(s);
  return k == (int)strlen(answer) && !memcmp(b, answer, k);
}

static int status_of(pid_t pid)
{
  int st = -1;
  return waitpid(pid, &st, 0) == pid && WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

/* a server at one address (mynos-v4my: bound to 127.0.0.1, it was reached from
   the network): at 127.0.0.1, not at the card's; and the other way */
static int at(int type, struct in_addr a, int port)
{
  struct sockaddr_in s = { AF_INET, htons(port), a, { 0 } };
  int fd = socket(AF_INET, type, 0);
  if (bind(fd, (void *)&s, sizeof s) == 0 && (type != SOCK_STREAM || listen(fd, 4) == 0)) return fd;
  close(fd);
  return -1;
}

static int reaches(struct in_addr a, int port)
{
  struct sockaddr_in s = { AF_INET, htons(port), a, { 0 } };
  int fd = socket(AF_INET, SOCK_STREAM, 0), ok = connect(fd, (void *)&s, sizeof s) == 0;
  close(fd);
  return ok;
}

static void bound(void)
{
  struct in_addr lo = { htonl(INADDR_LOOPBACK) }, card = { 0 }, all = { 0 }, other = { htonl(0x08080808) };
  struct ifaddrs * l, * i;
  struct sockaddr_in me, from;
  socklen_t n = sizeof me;
  char b[8];
  int s, t, c;
  if (getifaddrs(&l) == 0) {
    for (i = l; i; i = i->ifa_next)
      if (i->ifa_addr && i->ifa_addr->sa_family == AF_INET && strcmp(i->ifa_name, "lo"))
        card = ((struct sockaddr_in *)i->ifa_addr)->sin_addr;
    freeifaddrs(l);
  }
  check("a card with an address", card.s_addr != 0);
  s = at(SOCK_STREAM, lo, 5610);
  check("a server at 127.0.0.1: reached there", s >= 0 && reaches(lo, 5610));
  check("  not at the card's address", !reaches(card, 5610));
  check("  getsockname says 127.0.0.1", getsockname(s, (void *)&me, &n) == 0 && me.sin_addr.s_addr == lo.s_addr && ntohs(me.sin_port) == 5610);
  check("  nobody else on its port, at all addresses", at(SOCK_STREAM, all, 5610) < 0 && errno == EADDRINUSE);
  t = at(SOCK_STREAM, card, 5610);
  check("  but at another one: reached there", t >= 0 && reaches(card, 5610));
  close(s); close(t);
  s = at(SOCK_STREAM, all, 5611);
  check("a server at all addresses: both", s >= 0 && reaches(lo, 5611) && reaches(card, 5611));
  check("  127.0.0.1 is not taken from it", at(SOCK_STREAM, lo, 5611) < 0 && errno == EADDRINUSE);
  close(s);
  check("an address that is not ours: EADDRNOTAVAIL", at(SOCK_STREAM, other, 5612) < 0 && errno == EADDRNOTAVAIL);
  s = at(SOCK_DGRAM, lo, 5613);
  c = socket(AF_INET, SOCK_DGRAM, 0);
  memset(&me, 0, sizeof me);
  me.sin_family = AF_INET; me.sin_port = htons(5613); me.sin_addr = card;
  sendto(c, "card", 4, 0, (void *)&me, sizeof me);
  me.sin_addr = lo;
  sendto(c, "lo", 2, 0, (void *)&me, sizeof me);
  n = sizeof from;
  check("UDP at 127.0.0.1: what is sent there, not to the card's", s >= 0 && recvfrom(s, b, sizeof b, 0, (void *)&from, &n) == 2 && !memcmp(b, "lo", 2));
  close(c); close(s);
}

int main(void)
{
  int l, i, ok, p[2];
  char b[64];
  pid_t server, kids[3];

  /* a process for each connection, its parent closing its own at once */
  if ((server = fork()) == 0) {
    if ((l = listener(5601)) < 0) _exit(1);
    for (i = 0; i < 4; i++) {
      int c = accept(l, NULL, NULL);
      if (c < 0) _exit(2);
      if (fork() == 0) {
        int n;
        close(l);
        usleep(100000);                    /* (the parent has closed it) */
        n = (int)read(c, b, sizeof b);
        write(c, "you said ", 9);
        write(c, b, n);
        close(c);
        _exit(0);
      }
      close(c);
    }
    close(l);
    while (waitpid(-1, NULL, 0) > 0) ;
    _exit(5);
  }
  for (ok = 1, i = 0; i < 4; i++) {
    char want[32];
    snprintf(b, sizeof b, "line %d", i);
    snprintf(want, sizeof want, "you said line %d", i);
    ok = ok && ask(5601, b, want);
  }
  check("a process for each connection", ok && status_of(server) == 5);

  /* three processes wait on one listening socket */
  l = listener(5602);
  pipe(p);
  for (i = 0; i < 3; i++)
    if ((kids[i] = fork()) == 0) {
      int c, done = 0;
      close(p[0]);
      while (done < 2) {
        char who = 'a' + i;
        int n;
        if ((c = accept(l, NULL, NULL)) < 0) _exit(3);
        n = (int)read(c, b, sizeof b);
        write(c, b, n);
        close(c);
        write(p[1], &who, 1);
        done++;
      }
      _exit(0);
    }
  close(l);
  close(p[1]);
  for (ok = 1, i = 0; i < 6; i++) ok = ok && ask(5602, "echo", "echo");
  for (i = 0; i < 3; i++) ok = ok && status_of(kids[i]) == 0;
  check("three processes on one listening socket", ok && read(p[0], b, sizeof b) > 0);
  close(p[0]);
  check("  closed by all of them: its port is free", (l = listener(5602)) >= 0);
  close(l);

  /* a daemon: the parent ends as soon as it has forked */
  if ((server = fork()) == 0) {
    if ((l = listener(5603)) < 0) _exit(1);
    if (fork() != 0) _exit(0);
    usleep(1500000);                       /* (netd has looked for the dead) */
    i = accept(l, NULL, NULL);
    write(i, "still here", 10);
    close(i);
    _exit(0);
  }
  check("a parent that ends at once: the child has the socket",
        status_of(server) == 0 && ask(5603, "", "still here"));

  bound();

  printf(failures ? "forksock: SOME CHECKS FAILED\n" : "forksock: all checks passed\n");
  return failures != 0;
}
