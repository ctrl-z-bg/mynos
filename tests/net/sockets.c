/* BSD sockets in libmynos (mynos-t9l): a C program on the network, run by
   the network test (net_test.ml) with the host's servers of
   tools/run-tests.sh: 47001 answers a line in capitals (TCP), 47053 a
   datagram (UDP). Prints one line per check; exits 0 if all passed. */
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <signal.h>
#include <unistd.h>
#include <pthread.h>
#include <poll.h>
#include <fcntl.h>
#include <time.h>
#include <sys/select.h>
#include <netdb.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <stdlib.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <net/if.h>
#include <ifaddrs.h>
#include <netpacket/packet.h>
#include <sys/ioctl.h>

static int failures;

static void check(const char * what, int ok)
{
  printf("sockets: %-44s %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) failures++;
}

static long ms_now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static struct sockaddr_in addr(const char * dotted, int port)
{
  struct sockaddr_in a;
  memset(&a, 0, sizeof a);
  a.sin_family = AF_INET;
  a.sin_port = htons(port);
  inet_pton(AF_INET, dotted, &a.sin_addr);
  return a;
}

/* all that comes until the peer closes */
static int read_all(int fd, char * buf, int max)
{
  int n = 0, k;
  while (n < max - 1 && (k = read(fd, buf + n, max - 1 - n)) > 0) n += k;
  buf[n] = 0;
  return n;
}

/* the server end of the local check: one connection, its line back
   reversed */
static int server_fd;
static volatile int rung;
static void rang(int sig) { (void)sig; rung++; }

static void * server(void * unused)
{
  struct sockaddr_in peer;
  socklen_t len = sizeof peer;
  char line[64];
  int c, n, i;
  (void)unused;
  if ((c = accept(server_fd, (struct sockaddr *)&peer, &len)) < 0) return NULL;
  n = recv(c, line, sizeof line, 0);
  for (i = 0; i < n / 2; i++) {
    char t = line[i]; line[i] = line[n - 1 - i]; line[n - 1 - i] = t;
  }
  if (n > 0) send(c, line, n, 0);
  close(c);
  return NULL;
}

/* after execve (below): 0 a connection to the host, n[0] a socket that
   listens, with a connection coming */
static int became(int l)
{
  char b[64];
  int c;
  if (write(0, "after exec\n", 11) != 11 || read_all(0, b, sizeof b) != 11 || strcmp(b, "AFTER EXEC\n")) return 2;
  if ((c = accept(l, NULL, NULL)) < 0) return 3;
  return write(c, "mine", 4) == 4 ? 7 : 4;
}

int main(int argc, char ** argv)
{
  struct addrinfo hints, * res = NULL;
  struct sockaddr_in a;
  struct stat st;
  struct timeval tv;
  char buf[256];
  int s, r, e;
  if (argc == 3 && !strcmp(argv[1], "--exec")) return became(atoi(argv[2]));

  /* getaddrinfo: a dotted address, a service by number and by name */
  memset(&hints, 0, sizeof hints);
  hints.ai_socktype = SOCK_STREAM;
  r = getaddrinfo("10.0.2.2", "47001", &hints, &res);
  check("getaddrinfo: an address and a port",
        r == 0 && res && res->ai_family == AF_INET &&
        ntohs(((struct sockaddr_in *)res->ai_addr)->sin_port) == 47001);
  {
    struct addrinfo * h = NULL;
    int ok = getaddrinfo("localhost", "http", &hints, &h) == 0 &&
             ((struct sockaddr_in *)h->ai_addr)->sin_addr.s_addr == htonl(INADDR_LOOPBACK) &&
             ntohs(((struct sockaddr_in *)h->ai_addr)->sin_port) == 80;
    if (h) freeaddrinfo(h);
    check("getaddrinfo: localhost, http", ok);
  }

  /* the ports netd chose (mynos-7wqy.52, Perl's tests): a datagram socket
     bound to 0, and the client's of a connection, as its server sees it */
  {
    struct sockaddr_in at, me, seen;
    struct pollfd p;
    socklen_t n;
    int u = socket(AF_INET, SOCK_DGRAM, 0), v = socket(AF_INET, SOCK_DGRAM, 0), l, c, k;
    at = addr("127.0.0.1", 0);
    r = bind(u, (struct sockaddr *)&at, sizeof at);
    n = sizeof at;
    r = r == 0 ? getsockname(u, (struct sockaddr *)&at, &n) : -1;
    check("UDP bound to port 0: getsockname says which", r == 0 && ntohs(at.sin_port) > 0);
    r = r == 0 && connect(v, (struct sockaddr *)&at, sizeof at) == 0 ? (int)send(v, "here", 4, 0) : -1;
    p.fd = u; p.events = POLLIN;
    check("  and a datagram finds it", r == 4 && poll(&p, 1, 3000) == 1 && recv(u, buf, 9, 0) == 4 && !memcmp(buf, "here", 4));
    n = sizeof me;
    check("  who sent it is at 127.0.0.1 too", getsockname(v, (struct sockaddr *)&me, &n) == 0
          && me.sin_addr.s_addr == htonl(INADDR_LOOPBACK) && me.sin_port);
    r = connect(u, (struct sockaddr *)&me, sizeof me) == 0 ? (int)send(u, "back", 4, 0) : -1;
    p.fd = v;
    check("  and it is answered there", r == 4 && poll(&p, 1, 3000) == 1 && recv(v, buf, 9, 0) == 4 && !memcmp(buf, "back", 4));
    close(u); close(v);
    l = socket(AF_INET, SOCK_STREAM, 0); c = socket(AF_INET, SOCK_STREAM, 0);
    at = addr("127.0.0.1", 0);
    n = sizeof at;
    r = bind(l, (struct sockaddr *)&at, sizeof at) == 0 && listen(l, 2) == 0 && getsockname(l, (struct sockaddr *)&at, &n) == 0
      ? connect(c, (struct sockaddr *)&at, sizeof at) : -1;
    n = sizeof me;
    r = r == 0 ? getsockname(c, (struct sockaddr *)&me, &n) : -1;
    n = sizeof seen;
    k = r == 0 ? accept(l, (struct sockaddr *)&seen, &n) : -1;
    check("getsockname of a client: as its server sees it", k >= 0 && me.sin_port && me.sin_port == seen.sin_port
          && me.sin_addr.s_addr == seen.sin_addr.s_addr);
    close(k); close(l); close(c);
  }

  /* a handler ends a wait (mynos-7wqy.58), or not with SA_RESTART */
  {
    struct sigaction h = { 0 }, old;
    struct itimerval in = { { 0, 0 }, { 0, 200000 } };
    struct sockaddr_in at = addr("127.0.0.1", 0);
    socklen_t n = sizeof at;
    int u = socket(AF_INET, SOCK_DGRAM, 0), v = socket(AF_INET, SOCK_DGRAM, 0), l = socket(AF_INET, SOCK_STREAM, 0);
    h.sa_handler = rang;
    sigaction(SIGALRM, &h, &old);
    bind(u, (struct sockaddr *)&at, sizeof at); getsockname(u, (struct sockaddr *)&at, &n);
    setitimer(ITIMER_REAL, &in, NULL);
    r = recv(u, buf, 9, 0); e = errno;
    check("recv of a datagram: a handler ends it, EINTR", r == -1 && e == EINTR && rung == 1);
    at = addr("127.0.0.1", 0);
    bind(l, (struct sockaddr *)&at, sizeof at); listen(l, 1);
    setitimer(ITIMER_REAL, &in, NULL);
    r = accept(l, NULL, NULL); e = errno;
    check("  accept: the same", r == -1 && e == EINTR && rung == 2);
    h.sa_flags = SA_RESTART; sigaction(SIGALRM, &h, NULL);
    n = sizeof at; getsockname(u, (struct sockaddr *)&at, &n);
    setitimer(ITIMER_REAL, &in, NULL);
    if (fork() == 0) { usleep(500000); sendto(v, "late", 4, 0, (struct sockaddr *)&at, sizeof at); _exit(0); }
    r = recv(u, buf, 9, 0);
    check("  with SA_RESTART it goes on", r == 4 && !memcmp(buf, "late", 4) && rung == 3);
    wait(NULL);
    sigaction(SIGALRM, &old, NULL);
    close(u); close(v); close(l);
  }

  /* TCP out: a line to the host, its answer until it closes */
  s = socket(AF_INET, SOCK_STREAM, 0);
  r = res ? connect(s, res->ai_addr, res->ai_addrlen) : -1;
  check("socket, connect", s >= 0 && r == 0);
  check("fstat: a socket", fstat(s, &st) == 0 && S_ISSOCK(st.st_mode));
  r = write(s, "hello sockets\n", 14);
  r = r == 14 ? read_all(s, buf, sizeof buf) : -1;
  printf("sockets: the host says: %s", r > 0 ? buf : "(nothing)\n");
  check("write, read: the host answers", r == 14 && !strcmp(buf, "HELLO SOCKETS\n"));
  check("close", close(s) == 0);
  check("a closed socket is gone", write(s, "x", 1) < 0 && errno == EBADF);
  if (res) freeaddrinfo(res);

  /* a half close (mynos-3fk9): no newline, the host answers at our end */
  s = socket(AF_INET, SOCK_STREAM, 0);
  a = addr("10.0.2.2", 47001);
  r = connect(s, (struct sockaddr *)&a, sizeof a);
  r = r == 0 ? (int)write(s, "half closed", 11) : -1;
  r = r == 11 ? shutdown(s, SHUT_WR) : -1;
  check("shutdown(SHUT_WR)", r == 0);
  r = r == 0 ? read_all(s, buf, sizeof buf) : -1;
  check("the host answers after our end", r == 11 && !strcmp(buf, "HALF CLOSED"));
  r = write(s, "x", 1);
  e = errno;
  check("a write after it: EPIPE", r < 0 && e == EPIPE);
  close(s);

  /* the sockets of a program that becomes another (doc/decisions/exec.md) */
  {
    int l = socket(AF_INET, SOCK_STREAM, 0), pid, st = 0;
    s = socket(AF_INET, SOCK_STREAM, 0);
    a = addr("10.0.2.2", 47001);
    r = connect(s, (struct sockaddr *)&a, sizeof a);
    a = addr("127.0.0.1", 7078);
    if (r == 0) r = bind(l, (struct sockaddr *)&a, sizeof a);
    if (r == 0) r = listen(l, 4);
    if ((pid = r == 0 ? fork() : -1) == 0) {
      char n[12];
      snprintf(n, sizeof n, "%d", l);
      dup2(s, 0);
      close(s);
      execl("/sockets", "sockets", "--exec", n, (char *)NULL);
      _exit(errno);
    }
    close(s); close(l);
    s = socket(AF_INET, SOCK_STREAM, 0);
    r = pid > 0 ? connect(s, (struct sockaddr *)&a, sizeof a) : -1;
    r = r == 0 ? read_all(s, buf, sizeof buf) : -1;
    check("execve: a connection as its 0, one that listens",
          r == 4 && !strcmp(buf, "mine") && waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 7);
    if (WEXITSTATUS(st) != 7) printf("sockets: (its status: %x, %d)\n", st, r);
    close(s);
  }

  /* a receive timeout: the host waits for a whole line */
  s = socket(AF_INET, SOCK_STREAM, 0);
  a = addr("10.0.2.2", 47001);
  tv.tv_sec = 0; tv.tv_usec = 300000;
  setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  connect(s, (struct sockaddr *)&a, sizeof a);
  r = recv(s, buf, sizeof buf, 0);
  e = errno;
  check("SO_RCVTIMEO: recv gives EAGAIN", r < 0 && e == EAGAIN);
  close(s);

  /* poll, select, a non-blocking socket (mynos-x8i) */
  {
    struct pollfd p;
    long t0 = ms_now(), dt;
    tv.tv_sec = 0; tv.tv_usec = 200000;
    r = select(0, NULL, NULL, NULL, &tv);
    dt = ms_now() - t0;
    check("select with no descriptors waits", r == 0 && dt >= 150 && dt < 1000);
    s = socket(AF_INET, SOCK_STREAM, 0);
    a = addr("10.0.2.2", 47001);
    connect(s, (struct sockaddr *)&a, sizeof a);
    fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK);
    r = recv(s, buf, sizeof buf, 0);
    e = errno;
    check("O_NONBLOCK: nothing yet, EAGAIN", r < 0 && e == EAGAIN);
    p.fd = s; p.events = POLLIN;
    t0 = ms_now();
    r = poll(&p, 1, 100);
    dt = ms_now() - t0;
    check("poll: nothing within 100 ms", r == 0 && dt >= 90);
    p.events = POLLOUT;
    check("poll: writable", poll(&p, 1, 0) == 1 && (p.revents & POLLOUT));
    send(s, "poll me\n", 8, 0);
    p.events = POLLIN;
    r = poll(&p, 1, 3000);
    check("poll: the answer comes", r == 1 && (p.revents & POLLIN));
    fcntl(s, F_SETFL, fcntl(s, F_GETFL) & ~O_NONBLOCK);
    r = read_all(s, buf, sizeof buf);
    check("and reads", r == 8 && !strcmp(buf, "POLL ME\n"));
    close(s);
  }

  /* refused */
  s = socket(AF_INET, SOCK_STREAM, 0);
  a = addr("10.0.2.2", 47002);
  r = connect(s, (struct sockaddr *)&a, sizeof a);
  e = errno;
  check("a refused connection: ECONNREFUSED", r < 0 && e == ECONNREFUSED);
  close(s);

  /* a connect that does not wait (mynos-2hbb): poll says when, SO_ERROR how */
  {
    struct pollfd p;
    socklen_t len = sizeof e;
    int k;
    for (k = 0; k < 2; k++) {
      s = socket(AF_INET, SOCK_STREAM, 0);
      fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK);
      a = addr("10.0.2.2", k ? 47002 : 47001);
      r = connect(s, (struct sockaddr *)&a, sizeof a);
      check(k ? "one to nobody: EINPROGRESS" : "a non-blocking connect: EINPROGRESS", r < 0 && errno == EINPROGRESS);
      p.fd = s; p.events = POLLOUT;
      r = poll(&p, 1, 5000);
      e = -1;
      getsockopt(s, SOL_SOCKET, SO_ERROR, &e, &len);
      check(k ? "refused: SO_ERROR says so" : "connected: writable, no error",
            r == 1 && (p.revents & POLLOUT) && e == (k ? ECONNREFUSED : 0));
      if (k == 0) {
        fcntl(s, F_SETFL, fcntl(s, F_GETFL) & ~O_NONBLOCK);
        r = write(s, "later\n", 6) == 6 ? read_all(s, buf, sizeof buf) : -1;
        check("and it talks", r == 6 && !strcmp(buf, "LATER\n"));
      }
      close(s);
    }
    s = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK, 0);
    a = addr("10.0.2.2", 47001);
    connect(s, (struct sockaddr *)&a, sizeof a);
    check("closed while connecting", close(s) == 0);
  }

  /* UDP: a datagram to the host and its answer */
  s = socket(AF_INET, SOCK_DGRAM, 0);
  tv.tv_sec = 3; tv.tv_usec = 0;
  setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  a = addr("10.0.2.2", 47053);
  r = sendto(s, "hello udp", 9, 0, (struct sockaddr *)&a, sizeof a);
  {
    struct pollfd p;
    p.fd = s; p.events = POLLIN;
    check("UDP: poll", poll(&p, 1, 3000) == 1 && p.revents == POLLIN);
    check("MSG_ERRQUEUE: no error, the data left",
          recv(s, buf, sizeof buf, MSG_ERRQUEUE) < 0 && errno == EAGAIN);
  }
  {
    struct sockaddr_in from;
    socklen_t len = sizeof from;
    int n = recvfrom(s, buf, sizeof buf - 1, 0, (struct sockaddr *)&from, &len);
    if (n >= 0) buf[n] = 0;
    check("UDP: sendto, recvfrom",
          r == 9 && n == 9 && !strcmp(buf, "HELLO UDP") &&
          ntohs(from.sin_port) == 47053);
  }
  close(s);

  /* a server here and a client of it: bind, listen, accept, our own
     address (lwIP's loopback) */
  server_fd = socket(AF_INET, SOCK_STREAM, 0);
  {
    int one = 1;
    pthread_t t;
    struct sockaddr_in peer;
    socklen_t len = sizeof peer;
    setsockopt(server_fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    a = addr("0.0.0.0", 8091);
    r = bind(server_fd, (struct sockaddr *)&a, sizeof a);
    check("bind, listen", r == 0 && listen(server_fd, 4) == 0);
    {
      fd_set rd;
      FD_ZERO(&rd); FD_SET(server_fd, &rd);
      tv.tv_sec = 0; tv.tv_usec = 100000;
      check("select: no connection yet", select(server_fd + 1, &rd, NULL, NULL, &tv) == 0);
      s = socket(AF_INET, SOCK_STREAM, 0);
      a = addr("10.0.2.15", 8091);
      r = connect(s, (struct sockaddr *)&a, sizeof a);
      FD_ZERO(&rd); FD_SET(server_fd, &rd);
      tv.tv_sec = 3; tv.tv_usec = 0;
      check("select: a connection to accept",
            select(server_fd + 1, &rd, NULL, NULL, &tv) == 1 && FD_ISSET(server_fd, &rd));
    }
    pthread_create(&t, NULL, server, NULL);
    send(s, "stressed", 8, 0);
    r = r == 0 ? recv(s, buf, sizeof buf, MSG_PEEK) : -1;
    r = r > 0 ? read_all(s, buf, sizeof buf) : -1;
    check("accept: our own server answers", r == 8 && !strcmp(buf, "desserts"));
    check("getpeername", getpeername(s, (struct sockaddr *)&peer, &len) == 0 &&
          ntohs(peer.sin_port) == 8091);
    close(s);
    pthread_join(t, NULL);
    close(server_fd);
  }

  /* netd's interfaces through if_nameindex, if_nametoindex and getifaddrs:
     the numbers SIOCGIFINDEX gives (mynos-m3mx.22: musl's asked netlink,
     if_nameindex said NULL) */
  {
    struct if_nameindex * l = if_nameindex(), * p;
    struct ifaddrs * all = NULL, * x;
    struct ifreq ifr;
    unsigned int eth = 0, lo = 0, n = 0, inorder = 1;
    char name[IF_NAMESIZE];
    int inet = 0, packet = 0, loopback = 0;
    for (p = l; p && p->if_index; p++, n++) {
      if (p->if_index != n + 1) inorder = 0;
      if (!strcmp(p->if_name, "eth0")) eth = p->if_index;
      if (!strcmp(p->if_name, "lo")) lo = p->if_index;
    }
    check("if_nameindex: lo and eth0, numbered from 1", l && eth && lo && inorder);
    if (l) if_freenameindex(l);
    s = socket(AF_INET, SOCK_DGRAM, 0);
    memset(&ifr, 0, sizeof ifr);
    strcpy(ifr.ifr_name, "eth0");
    check("if_nametoindex: eth0's, as SIOCGIFINDEX's", eth && if_nametoindex("eth0") == eth &&
          ioctl(s, SIOCGIFINDEX, &ifr) == 0 && (unsigned int)ifr.ifr_ifindex == eth);
    close(s);
    check("if_indextoname: back to eth0", eth && if_indextoname(eth, name) == name && !strcmp(name, "eth0"));
    errno = 0;
    r = (int)if_nametoindex("nosuch0");
    e = errno;
    check("an unknown name: 0, ENODEV", r == 0 && e == ENODEV);
    r = getifaddrs(&all);
    for (x = r == 0 ? all : NULL; x; x = x->ifa_next) {
      if (!x->ifa_addr) continue;
      if (!strcmp(x->ifa_name, "eth0") && x->ifa_addr->sa_family == AF_INET && x->ifa_netmask &&
          ((struct sockaddr_in *)x->ifa_addr)->sin_addr.s_addr == inet_addr("10.0.2.15")) inet = 1;
      if (!strcmp(x->ifa_name, "eth0") && x->ifa_addr->sa_family == AF_PACKET &&
          ((struct sockaddr_ll *)x->ifa_addr)->sll_halen == 6 &&
          (unsigned int)((struct sockaddr_ll *)x->ifa_addr)->sll_ifindex == eth) packet = 1;
      if (!strcmp(x->ifa_name, "lo") && (x->ifa_flags & IFF_LOOPBACK)) loopback = 1;
    }
    check("getifaddrs: eth0's address, its hardware's, lo", r == 0 && inet && packet && loopback);
    if (r == 0) freeifaddrs(all);
  }

  printf(failures ? "sockets: FAIL\n" : "sockets: all checks passed\n");
  return failures ? 1 : 0;
}
