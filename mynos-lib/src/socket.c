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
 * BSD sockets for C programs (mynos-t9l), over the network service netd
 * (protocol net/1: services/net/netd.c), as fileio.c puts files over the
 * file services. They replace the C library's at static link time (the
 * kernel has no socket calls).
 *
 * IPv4 only (AF_INET): TCP (SOCK_STREAM) and UDP (SOCK_DGRAM). A socket is
 * a descriptor from SOCK_FD_BASE (fdhooks.h); read, write and close work on
 * it too. Its netd socket is made when it is needed: by connect, listen or
 * accept for TCP, by bind or the first datagram for UDP.
 *
 * Each call is one request on a channel of its own, so a thread can wait
 * in recv while another sends on the same socket (netd keeps one waiting
 * Recv and one Send per socket).
 *
 * poll and select (fileio.c) ask netd's Poll, which answers as soon as
 * one of the sockets is ready. A non-blocking socket (O_NONBLOCK,
 * SOCK_NONBLOCK, MSG_DONTWAIT) asks it first, with no wait, and gives
 * EAGAIN when the call would wait; its connect still waits for the
 * connection (and returns 0, never EINPROGRESS).
 *
 * shutdown(SHUT_WR) is netd's Shutdown: the peer gets the end after the
 * data sent, and reads go on until its own end (a half close).
 *
 * ICMP's echo, for ping (socket(AF_INET, SOCK_RAW, IPPROTO_ICMP), BusyBox's):
 * not a raw socket. An echo request sent is netd's Ping, answered when the
 * reply came (or not: its timeout); the reply is made here, the IP header
 * and the ICMP echo reply with the request's id, sequence and data, and
 * read by recvfrom. Nothing else goes through it.
 *
 * Not here: options other than the timeouts (others are accepted and do nothing); a
 * bind to one address (a socket listens on all). Sockets belong to the
 * process that made them: a child after fork cannot use its parent's.
 */

#define _GNU_SOURCE                     /* (struct ucred) */
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <poll.h>
#include <pthread.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/time.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <net/if.h>
#include <net/if_arp.h>
#include <ifaddrs.h>
#include <netpacket/packet.h>
#include <sys/ioctl.h>
#include <mynos.h>
#include <mynos_fs.h>
#include <mynos_wire.h>
#include "fdhooks.h"
#include "inside.h"
#include "own_alloc.h"

#define NET "net/1"
enum { N_CONFIG = 0, N_RESOLVE = 2, N_CONNECT = 3, N_LISTEN = 4,
       N_ACCEPT = 5, N_SEND = 6, N_RECV = 7, N_CLOSE = 8, N_TIMEOUT = 9,
       N_UDP_BIND = 11, N_SEND_TO = 12, N_RECV_FROM = 13, N_POLL = 14,
       N_SHUTDOWN = 16, N_TAKE = 22, N_HAS = 23, N_PING = 1, N_INTERFACES = 26,
       N_LISTEN_AT = 27, N_UDP_BIND_AT = 28, N_LOCAL = 29 };

/* netd's Poll flags */
#define P_IN   1
#define P_OUT  2
#define P_HUP  4
#define P_ERR  8
#define P_NVAL 16

#define MAXRECV  16384          /* netd's most per Recv */
#define MAXSEND  32768          /* our most per Send */

struct msock {
  int used;                     /* 1; 2: closed while connecting (connector's) */
  int type;                     /* SOCK_STREAM or SOCK_DGRAM */
  int id;                       /* netd's socket, -1 for none yet */
  int port;                     /* bound to (0: none) */
  struct in_addr at;            /* and at which address (0: all) */
  int listening;
  int rd_shut;                  /* shutdown(SHUT_RD): reads give 0 */
  int wr_shut;                  /* shutdown(SHUT_WR): writes fail (EPIPE) */
  int has_peer;
  struct sockaddr_in peer;
  int timeout_ms;               /* SO_RCVTIMEO (0: none) */
  char * peeked;                /* bytes MSG_PEEK read, still to be read */
  size_t npeeked;
  int nonblock;                 /* O_NONBLOCK */
  int connecting;               /* a non-blocking connect under way */
  int error;                    /* how it ended (SO_ERROR) */
  int shared;                   /* since a fork: another process has it too */
  int options[8];               /* the options that do nothing, as they were set (kept_options) */
  struct local * local;         /* AF_UNIX's (below), or NULL */
};

static struct msock socks[SOCK_FD_MAX];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int net_port = -1;

/* ---- net/1 ---- */

static void net_start(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, NET);
  wire_put_int(w, kind);
}

/* netd's error messages as errno values */
static int net_errno(const char * m, unsigned int n)
{
  static const struct { const char * text; int err; } map[] = {
    { "connection refused", ECONNREFUSED }, { "timeout", ETIMEDOUT },
    { "connection reset", ECONNRESET }, { "connection aborted", ECONNABORTED },
    { "connection closed", EPIPE }, { "socket closed", EPIPE },
    { "sending shut down", EPIPE },
    { "not connected", ENOTCONN }, { "not a connected socket", ENOTCONN },
    { "no route to host", EHOSTUNREACH }, { "address in use", EADDRINUSE },
    { "out of memory", ENOMEM }, { "too many sockets", EMFILE },
    { "bad port", EINVAL }, { "not an address", EINVAL },
    { "datagram too large", EMSGSIZE }, { "host not found", EHOSTUNREACH },
    { "an Accept is already waiting", EBUSY }, { "a Recv is already waiting", EBUSY },
    { "a Send is already waiting", EBUSY },
    { "not your socket", EBADF }, { "not a socket", EBADF },
  };
  unsigned int i;
  for (i = 0; i < sizeof map / sizeof map[0]; i++)
    if (strlen(map[i].text) == n && !memcmp(map[i].text, m, n))
      return map[i].err;
  return EIO;
}

/* one request to netd on a channel of its own: 0 and the reply (r reads
   its value, the caller frees *msg), or -1 with errno set */
static int net_call(wire_writer * w, wire_reader * r, mynos_msg_t ** msg)
{
  int ch = -1, tries, failed;
  __mynos_inside_begin();               /* (the request, connection to end: inside.h) */
  for (tries = 0; tries < 2; tries++) {
    if (net_port < 0) net_port = mynos_registryLookUp((char *)"net");
    if (net_port < 0) break;
    if ((ch = mynos_connectToPort(net_port)) >= 0) break;
    net_port = -1;                       /* netd restarted: look it up again */
  }
  if (net_port < 0) { __mynos_inside_end(); wire_writer_free(w); errno = ENETDOWN; return -1; }
  if (w->error || mynos_send(ch, w->buf, w->len, 0) < 0 ||
      mynos_recv(ch, msg, 0, 0) < 0) {
    failed = w->error ? ENOMEM : ENETDOWN;
    mynos_freeChannel(ch);
    __mynos_inside_end();
    wire_writer_free(w);
    errno = failed;
    return -1;
  }
  mynos_freeChannel(ch);
  __mynos_inside_end();
  wire_writer_free(w);
  wire_reader_init(r, (*msg)->start, (*msg)->size);
  if (wire_get_int(r) != 0) {
    unsigned int n;
    const char * m = wire_get_string(r, &n);
    errno = r->error ? EIO : net_errno(m, n);
    mynos_freeMsg(msg);
    return -1;
  }
  return 0;
}

static int net_poll(const int * ids, const int * events, int n,
                    int timeout_ms, int * flags);

/* net_call on a socket that a fork shares: netd keeps one Accept, one Recv
   and one Send waiting on each. While another process's waits (EBUSY), this
   one waits for something to come, and asks again */
static int shared_call(struct msock * s, int want, wire_writer * w, wire_reader * r,
                       mynos_msg_t ** msg)
{
  long ms = 0;
  if (!s->shared) return net_call(w, r, msg);
  for (;;) {
    wire_writer again;
    int f;
    again = *w;                         /* (net_call frees what it sends) */
    if (!w->error && (again.buf = malloc(w->len)) == NULL) again.error = 1;
    if (!again.error) { memcpy(again.buf, w->buf, w->len); again.cap = w->len; }
    if (net_call(&again, r, msg) == 0) { wire_writer_free(w); return 0; }
    if (errno != EBUSY) break;
    if (s->timeout_ms && want == P_IN && ms >= s->timeout_ms) { errno = ETIMEDOUT; break; }
    net_poll(&s->id, &want, 1, 20, &f);
    if (f & want) mynos_sleep(1000);      /* (who waits there is being served) */
    ms += 20;
  }
  wire_writer_free(w);
  return -1;
}

/* a request whose reply is an int, or -1 */
static long long net_int(wire_writer * w)
{
  wire_reader r;
  mynos_msg_t * msg;
  long long v;
  if (net_call(w, &r, &msg) < 0) return -1;
  v = wire_get_int(&r);
  if (r.error) { errno = EIO; v = -1; }
  mynos_freeMsg(&msg);
  return v;
}

/* a request whose reply is unit */
static int net_unit(wire_writer * w)
{
  wire_reader r;
  mynos_msg_t * msg;
  if (net_call(w, &r, &msg) < 0) return -1;
  mynos_freeMsg(&msg);
  return 0;
}

static int net_set_timeout(int id, int ms)
{
  wire_writer w;
  net_start(&w, N_TIMEOUT);
  wire_put_int(&w, id);
  wire_put_int(&w, ms);
  return net_unit(&w);
}

static void net_close(int id)
{
  wire_writer w;
  int saved = errno;
  net_start(&w, N_CLOSE);
  wire_put_int(&w, id);
  net_unit(&w);
  errno = saved;
}

/* netd's Poll: the flags of n of its sockets, as soon as one is ready or
   after timeout_ms (negative: no limit); 0, or -1 */
static int net_poll(const int * ids, const int * events, int n,
                    int timeout_ms, int * flags)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int i;
  net_start(&w, N_POLL);
  wire_put_int(&w, n);
  for (i = 0; i < n; i++) { wire_put_int(&w, ids[i]); wire_put_int(&w, events[i]); }
  wire_put_int(&w, timeout_ms);
  if (net_call(&w, &r, &msg) < 0) return -1;
  if (wire_get_int(&r) != n) r.error = 1;
  for (i = 0; i < n; i++) flags[i] = (int)wire_get_int(&r);
  mynos_freeMsg(&msg);
  if (r.error) { errno = EIO; return -1; }
  return 0;
}

/* whether a call on a non-blocking socket would wait: EAGAIN then */
static int would_wait(int id, int want)
{
  int f;
  if (net_poll(&id, &want, 1, 0, &f) < 0) return 0;     /* let the call say */
  if (f & (want | P_HUP | P_ERR | P_NVAL)) return 0;
  errno = EAGAIN;
  return 1;
}

/* ---- addresses ---- */

static int to_sin(const struct sockaddr * a, socklen_t len,
                  struct sockaddr_in * sin)
{
  if (a == NULL || len < sizeof(struct sockaddr_in)) { errno = EINVAL; return -1; }
  memcpy(sin, a, sizeof *sin);
  if (sin->sin_family != AF_INET) { errno = EAFNOSUPPORT; return -1; }
  return 0;
}

static void put_sin(struct sockaddr * a, socklen_t * len,
                    const struct sockaddr_in * sin)
{
  if (a == NULL || len == NULL) return;
  memcpy(a, sin, *len < sizeof *sin ? *len : sizeof *sin);
  *len = sizeof *sin;
}

static int make_sin(const char * dotted, int port, struct sockaddr_in * sin)
{
  memset(sin, 0, sizeof *sin);
  sin->sin_family = AF_INET;
  sin->sin_port = htons(port);
  return inet_pton(AF_INET, dotted, &sin->sin_addr) == 1 ? 0 : -1;
}

/* ---- the descriptors ---- */

static int s_owns(int fd)
{
  return fd >= SOCK_FD_BASE && fd < SOCK_FD_BASE + SOCK_FD_MAX &&
         socks[fd - SOCK_FD_BASE].used == 1;
}

/* the socket a descriptor opened, or NULL with errno set: fileio.c gives
   the ops this, what a number stands for already found */
static struct msock * opened_sock(int fd)
{
  if (fd >= 0 && fd < SOCK_FD_BASE + SOCK_FD_MAX && fd >= SOCK_FD_BASE &&
      socks[fd - SOCK_FD_BASE].used == 1)
    return &socks[fd - SOCK_FD_BASE];
  errno = (fd >= 0 && (fd < SOCK_FD_BASE || (fd >= FD_HIGH_BASE && fd < FDS))) ? ENOTSOCK : EBADF;
  return NULL;
}

/* what a call on a program's number did (epoll's edges: fdhooks.h) */
static ssize_t went(int fd, ssize_t n, size_t count, int way)
{
  int of = __mynos_dup_of(fd);
  if (of >= 0 && of < FDS && __mynos_on_close && (n < 0 ? errno == EAGAIN : (size_t)n < count))
    __atomic_fetch_or(&__mynos_drained[of], way, __ATOMIC_RELEASE);
  return n;
}

/* the socket a program's number stands for */
static struct msock * sock_of(int fd)
{
  return opened_sock(__mynos_dup_of(fd));
}

static ssize_t s_read(int fd, void * buf, size_t count);
static ssize_t s_write(int fd, const void * buf, size_t count);
static int s_close(int fd);
static int s_fstat(int fd, struct stat * st);
static int s_poll(const int * fds, const short * events, int n,
                  int timeout_ms, short * revents);
static int s_fcntl(int fd, int cmd, long arg);
static int s_fork(int when, int pid);
static int s_local(int fd, int * in, int * out);
static int s_exec(const unsigned char * keep, char ** var);
static int s_ifreq(unsigned long req, void * arg);
static int s_offer(int fd, char * rec, int size);
static int s_take(const char * rec, int cloexec);

static const struct mynos_sock_ops ops = {
  s_owns, s_read, s_write, s_close, s_fstat, s_poll, s_fcntl, s_fork,
  s_local, s_exec, s_ifreq, s_offer, s_take
};

/* a new socket's name (its number: __mynos_number), or -1 */
static int new_sock(int type, int id)
{
  int i;
  pthread_mutex_lock(&lock);
  for (i = 0; i < SOCK_FD_MAX && socks[i].used; i++) ;
  if (i < SOCK_FD_MAX) {
    memset(&socks[i], 0, sizeof socks[i]);
    socks[i].used = 1;
    socks[i].type = type;
    socks[i].id = id;
  }
  pthread_mutex_unlock(&lock);
  if (i == SOCK_FD_MAX) { errno = EMFILE; return -1; }
  __mynos_cloexec[SOCK_FD_BASE + i] = 0;
  __mynos_sock_ops = &ops;
  __mynos_fork_ready();
  return SOCK_FD_BASE + i;
}

/* ---- AF_UNIX ----
   A socket of this machine is two of tmpfs's pipes, one each way, in the
   program's own file descriptors: poll, a fork and a program's end are
   theirs. One that listens is a pipe with the socket's name (a path of
   /tmp as it is, another's in /tmp/.socket...), where who connects writes
   a record of LOCAL_RECORD bytes: the name of its two pipes. accept reads
   it, opens them, and greets with its pid. connect returns before that, as
   on Linux: until the greeting comes it keeps the server's ends open too
   (kept), so that the pipes do not look closed. Not a file: stat does not
   see the name. Datagrams (socketpair's only): each with its length before
   it, FS_IOMAX at most.
   Descriptors passed (SCM_RIGHTS, sendmsg): beside each way's pipe a file
   of /tmp, its records, "BYTE COUNT" and a line for each descriptor
   (fileio.c's __mynos_fd_offer: a service's descriptor offered with a
   secret, a console's name), written before the bytes they go with; BYTE
   is where in the stream those bytes start. recvmsg reads the file, stops
   a read where the next record's bytes start, and gives that record's
   descriptors with them (__mynos_fd_take). A program that passes none
   never has the file; one that reads with read, not recvmsg, leaves them
   offered, the sender's. */

#define LOCAL_RECORD 64
static unsigned int made;       /* a name for each socket's pipes */
#define LOCAL_MAX (16384 - 4)

struct local {
  int in, out;                  /* the pipes' descriptors, or -1; a
                                   listener's own: read, and kept open */
  int bound;
  int waiting;                  /* connected, not greeted yet */
  int kept[2], door;            /* till then: the server's ends, its name */
  int pid;                      /* the other's */
  char path[108], peer[108];
  char fds_out[48], fds_in[48]; /* the files of descriptors passed, each way */
  long long sent, got;          /* the bytes written, and read, of each way */
  long long fds_pos;            /* how far fds_in has been read */
  char * fds_buf;               /* its records read, not given yet */
  size_t fds_len;
};

static struct local * new_local(void)
{
  struct local * l = calloc(1, sizeof *l);
  if (l) l->in = l->out = l->kept[0] = l->kept[1] = l->door = -1;
  else errno = ENOMEM;
  return l;
}

static void shut(int * fd)
{
  int e = errno;
  if (*fd >= 0) close(*fd);
  *fd = -1;
  errno = e;
}

static void free_local(struct local * l)
{
  /* (the files of descriptors passed, once the other end has gone: a
     process forked keeps the socket open, and reads them still) */
  if (l->fds_in[0] && l->in >= 0 && (__mynos_pipe_ready(l->in) & FS_HUNG_UP)) unlink(l->fds_in);
  if (l->fds_out[0] && l->out >= 0 && (__mynos_pipe_ready(l->out) & FS_HUNG_UP)) unlink(l->fds_out);
  free(l->fds_buf);
  shut(&l->in); shut(&l->out);
  shut(&l->kept[0]); shut(&l->kept[1]); shut(&l->door);
  free(l);
}

static void local_nonblock(struct msock * s, int on)
{
  s->nonblock = on;
  if (s->local->in >= 0) fcntl(s->local->in, F_SETFL, on ? O_NONBLOCK : 0);
  if (s->local->out >= 0 && !s->listening) fcntl(s->local->out, F_SETFL, on ? O_NONBLOCK : 0);
}

/* the pipe of a socket's address, its path as given; -1 with errno */
static int local_name(const struct sockaddr * a, socklen_t len, char * name, char * path)
{
  const struct sockaddr_un * u = (const void *)a;
  int n = (int)len - (int)offsetof(struct sockaddr_un, sun_path), i, k;
  char full[512];
  if (a == NULL || n <= 0 || n > 108 || u->sun_family != AF_UNIX) { errno = EINVAL; return -1; }
  memset(path, 0, 108);
  memcpy(path, u->sun_path, n);
  if (path[0] == 0) {                     /* Linux's abstract names */
    if (n < 2) { errno = EINVAL; return -1; }
    snprintf(full, sizeof full, "@%.*s", n - 1, path + 1);
  } else if (path[0] == '/') snprintf(full, sizeof full, "%.108s", path);
  else {
    if (getcwd(full, 256) == NULL) return -1;
    k = strlen(full);
    snprintf(full + k, sizeof full - k, "/%.108s", path);
  }
  if (!strncmp(full, "/tmp/", 5)) { strcpy(name, full); return 0; }
  k = snprintf(name, 256, "/tmp/.socket");
  for (i = 0; full[i] && k < 255; i++) name[k++] = full[i] == '/' ? '%' : full[i];
  name[k] = 0;
  return 0;
}

static int local_bind(struct msock * s, const struct sockaddr * a, socklen_t len)
{
  struct local * l = s->local;
  char name[600];
  int tries;
  if (l->bound || l->in >= 0) { errno = EINVAL; return -1; }
  if (local_name(a, len, name, l->path) < 0) return -1;
  for (tries = 0; tries < 2; tries++) {
    int w;
    l->in = __mynos_pipe(name, O_RDONLY | O_CREAT | O_EXCL, 1);
    if (l->in >= 0) {
      /* (a writer of our own: without one the pipe is over) */
      if ((l->out = __mynos_pipe(name, O_WRONLY, 0)) < 0) { shut(&l->in); return -1; }
      l->bound = 1;
      return 0;
    }
    if (errno != EEXIST) return -1;
    /* there already: a server's, or one nobody listens on any more */
    if ((w = __mynos_pipe(name, O_WRONLY, 0)) < 0) continue;
    tries += !(__mynos_pipe_ready(w) & FS_HUNG_UP) * 2;
    close(w);
    if (tries < 2) unlink(name);
  }
  errno = EADDRINUSE;
  return -1;
}

static int local_connect(struct msock * s, const struct sockaddr * a, socklen_t len)
{
  struct local * l = s->local;
  char name[600], one[80], two[80], record[LOCAL_RECORD] = "";
  if (l->in >= 0) { errno = l->bound ? EINVAL : EISCONN; return -1; }
  if (local_name(a, len, name, l->peer) < 0) return -1;
  if ((l->door = __mynos_pipe(name, O_WRONLY, 0)) < 0) return -1;
  if (__mynos_pipe_ready(l->door) & FS_HUNG_UP) { shut(&l->door); errno = ECONNREFUSED; return -1; }
  snprintf(record, sizeof record, "/tmp/.unix-%d-%u", (int)getpid(),
           __atomic_fetch_add(&made, 1, __ATOMIC_RELAXED));
  snprintf(one, sizeof one, "%s-c", record);            /* the client's, to the server */
  snprintf(two, sizeof two, "%s-s", record);
  snprintf(l->fds_out, sizeof l->fds_out, "%s-c.fds", record);
  snprintf(l->fds_in, sizeof l->fds_in, "%s-s.fds", record);
  if ((l->kept[0] = __mynos_pipe(one, O_RDONLY | O_CREAT | O_EXCL, 1)) >= 0 &&
      (l->out = __mynos_pipe(one, O_WRONLY, 0)) >= 0 &&
      (l->in = __mynos_pipe(two, O_RDONLY | O_CREAT | O_EXCL, 1)) >= 0 &&
      (l->kept[1] = __mynos_pipe(two, O_WRONLY, 0)) >= 0 &&
      write(l->door, record, sizeof record) == sizeof record) {
    l->waiting = 1;
    local_nonblock(s, s->nonblock);
    return 0;
  }
  shut(&l->in); shut(&l->out); shut(&l->kept[0]); shut(&l->kept[1]); shut(&l->door);
  return -1;
}

/* the greeting, if it has come: 0; -1 not yet (EAGAIN), or never: the
   server closed without accepting (ECONNRESET) */
static int greeted(struct msock * s)
{
  static pthread_mutex_t one = PTHREAD_MUTEX_INITIALIZER;
  struct local * l = s->local;
  int r = 0, can;
  if (!__atomic_load_n(&l->waiting, __ATOMIC_ACQUIRE)) return 0;
  pthread_mutex_lock(&one);
  if (l->waiting) {
    can = __mynos_pipe_ready(l->in);
    if (can & FS_CAN_READ) {
      if (read(l->in, &l->pid, sizeof l->pid) != sizeof l->pid) l->pid = 0;
    } else if (__mynos_pipe_ready(l->door) & FS_HUNG_UP) { r = -1; errno = ECONNRESET; }
    else { r = -1; errno = EAGAIN; }
    if (r == 0 || errno == ECONNRESET) {
      shut(&l->kept[0]); shut(&l->kept[1]); shut(&l->door);
      __atomic_store_n(&l->waiting, 0, __ATOMIC_RELEASE);
    }
  }
  pthread_mutex_unlock(&one);
  return r;
}

static int local_accept(struct msock * s, struct sockaddr * a, socklen_t * len, int flags)
{
  struct local * l = s->local, * n;
  for (;;) {
    char record[LOCAL_RECORD + 1], name[80];
    int me = getpid(), fd;
    ssize_t k = read(l->in, record, LOCAL_RECORD);
    if (k < 0) return -1;
    if (k != LOCAL_RECORD) { errno = EINVAL; return -1; }
    record[LOCAL_RECORD] = 0;
    if ((n = new_local()) == NULL) return -1;
    snprintf(name, sizeof name, "%s-c", record);
    n->in = __mynos_pipe(name, O_RDONLY, 0);
    unlink(name);
    snprintf(name, sizeof name, "%s-s", record);
    n->out = __mynos_pipe(name, O_WRONLY, 0);
    unlink(name);
    /* (who connected has gone already: a connection all the same, as on
       Linux, what it wrote to be read, then its end. Its pipes gone too
       (tmpfs keeps them some seconds): one with nothing in it. Going on to
       the next, accept waited for ever for a client that had come; Perl's
       IO::Socket tests, mynos-7wqy.51) */
    if (n->in < 0 || n->out < 0) {
      int p[2], q[2];
      shut(&n->in); shut(&n->out);
      if (pipe(p) < 0) { free_local(n); return -1; }
      if (pipe(q) < 0) { close(p[0]); close(p[1]); free_local(n); return -1; }
      close(p[1]); close(q[0]);
      n->in = p[0]; n->out = q[1];
    } else if (!(__mynos_pipe_ready(n->out) & FS_HUNG_UP) && write(n->out, &me, sizeof me) != sizeof me && errno != EPIPE) {
      free_local(n);
      return -1;
    }
    n->pid = atoi(record + strlen("/tmp/.unix-"));
    strcpy(n->path, l->path);
    snprintf(n->fds_out, sizeof n->fds_out, "%s-s.fds", record);
    snprintf(n->fds_in, sizeof n->fds_in, "%s-c.fds", record);
    if ((fd = new_sock(s->type, -1)) < 0) { free_local(n); return -1; }
    socks[fd - SOCK_FD_BASE].local = n;
    if (flags & SOCK_NONBLOCK) local_nonblock(&socks[fd - SOCK_FD_BASE], 1);
    __mynos_cloexec[fd] = (flags & SOCK_CLOEXEC) != 0;
    if (a && len && *len >= sizeof(sa_family_t)) {
      a->sa_family = AF_UNIX;
      *len = sizeof(sa_family_t);
    }
    return fd;
  }
}

static ssize_t local_send(struct msock * s, const char * buf, size_t len, int flags)
{
  struct local * l = s->local;
  ssize_t r;
  if (l->out < 0 || s->listening) { errno = l->bound || l->in < 0 ? ENOTCONN : EPIPE; return -1; }
  if ((flags & MSG_DONTWAIT) && !(__mynos_pipe_ready(l->out) & (FS_CAN_WRITE | FS_HUNG_UP))) {
    errno = EAGAIN;
    return -1;
  }
  if (s->type == SOCK_STREAM) {
    r = write(l->out, buf, len);
    if (r > 0) l->sent += r;
    return r;
  }
  {
    char * b;
    unsigned int n = len;
    if (len > LOCAL_MAX) { errno = EMSGSIZE; return -1; }
    if ((b = malloc(len + 4)) == NULL) { errno = ENOMEM; return -1; }
    memcpy(b, &n, 4);
    memcpy(b + 4, buf, len);
    r = write(l->out, b, len + 4);
    free(b);
    if (r > 0) l->sent += r;
    return r < 0 ? -1 : (ssize_t)len;
  }
}

static ssize_t local_recv(struct msock * s, char * buf, size_t len, int flags)
{
  struct local * l = s->local;
  long nap = 1;
  if (l->in < 0 || s->listening) { if (s->rd_shut) return 0; errno = ENOTCONN; return -1; }
  if (s->rd_shut) return 0;
  while (greeted(s) < 0) {
    if (errno != EAGAIN || s->nonblock || (flags & MSG_DONTWAIT)) return -1;
    mynos_sleep(nap * 1000);
    if (nap < 16) nap *= 2;
  }
  if (s->npeeked) {
    size_t n = len < s->npeeked ? len : s->npeeked;
    memcpy(buf, s->peeked, n);
    if (flags & MSG_PEEK) return n;
    memmove(s->peeked, s->peeked + n, s->npeeked - n);
    l->got += s->type == SOCK_STREAM ? n : s->npeeked + 4;
    s->npeeked = s->type == SOCK_STREAM ? s->npeeked - n : 0;
    return n;
  }
  if (s->nonblock || (flags & MSG_DONTWAIT) || s->timeout_ms) {
    struct pollfd p = { l->in, POLLIN, 0 };
    if (poll(&p, 1, s->nonblock || (flags & MSG_DONTWAIT) ? 0 : s->timeout_ms) == 0) {
      errno = EAGAIN;
      return -1;
    }
  }
  if (flags & MSG_PEEK) {
    ssize_t n;
    if (s->peeked == NULL && (s->peeked = malloc(LOCAL_MAX)) == NULL) { errno = ENOMEM; return -1; }
    n = local_recv(s, s->peeked, LOCAL_MAX, flags & ~MSG_PEEK);
    if (n <= 0) return n;
    l->got -= s->type == SOCK_STREAM ? n : n + 4;      /* (not read yet) */
    s->npeeked = n;
    return local_recv(s, buf, len, flags);
  }
  if (s->type == SOCK_STREAM) {
    ssize_t k = len ? read(l->in, buf, len) : 0;
    if (k > 0) l->got += k;
    return k;
  }
  {
    /* (written at once: all there once its length is) */
    unsigned int n, done = 0;
    char * b;
    ssize_t k = read(l->in, &n, 4);
    if (k <= 0) return k;
    if (k != 4 || n > LOCAL_MAX || (b = malloc(n ? n : 1)) == NULL) { errno = EIO; return -1; }
    while (done < n && (k = read(l->in, b + done, n - done)) > 0) done += k;
    l->got += 4 + done;
    if (n > len) n = len;
    memcpy(buf, b, n);
    free(b);
    return n;
  }
}

static int s_local(int fd, int * in, int * out)
{
  struct msock * s = &socks[fd - SOCK_FD_BASE];
  if (!s->local) return 0;
  greeted(s);
  *in = s->rd_shut ? -1 : s->local->in;
  *out = s->listening || s->local->out < 0 ? -1 : s->local->out;
  /* (a listener, or one not connected: never ready to write) */
  if (s->listening) *out = s->local->in;
  return 1;
}

static void put_un(struct sockaddr * a, socklen_t * len, const char * path)
{
  struct sockaddr_un u = { .sun_family = AF_UNIX };
  socklen_t n = offsetof(struct sockaddr_un, sun_path);
  if (a == NULL || len == NULL) return;
  memcpy(u.sun_path, path, sizeof u.sun_path);
  if (path[0]) n += strnlen(path, 107) + 1;
  memcpy(a, &u, *len < n ? *len : n);
  *len = n;
}

int socketpair(int domain, int type, int protocol, int fd[2])
{
  int t = type & ~(SOCK_CLOEXEC | SOCK_NONBLOCK), p[2], q[2], i;
  struct local * a, * b;
  if (domain != AF_UNIX) { errno = EOPNOTSUPP; return -1; }
  if (t != SOCK_STREAM && t != SOCK_DGRAM && t != SOCK_SEQPACKET) { errno = ESOCKTNOSUPPORT; return -1; }
  if (protocol) { errno = EPROTONOSUPPORT; return -1; }
  if ((a = new_local()) == NULL) return -1;
  if ((b = new_local()) == NULL) { free(a); return -1; }
  if (__mynos_pipes(p, 0) == 0) {
    a->in = p[0]; b->out = p[1];
    if (__mynos_pipes(q, 0) == 0) { b->in = q[0]; a->out = q[1]; }
  }
  a->pid = b->pid = getpid();
  {
    unsigned int m = __atomic_fetch_add(&made, 1, __ATOMIC_RELAXED);
    snprintf(a->fds_out, sizeof a->fds_out, "/tmp/.unix-%d-%u-a.fds", (int)getpid(), m);
    snprintf(a->fds_in, sizeof a->fds_in, "/tmp/.unix-%d-%u-b.fds", (int)getpid(), m);
    strcpy(b->fds_out, a->fds_in);
    strcpy(b->fds_in, a->fds_out);
  }
  fd[0] = fd[1] = -1;
  if (a->out < 0 || (fd[0] = new_sock(t, -1)) < 0 || (fd[1] = new_sock(t, -1)) < 0) {
    free_local(a); free_local(b);
    if (fd[0] >= 0) close(fd[0]);
    return -1;
  }
  socks[fd[0] - SOCK_FD_BASE].local = a;
  socks[fd[1] - SOCK_FD_BASE].local = b;
  for (i = 0; i < 2; i++) {
    if (type & SOCK_NONBLOCK) local_nonblock(&socks[fd[i] - SOCK_FD_BASE], 1);
    __mynos_cloexec[fd[i]] = (type & SOCK_CLOEXEC) != 0;
  }
  if ((fd[0] = __mynos_number(fd[0])) < 0) { close(fd[1]); errno = EMFILE; return -1; }
  if ((fd[1] = __mynos_number(fd[1])) < 0) { close(fd[0]); errno = EMFILE; return -1; }
  return 0;
}

int socket(int domain, int type, int protocol)
{
  int t = type & ~(SOCK_CLOEXEC | SOCK_NONBLOCK), fd;
  if (domain == AF_UNIX) {
    struct local * l;
    if (t != SOCK_STREAM && t != SOCK_SEQPACKET) { errno = ESOCKTNOSUPPORT; return -1; }
    if (protocol) { errno = EPROTONOSUPPORT; return -1; }
    if ((l = new_local()) == NULL) return -1;
    if ((fd = new_sock(t, -1)) < 0) { free(l); return -1; }
    socks[fd - SOCK_FD_BASE].local = l;
    socks[fd - SOCK_FD_BASE].nonblock = (type & SOCK_NONBLOCK) != 0;
    __mynos_cloexec[fd] = (type & SOCK_CLOEXEC) != 0;
    return __mynos_number(fd);
  }
  if (domain != AF_INET) { errno = EAFNOSUPPORT; return -1; }
  if (t == SOCK_RAW && protocol != IPPROTO_ICMP) { errno = EPROTONOSUPPORT; return -1; }
  if (t == SOCK_RAW) {                  /* ICMP's echo only (above) */
    if ((fd = new_sock(SOCK_RAW, -1)) >= 0) {
      socks[fd - SOCK_FD_BASE].nonblock = (type & SOCK_NONBLOCK) != 0;
      __mynos_cloexec[fd] = (type & SOCK_CLOEXEC) != 0;
    }
    return __mynos_number(fd);
  }
  if (t != SOCK_STREAM && t != SOCK_DGRAM) { errno = ESOCKTNOSUPPORT; return -1; }
  if (protocol != 0 &&
      protocol != (t == SOCK_STREAM ? IPPROTO_TCP : IPPROTO_UDP)) {
    errno = EPROTONOSUPPORT;
    return -1;
  }
  if ((fd = new_sock(t, -1)) >= 0) {
    socks[fd - SOCK_FD_BASE].nonblock = (type & SOCK_NONBLOCK) != 0;
    __mynos_cloexec[fd] = (type & SOCK_CLOEXEC) != 0;
  }
  return __mynos_number(fd);
}

/* the netd socket is new: the timeout asked before applies to it */
static int adopt(struct msock * s, long long id)
{
  if (id < 0) return -1;
  s->id = (int)id;
  if (s->timeout_ms) net_set_timeout(s->id, s->timeout_ms);
  return 0;
}

/* a UDP socket's netd socket, bound to s->port (0: any) */
/* a request that takes the socket's port, and its address if it has one */
static void net_open(wire_writer * w, struct msock * s, int all, int at)
{
  char b[INET_ADDRSTRLEN];
  net_start(w, s->at.s_addr ? at : all);
  if (s->at.s_addr) wire_put_cstring(w, inet_ntop(AF_INET, &s->at, b, sizeof b));
  wire_put_int(w, s->port);
}

static int udp_open(struct msock * s)
{
  wire_writer w;
  if (s->id >= 0) return 0;
  net_open(&w, s, N_UDP_BIND, N_UDP_BIND_AT);
  return adopt(s, net_int(&w));
}

/* whether an address is one of this machine's: 0.0.0.0, 127.x, an interface's */
static int own_address(struct in_addr a)
{
  struct ifaddrs * l, * i;
  int own = 0;
  if (a.s_addr == 0 || (ntohl(a.s_addr) >> 24) == 127) return 1;
  if (getifaddrs(&l) < 0) return 0;
  for (i = l; i && !own; i = i->ifa_next)
    own = i->ifa_addr && i->ifa_addr->sa_family == AF_INET
      && ((struct sockaddr_in *)i->ifa_addr)->sin_addr.s_addr == a.s_addr;
  freeifaddrs(l);
  return own;
}

int bind(int fd, const struct sockaddr * a, socklen_t len)
{
  struct msock * s = sock_of(fd);
  struct sockaddr_in sin;
  if (s && s->local) return local_bind(s, a, len);
  if (s == NULL || to_sin(a, len, &sin) < 0) return -1;
  if (s->port || s->id >= 0) { errno = EINVAL; return -1; }
  if (!own_address(sin.sin_addr)) { errno = EADDRNOTAVAIL; return -1; }
  s->port = ntohs(sin.sin_port);
  s->at = sin.sin_addr;
  if (s->type == SOCK_DGRAM && udp_open(s) < 0) { s->port = 0; s->at.s_addr = 0; return -1; }
  return 0;
}

int listen(int fd, int backlog)
{
  struct msock * s = sock_of(fd);
  wire_writer w;
  int tries, any;
  (void)backlog;                          /* netd keeps its own */
  if (s == NULL) return -1;
  if (s->local) {
    if (!s->local->bound) { errno = EINVAL; return -1; }
    s->listening = 1;
    local_nonblock(s, s->nonblock);
    return 0;
  }
  if (s->type != SOCK_STREAM) { errno = EOPNOTSUPP; return -1; }
  if (s->listening) return 0;
  if (s->id >= 0) { errno = EINVAL; return -1; }
  /* (port 0, or never bound: a free one of the dynamic ports, which
     getsockname says) */
  for (tries = any = s->port == 0 ? 64 : 0; ; tries--) {
    if (any) {
      struct timespec t;
      clock_gettime(CLOCK_MONOTONIC, &t);
      s->port = 49152 + ((unsigned int)t.tv_nsec / 7919 + (unsigned int)getpid() * 131 + (unsigned int)tries * 257) % 16384;
    }
    net_open(&w, s, N_LISTEN, N_LISTEN_AT);
    if (adopt(s, net_int(&w)) >= 0) break;
    if (errno == EIO) errno = EADDRINUSE;
    if (any) s->port = 0;
    if (errno != EADDRINUSE || tries <= 1) return -1;
  }
  s->listening = 1;
  return 0;
}

/* before a request that waits at netd (a receive, an accept), in a program
   whose handlers may come meanwhile: the wait is poll's, which a handler
   ends; then the request finds what it wants. 0, or -1: EINTR (a handler
   without SA_RESTART), EAGAIN (SO_RCVTIMEO). (A request cut short would be
   netd's to undo; mynos-7wqy.58) */
static int wait_cut(int fd, struct msock * s)
{
  struct pollfd p = { fd, POLLIN, 0 };
  unsigned int cut = __mynos_handlers_cut();
  if (!__mynos_handlers_here()) return 0;
  for (;;) {
    int r = poll(&p, 1, s->timeout_ms ? s->timeout_ms : -1);
    if (r > 0) return 0;
    if (r == 0) { errno = EAGAIN; return -1; }
    if (errno != EINTR) return 0;        /* (the request says what is wrong) */
    if (__mynos_handlers_cut() != cut) { errno = EINTR; return -1; }
  }
}

int accept4(int fd, struct sockaddr * a, socklen_t * len, int flags)
{
  struct msock * s = sock_of(fd);
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  char addr[64];
  long long id, port;
  int nfd;
  if (s == NULL) return -1;
  if (!s->listening) { errno = EINVAL; return -1; }
  if (s->local) return __mynos_number((int)went(fd, local_accept(s, a, len, flags), 0, POLLIN));
  if (s->nonblock && would_wait(s->id, P_IN)) return (int)went(fd, -1, 0, POLLIN);
  if (!s->nonblock && wait_cut(fd, s) < 0) return -1;
  net_start(&w, N_ACCEPT);
  wire_put_int(&w, s->id);
  if (shared_call(s, P_IN, &w, &r, &msg) < 0) {
    if (errno == ETIMEDOUT) errno = EAGAIN;      /* SO_RCVTIMEO */
    return -1;
  }
  id = wire_get_int(&r);
  wire_get_cstring(&r, addr, sizeof addr);
  port = wire_get_int(&r);
  mynos_freeMsg(&msg);
  if (r.error) { errno = EIO; return -1; }
  if ((nfd = new_sock(SOCK_STREAM, (int)id)) < 0) { net_close((int)id); return -1; }
  s = &socks[nfd - SOCK_FD_BASE];
  s->nonblock = (flags & SOCK_NONBLOCK) != 0;
  __mynos_cloexec[nfd] = (flags & SOCK_CLOEXEC) != 0;
  s->has_peer = make_sin(addr, (int)port, &s->peer) == 0;
  if (s->has_peer) put_sin(a, len, &s->peer);
  return __mynos_number(nfd);
}

int accept(int fd, struct sockaddr * a, socklen_t * len)
{
  return accept4(fd, a, len, 0);
}

/* A non-blocking connect: a thread of its own waits for netd's answer;
   poll says POLLOUT once it is there, getsockopt(SO_ERROR) which */
struct connection { struct msock * s; struct sockaddr_in to; };

static long long tcp_connect(const struct sockaddr_in * to)
{
  char dotted[INET_ADDRSTRLEN];
  wire_writer w;
  inet_ntop(AF_INET, &to->sin_addr, dotted, sizeof dotted);
  net_start(&w, N_CONNECT);
  wire_put_cstring(&w, dotted);
  wire_put_int(&w, ntohs(to->sin_port));
  return net_int(&w);
}

static void * connector(void * arg)
{
  struct connection c = *(struct connection *)arg;
  long long id;
  int closed;
  free(arg);
  id = tcp_connect(&c.to);
  pthread_mutex_lock(&lock);
  if ((closed = c.s->used == 2)) c.s->used = 0;
  else {
    if (id >= 0) { c.s->id = (int)id; c.s->has_peer = 1; c.s->peer = c.to; }
    else c.s->error = errno;
    __atomic_store_n(&c.s->connecting, 0, __ATOMIC_RELEASE);
  }
  pthread_mutex_unlock(&lock);
  if (closed && id >= 0) net_close((int)id);
  return NULL;
}

static int connect_later(struct msock * s, const struct sockaddr_in * to)
{
  struct connection * c = malloc(sizeof *c);
  pthread_attr_t a;
  pthread_t t;
  int e;
  if (c == NULL) { errno = ENOMEM; return -1; }
  c->s = s;
  c->to = *to;
  s->connecting = 1;
  s->error = 0;
  pthread_attr_init(&a);
  pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
  pthread_attr_setstacksize(&a, 65536);
  e = pthread_create(&t, &a, connector, c);
  pthread_attr_destroy(&a);
  if (e) { s->connecting = 0; free(c); errno = EAGAIN; return -1; }
  errno = EINPROGRESS;
  return -1;
}

int connect(int fd, const struct sockaddr * a, socklen_t len)
{
  struct msock * s = sock_of(fd);
  struct sockaddr_in sin;
  if (s && s->local) return local_connect(s, a, len);
  if (s == NULL) return -1;
  if (s->type == SOCK_DGRAM && a && len >= sizeof(sa_family_t) &&
      a->sa_family == AF_UNSPEC) {
    s->has_peer = 0;                      /* dissolve the association */
    return 0;
  }
  if (to_sin(a, len, &sin) < 0) return -1;
  if (s->type == SOCK_DGRAM) {            /* the default destination */
    if (udp_open(s) < 0) return -1;       /* (and a port of its own from now on, Linux's) */
    s->peer = sin;
    s->has_peer = 1;
    return 0;
  }
  if (s->listening) { errno = EINVAL; return -1; }
  if (s->connecting) { errno = EALREADY; return -1; }
  if (s->id >= 0) { errno = EISCONN; return -1; }
  if (s->nonblock) return connect_later(s, &sin);
  if (adopt(s, tcp_connect(&sin)) < 0) return -1;
  s->peer = sin;
  s->has_peer = 1;
  return 0;
}

/* ---- data ---- */

static ssize_t tcp_send(struct msock * s, const char * buf, size_t len)
{
  size_t done = 0;
  if (s->id < 0 || s->listening) { errno = ENOTCONN; return -1; }
  if (s->wr_shut) { errno = EPIPE; return -1; }
  if (len == 0) return 0;
  while (done < len) {
    size_t n = len - done > MAXSEND ? MAXSEND : len - done;
    wire_writer w;
    long long sent;
    net_start(&w, N_SEND);
    wire_put_int(&w, s->id);
    wire_put_string(&w, buf + done, n);
    if ((sent = net_int(&w)) < 0) {
      if (s->shared && errno == EBUSY) { mynos_sleep(1000); continue; }
      return done ? (ssize_t)done : -1;
    }
    done += sent;
  }
  return done;
}

static ssize_t udp_send(struct msock * s, const char * buf, size_t len,
                        const struct sockaddr_in * to)
{
  wire_writer w;
  char dotted[INET_ADDRSTRLEN];
  if (udp_open(s) < 0) return -1;
  inet_ntop(AF_INET, &to->sin_addr, dotted, sizeof dotted);
  net_start(&w, N_SEND_TO);
  wire_put_int(&w, s->id);
  wire_put_cstring(&w, dotted);
  wire_put_int(&w, ntohs(to->sin_port));
  wire_put_string(&w, buf, len);
  return net_int(&w);
}

/* ---- ICMP's echo (ping) ---- */

static unsigned short ip_sum(const unsigned char * p, size_t n)
{
  unsigned long sum = 0;
  for (; n > 1; p += 2, n -= 2) sum += (p[0] << 8) | p[1];
  if (n) sum += p[0] << 8;
  while (sum >> 16) sum = (sum & 0xFFFF) + (sum >> 16);
  return (unsigned short)~sum;
}

/* an echo request: netd's Ping; its reply, if it came, kept for recvfrom
   (s->peeked: replies one after the other, each its length first) */
static ssize_t icmp_send(struct msock * s, const unsigned char * buf, size_t len,
                         const struct sockaddr_in * to)
{
  wire_writer w;
  char host[16];
  unsigned char * p;
  size_t n = 20 + len;
  long long ms;
  if (len < 8 || buf[0] != 8) { errno = EINVAL; return -1; }   /* an echo request only */
  if (len > 1472) { errno = EMSGSIZE; return -1; }
  inet_ntop(AF_INET, &to->sin_addr, host, sizeof host);
  net_start(&w, N_PING);
  wire_put_cstring(&w, host);
  wire_put_int(&w, s->timeout_ms > 0 ? s->timeout_ms : 1000);
  ms = net_int(&w);
  if (ms < 0) return errno == ETIMEDOUT ? (ssize_t)len : -1;   /* no answer: as lost on the way */
  pthread_mutex_lock(&lock);
  p = realloc(s->peeked, s->npeeked + 2 + n);
  if (p) {
    unsigned char * q = p + s->npeeked;
    unsigned short sum;
    s->peeked = (char *)p;
    q[0] = n >> 8; q[1] = n & 0xFF; q += 2;
    memset(q, 0, 20);                   /* IPv4: from the host asked, to us */
    q[0] = 0x45; q[2] = n >> 8; q[3] = n & 0xFF; q[8] = 64; q[9] = IPPROTO_ICMP;
    memcpy(q + 12, &to->sin_addr, 4);
    sum = ip_sum(q, 20); q[10] = sum >> 8; q[11] = sum & 0xFF;
    memcpy(q + 20, buf, len);           /* the echo, answered */
    q[20] = 0; q[22] = q[23] = 0;
    sum = ip_sum(q + 20, len); q[22] = sum >> 8; q[23] = sum & 0xFF;
    s->npeeked += 2 + n;
  }
  pthread_mutex_unlock(&lock);
  return len;
}

/* the next reply, waited for (a signal's handler may send meanwhile:
   BusyBox's ping sends from SIGALRM's) */
static ssize_t icmp_recv(struct msock * s, unsigned char * buf, size_t len, int flags,
                         struct sockaddr * a, socklen_t * alen)
{
  struct sockaddr_in from;
  size_t n;
  long waited = 0;
  for (;;) {
    pthread_mutex_lock(&lock);
    if (s->npeeked >= 2) break;
    pthread_mutex_unlock(&lock);
    if (s->nonblock || (flags & MSG_DONTWAIT)) { errno = EAGAIN; return -1; }
    if (s->timeout_ms > 0 && waited >= s->timeout_ms) { errno = EAGAIN; return -1; }
    if (usleep(10000) < 0) return -1;   /* EINTR: a signal */
    waited += 10;
  }
  n = ((unsigned char)s->peeked[0] << 8) | (unsigned char)s->peeked[1];
  memcpy(buf, s->peeked + 2, n < len ? n : len);
  memset(&from, 0, sizeof from);
  from.sin_family = AF_INET;
  memcpy(&from.sin_addr, s->peeked + 2 + 12, 4);
  memmove(s->peeked, s->peeked + 2 + n, s->npeeked - 2 - n);
  s->npeeked -= 2 + n;
  pthread_mutex_unlock(&lock);
  put_sin(a, alen, &from);
  return n < len ? n : len;
}

static ssize_t to_sock(struct msock * s, const void * buf, size_t len, int flags,
                       const struct sockaddr * a, socklen_t alen)
{
  struct sockaddr_in to;
  if (s == NULL) return -1;
  if (s->local) return local_send(s, buf, len, flags);
  if (s->type == SOCK_STREAM) {
    if ((s->nonblock || (flags & MSG_DONTWAIT)) && s->id >= 0 && !s->listening &&
        len > 0 && would_wait(s->id, P_OUT))
      return -1;
    return tcp_send(s, buf, len);
  }
  if (a != NULL) {
    if (to_sin(a, alen, &to) < 0) return -1;
  } else if (s->has_peer) {
    to = s->peer;
  } else {
    errno = EDESTADDRREQ;
    return -1;
  }
  if (s->type == SOCK_RAW) return icmp_send(s, buf, len, &to);
  return udp_send(s, buf, len, &to);
}

ssize_t sendto(int fd, const void * buf, size_t len, int flags,
               const struct sockaddr * a, socklen_t alen)
{
  return went(fd, to_sock(sock_of(fd), buf, len, flags, a, alen), len, POLLOUT);
}

ssize_t send(int fd, const void * buf, size_t len, int flags)
{
  return sendto(fd, buf, len, flags, NULL, 0);
}

/* one Recv: at most len bytes, 0 at the end of the stream */
static ssize_t tcp_recv(struct msock * s, char * buf, size_t len)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  const char * data;
  unsigned int n;
  if (s->npeeked) {
    n = len < s->npeeked ? len : s->npeeked;
    memcpy(buf, s->peeked, n);
    memmove(s->peeked, s->peeked + n, s->npeeked - n);
    s->npeeked -= n;
    return n;
  }
  net_start(&w, N_RECV);
  wire_put_int(&w, s->id);
  wire_put_int(&w, len > MAXRECV ? MAXRECV : len);
  if (shared_call(s, P_IN, &w, &r, &msg) < 0) {
    if (errno == ETIMEDOUT) errno = EAGAIN;      /* SO_RCVTIMEO */
    if (errno == EPIPE) return 0;                /* closed: the end */
    return -1;
  }
  data = wire_get_string(&r, &n);
  if (r.error) { mynos_freeMsg(&msg); errno = EIO; return -1; }
  if (n > len) n = len;
  memcpy(buf, data, n);
  mynos_freeMsg(&msg);
  return n;
}

/* MSG_PEEK: read, and keep what was read for the next reads */
static ssize_t tcp_peek(struct msock * s, char * buf, size_t len)
{
  if (s->npeeked == 0) {
    char tmp[MAXRECV];
    ssize_t n = tcp_recv(s, tmp, len > MAXRECV ? MAXRECV : len);
    char * p;
    if (n <= 0) return n;
    if ((p = malloc(n)) == NULL) { errno = ENOMEM; return -1; }
    memcpy(p, tmp, n);
    free(s->peeked);
    s->peeked = p;
    s->npeeked = n;
  }
  if (len > s->npeeked) len = s->npeeked;
  memcpy(buf, s->peeked, len);
  return len;
}

static ssize_t from_sock(int fd, struct msock * s, void * buf, size_t len, int flags,
                         struct sockaddr * a, socklen_t * alen)
{
  if (s == NULL) return -1;
  if (flags & MSG_ERRQUEUE) { errno = EAGAIN; return -1; }   /* none kept: not the data */
  if (s->local) {
    if (a && alen) *alen = 0;
    return local_recv(s, buf, len, flags);
  }
  if (s->type == SOCK_RAW) return icmp_recv(s, buf, len, flags, a, alen);
  if (s->type == SOCK_STREAM) {
    size_t done = 0;
    ssize_t n;
    if (s->id < 0 || s->listening) { errno = ENOTCONN; return -1; }
    if (s->rd_shut || len == 0) return 0;
    if ((s->nonblock || (flags & MSG_DONTWAIT)) && !s->npeeked &&
        would_wait(s->id, P_IN))
      return -1;
    if (!s->nonblock && !(flags & MSG_DONTWAIT) && !s->npeeked && len && wait_cut(fd, s) < 0) return -1;
    if (flags & MSG_PEEK) n = tcp_peek(s, buf, len);
    else do {                             /* MSG_WAITALL: all of it */
      n = tcp_recv(s, (char *)buf + done, len - done);
      if (n > 0) done += n;
    } while ((flags & MSG_WAITALL) && n > 0 && done < len);
    if (!(flags & MSG_PEEK) && done) n = done;
    if (n >= 0 && s->has_peer) put_sin(a, alen, &s->peer);
    return n;
  } else {
    wire_writer w;
    wire_reader r;
    mynos_msg_t * msg;
    char addr[64];
    const char * data;
    unsigned int n;
    long long port;
    struct sockaddr_in from;
    if (udp_open(s) < 0) return -1;
    if (flags & MSG_PEEK) { errno = EOPNOTSUPP; return -1; }
    if ((s->nonblock || (flags & MSG_DONTWAIT)) && would_wait(s->id, P_IN))
      return -1;
    if (!s->nonblock && !(flags & MSG_DONTWAIT) && wait_cut(fd, s) < 0) return -1;
    net_start(&w, N_RECV_FROM);
    wire_put_int(&w, s->id);
    wire_put_int(&w, len ? (len > MAXRECV ? MAXRECV : len) : 1);
    if (net_call(&w, &r, &msg) < 0) {
      if (errno == ETIMEDOUT) errno = EAGAIN;
      return -1;
    }
    wire_get_cstring(&r, addr, sizeof addr);
    port = wire_get_int(&r);
    data = wire_get_string(&r, &n);
    if (r.error) { mynos_freeMsg(&msg); errno = EIO; return -1; }
    if (n > len) n = len;                 /* the rest of the datagram is lost */
    memcpy(buf, data, n);
    mynos_freeMsg(&msg);
    if (make_sin(addr, (int)port, &from) == 0) put_sin(a, alen, &from);
    return n;
  }
}

ssize_t recvfrom(int fd, void * buf, size_t len, int flags,
                 struct sockaddr * a, socklen_t * alen)
{
  return went(fd, from_sock(fd, sock_of(fd), buf, len, flags, a, alen), len, POLLIN);
}

ssize_t recv(int fd, void * buf, size_t len, int flags)
{
  return recvfrom(fd, buf, len, flags, NULL, NULL);
}

/* ---- descriptors passed (SCM_RIGHTS): the records beside the stream ---- */

#define PASS_MAX 64                     /* descriptors in one message */
#define PASS_LINE 400                  /* (a socket's: its two pipes' and its own) */

/* the descriptors' records, written before the bytes they go with */
static int local_pass(struct msock * s, const int * fds, int n)
{
  struct local * l = s->local;
  char * rec, line[PASS_LINE];
  size_t len;
  int i, k, f, ok = 1;
  if (l->out < 0 || s->listening || !l->fds_out[0]) { errno = ENOTCONN; return -1; }
  if (n > PASS_MAX) { errno = EINVAL; return -1; }
  if ((rec = malloc(32 + (size_t)n * PASS_LINE)) == NULL) { errno = ENOMEM; return -1; }
  len = sprintf(rec, "%lld %d\n", l->sent, n);
  for (i = 0; i < n && ok; i++) {
    if (__mynos_fd_offer(fds[i], line, sizeof line) < 0) ok = 0;
    else len += sprintf(rec + len, "%s\n", line);
  }
  if (ok && (f = __mynos_open_hidden(l->fds_out, O_WRONLY | O_CREAT | O_APPEND, 0600)) >= 0) {
    ok = write(f, rec, len) == (ssize_t)len;
    close(f);
  } else ok = 0;
  if (!ok) {                            /* (what was offered, back) */
    int e = errno;
    char * p = strchr(rec, '\n');
    for (k = 0; p && k < i; k++) {
      char * q = strchr(++p, '\n');
      if (!q) break;
      *q = 0;
      __mynos_fd_unoffer(p);
      p = q;
    }
    errno = e;
  }
  free(rec);
  return ok ? 0 : -1;
}

/* the records written since we last looked, at the end of fds_buf */
static void local_records(struct local * l)
{
  char b[1024];
  ssize_t k;
  int f;
  if (!l->fds_in[0] || (f = __mynos_open_hidden(l->fds_in, O_RDONLY, 0)) < 0) return;
  if (lseek(f, l->fds_pos, SEEK_SET) == l->fds_pos)
    while ((k = read(f, b, sizeof b)) > 0) {
      char * nb = realloc(l->fds_buf, l->fds_len + k + 1);
      if (!nb) break;
      memcpy(nb + l->fds_len, b, k);
      l->fds_buf = nb;
      l->fds_len += k;
      l->fds_buf[l->fds_len] = 0;
      l->fds_pos += k;
    }
  close(f);
}

/* the first record whole: where its bytes start, how many lines, its
   length in fds_buf (0: none) */
static size_t local_first(struct local * l, long long * at, int * count, const char ** lines)
{
  char * p = l->fds_buf, * e;
  int i;
  if (!p || !l->fds_len || sscanf(p, "%lld %d", at, count) != 2 || !(e = strchr(p, '\n'))) return 0;
  *lines = ++e;
  for (i = 0; i < *count; i++) {
    if (!(e = strchr(e, '\n'))) return 0;
    e++;
  }
  return e - p;
}

/* sendmsg and recvmsg: one buffer, the rest copied through it */
ssize_t sendmsg(int fd, const struct msghdr * m, int flags)
{
  size_t total = 0, off = 0;
  char * buf;
  ssize_t n;
  int i;
  if (m->msg_control && m->msg_controllen) {
    int fds[PASS_MAX], nfds = 0;
    struct cmsghdr * c;
    for (c = CMSG_FIRSTHDR((struct msghdr *)m); c; c = CMSG_NXTHDR((struct msghdr *)m, c))
      if (c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS) {
        int k = (c->cmsg_len - CMSG_LEN(0)) / sizeof(int);
        if (nfds + k > PASS_MAX) { errno = EINVAL; return -1; }
        memcpy(fds + nfds, CMSG_DATA(c), k * sizeof(int));
        nfds += k;
      }
    if (nfds) {
      struct msock * s = sock_of(fd);
      if (!s || !s->local) { errno = s ? EOPNOTSUPP : ENOTSOCK; return -1; }
      if (local_pass(s, fds, nfds) < 0) return -1;
    }
  }
  for (i = 0; i < (int)m->msg_iovlen; i++) total += m->msg_iov[i].iov_len;
  if ((buf = malloc(total ? total : 1)) == NULL) { errno = ENOMEM; return -1; }
  for (i = 0; i < (int)m->msg_iovlen; i++) {
    memcpy(buf + off, m->msg_iov[i].iov_base, m->msg_iov[i].iov_len);
    off += m->msg_iov[i].iov_len;
  }
  n = sendto(fd, buf, total, flags, m->msg_name, m->msg_namelen);
  free(buf);
  return n;
}

#ifdef __i386__
/* musl's recvmmsg calls it, and has it beside its own recvmsg: messages
   with the time they came at, which here have none */
void __convert_scm_timestamps(struct msghdr * m, socklen_t had) { (void)m; (void)had; }
#endif

ssize_t recvmsg(int fd, struct msghdr * m, int flags)
{
  size_t total = 0, off = 0, limit, give = 0;
  char * buf;
  ssize_t n;
  int i, count = 0, got = 0, fds[PASS_MAX], truncated = 0;
  const char * lines = NULL;
  struct msock * s = NULL;
  socklen_t alen = m->msg_namelen;
  for (i = 0; i < (int)m->msg_iovlen; i++) total += m->msg_iov[i].iov_len;
  limit = total;
  /* descriptors passed: the bytes up to the next record's, or that
     record's with its descriptors */
  if (m->msg_control && m->msg_controllen >= CMSG_LEN(sizeof(int)) && !(flags & MSG_PEEK) &&
      (s = sock_of(fd)) && s->local) {
    struct local * l = s->local;
    long long at;
    size_t len;
    /* (the bytes there first: their record was written before them, and is
       there then; looked at before a wait, it might come during it. A
       connect not greeted yet first: its greeting made poll return before
       the record was written, and the message came without its descriptors,
       a client that reads at once after its connect, on a slow machine:
       mynos-m3mx.16's check, Wine's clients of wineserver) */
    if (!s->nonblock && !(flags & MSG_DONTWAIT) && !s->npeeked) {
      struct pollfd w = { fd, POLLIN, 0 };
      long nap = 1;
      while (greeted(s) < 0) {
        if (errno != EAGAIN) return -1;
        mynos_sleep(nap * 1000);
        if (nap < 16) nap *= 2;
      }
      if (poll(&w, 1, s->timeout_ms ? s->timeout_ms : -1) < 0) return -1;
    }
    local_records(l);
    if ((len = local_first(l, &at, &count, &lines))) {
      if (at <= l->got) {
        give = len;
        if (s->type == SOCK_STREAM) {   /* (and not into the next one's) */
          long long at2;
          int c2;
          const char * l2;
          char * save = l->fds_buf;
          size_t savelen = l->fds_len;
          l->fds_buf += len; l->fds_len -= len;
          if (local_first(l, &at2, &c2, &l2) && at2 > l->got && (size_t)(at2 - l->got) < limit)
            limit = at2 - l->got;
          l->fds_buf = save; l->fds_len = savelen;
        }
      } else if (s->type == SOCK_STREAM && (size_t)(at - l->got) < limit) limit = at - l->got;
    }
  }
  if ((buf = malloc(total ? total : 1)) == NULL) { errno = ENOMEM; return -1; }
  n = recvfrom(fd, buf, limit, flags & ~MSG_CMSG_CLOEXEC, m->msg_name, m->msg_name ? &alen : NULL);
  if (give && n >= 0) {
    struct local * l = s->local;
    char line[PASS_LINE];
    const char * p = lines;
    for (i = 0; i < count && i < PASS_MAX; i++) {
      const char * e = strchr(p, '\n');
      int k = e - p, f;
      if (k >= (int)sizeof line) k = sizeof line - 1;
      memcpy(line, p, k);
      line[k] = 0;
      p = e + 1;
      if ((f = __mynos_fd_take(line, (flags & MSG_CMSG_CLOEXEC) != 0)) < 0) continue;
      if (CMSG_SPACE((got + 1) * sizeof(int)) > m->msg_controllen) { close(f); truncated = 1; continue; }
      fds[got++] = f;
    }
    memmove(l->fds_buf, l->fds_buf + give, l->fds_len - give + 1);
    l->fds_len -= give;
  }
  for (i = 0; n > 0 && i < (int)m->msg_iovlen && off < (size_t)n; i++) {
    size_t k = m->msg_iov[i].iov_len;
    if (k > (size_t)n - off) k = n - off;
    memcpy(m->msg_iov[i].iov_base, buf + off, k);
    off += k;
  }
  free(buf);
  if (m->msg_name) m->msg_namelen = alen;
  m->msg_flags = truncated ? MSG_CTRUNC : 0;
  if (got) {
    struct cmsghdr * c = CMSG_FIRSTHDR(m);
    c->cmsg_level = SOL_SOCKET;
    c->cmsg_type = SCM_RIGHTS;
    c->cmsg_len = CMSG_LEN(got * sizeof(int));
    memcpy(CMSG_DATA(c), fds, got * sizeof(int));
    m->msg_controllen = CMSG_SPACE(got * sizeof(int));
  } else m->msg_controllen = 0;
  return n;
}

/* read, write and close on a socket (fileio.c) */
static ssize_t s_read(int fd, void * buf, size_t count)
{
  return from_sock(fd, opened_sock(fd), buf, count, 0, NULL, NULL);
}

static ssize_t s_write(int fd, const void * buf, size_t count)
{
  return to_sock(opened_sock(fd), buf, count, 0, NULL, 0);
}

static int s_close(int fd)
{
  struct msock * s = opened_sock(fd);
  if (s == NULL) return -1;
  pthread_mutex_lock(&lock);
  if (s->connecting) {                    /* the connector's to free */
    s->used = 2;
    pthread_mutex_unlock(&lock);
    return 0;
  }
  pthread_mutex_unlock(&lock);
  if (s->local) free_local(s->local);
  s->local = NULL;
  if (s->id >= 0) net_close(s->id);
  free(s->peeked);
  pthread_mutex_lock(&lock);
  s->used = 0;
  pthread_mutex_unlock(&lock);
  return 0;
}

static int s_fstat(int fd, struct stat * st)
{
  if (opened_sock(fd) == NULL) return -1;
  memset(st, 0, sizeof *st);
  st->st_mode = S_IFSOCK | 0777;
  st->st_nlink = 1;
  st->st_blksize = 4096;
  return 0;
}

/* poll on sockets (fileio.c's poll): what is known here, then netd's
   Poll for the rest */
static int s_poll(const int * fds, const short * events, int n,
                  int timeout_ms, short * revents)
{
  int ids[SOCK_FD_MAX * 2], want[SOCK_FD_MAX * 2], which[SOCK_FD_MAX * 2];
  int flags[SOCK_FD_MAX * 2];
  short mask;
  int i, k = 0, count = 0, connecting = 0;
  for (i = 0; i < n; i++) {
    struct msock * s = s_owns(fds[i]) ? &socks[fds[i] - SOCK_FD_BASE] : NULL;
    mask = events[i] | POLLHUP | POLLERR | POLLNVAL;
    revents[i] = 0;
    if (s == NULL) revents[i] = POLLNVAL;
    else if (__atomic_load_n(&s->connecting, __ATOMIC_ACQUIRE)) {  /* (fileio.c's poll looks again) */
      if (timeout_ms < 0 || timeout_ms > 5) timeout_ms = 5;
      connecting = 1;
    }
    else if (s->npeeked || s->rd_shut) revents[i] = POLLIN | POLLRDNORM;
    else if (s->id < 0)                   /* not connected, or unbound UDP */
      revents[i] = s->type != SOCK_STREAM ? POLLOUT | POLLWRNORM : POLLOUT | POLLHUP;
    else if (k < (int)(sizeof ids / sizeof ids[0])) {
      ids[k] = s->id;
      want[k] = ((events[i] & (POLLIN | POLLRDNORM)) ? P_IN : 0) |
                ((events[i] & (POLLOUT | POLLWRNORM)) ? P_OUT : 0);
      which[k++] = i;
    }
    revents[i] &= mask;
    if (revents[i]) count++;
  }
  if (k > 0) {
    if (net_poll(ids, want, k, count ? 0 : timeout_ms, flags) < 0) return -1;
    for (i = 0; i < k; i++) {
      short e = 0;
      if (flags[i] & P_IN) e |= POLLIN | POLLRDNORM;
      if (flags[i] & P_OUT) e |= POLLOUT | POLLWRNORM;
      if (flags[i] & P_HUP) e |= POLLHUP;
      if (flags[i] & P_ERR) e |= POLLERR;
      if (flags[i] & P_NVAL) e |= POLLNVAL;
      e &= events[which[i]] | POLLHUP | POLLERR | POLLNVAL;
      revents[which[i]] = e;
      if (e) count++;
    }
  }
  else if (connecting && !count && timeout_ms > 0) mynos_sleep(timeout_ms * 1000);
  return count;
}

static int s_fcntl(int fd, int cmd, long arg)
{
  struct msock * s = opened_sock(fd);
  if (s == NULL) return -1;
  switch (cmd) {
  case F_GETFL: return O_RDWR | (s->nonblock ? O_NONBLOCK : 0);
  case F_SETFL:
    if (s->local) local_nonblock(s, (arg & O_NONBLOCK) != 0);
    else s->nonblock = (arg & O_NONBLOCK) != 0;
    return 0;
  default: errno = EINVAL; return -1;
  }
}

/* execve (fileio.c, exec.c): netd knows a socket's owner by its pid, which
   stays; the new program is told of each, in MYNOS_SOCKS=PID;SOCKET;... (the
   pid: a program that does not know the variable leaves it to its
   children, which have none of these). A socket: its place, its type, netd's
   number, port, bits, the peer's address and port, the timeout; of an
   AF_UNIX one also its two pipes, numbers of the program's that go with it,
   and the other's pid. Not kept: a connect under way, and what MSG_PEEK
   had read */
#define FIELDS 11
#define LOCAL_MORE (4 + 3 * 21 + 2 * 48)     /* (an AF_UNIX one's: |L...) */
enum { B_LISTENING = 1, B_RD_SHUT = 2, B_WR_SHUT = 4, B_PEER = 8, B_NONBLOCK = 16, B_SHARED = 32, B_LOCAL = 64 };

static int s_exec(const unsigned char * keep, char ** var)
{
  char * p;
  int i, k, any = 0;
  if ((*var = malloc(32 + SOCK_FD_MAX * (FIELDS * 12 + LOCAL_MORE))) == NULL) { errno = ENOMEM; return -1; }
  p = *var + sprintf(*var, "MYNOS_SOCKS=%d", (int)getpid());
  for (i = 0; i < SOCK_FD_MAX; i++) {
    struct msock * s = &socks[i];
    struct local * l = s->local;
    int kept = s->used == 1 && keep[i] && !s->connecting;
    if (s->used != 1) continue;
    if (l) {
      int * own[5] = { &l->in, &l->out, &l->kept[0], &l->kept[1], &l->door };
      if (kept) greeted(s);
      for (k = 0; k < 5; k++) if (*own[k] >= 0) __mynos_cloexec[*own[k]] = !(kept && k < 2);
    }
    if (!kept) continue;
    any = 1;
    p += sprintf(p, ";%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d", i, s->type, s->id, s->port,
                 (s->listening ? B_LISTENING : 0) | (s->rd_shut ? B_RD_SHUT : 0) | (s->wr_shut ? B_WR_SHUT : 0) |
                 (s->has_peer ? B_PEER : 0) | (s->nonblock ? B_NONBLOCK : 0) | (s->shared ? B_SHARED : 0) |
                 (l ? B_LOCAL : 0),
                 (int)s->peer.sin_addr.s_addr, s->peer.sin_port, s->timeout_ms,
                 l ? l->in : -1, l ? l->out : -1, l ? l->pid : 0);
  }
  /* (an AF_UNIX one's descriptors passed: its files and how far each way
     has gone, after a '|', where a program of an older libmynos stops
     reading; without them sendmsg with descriptors gave ENOTCONN after an
     exec, Wine's new process's: mynos-m3mx.14) */
  for (i = 0; i < SOCK_FD_MAX; i++) {
    struct msock * s = &socks[i];
    struct local * l = s->local;
    if (s->used != 1 || !keep[i] || s->connecting || !l) continue;
    p += sprintf(p, "|L%d,%lld,%lld,%lld,%s,%s", i, l->sent, l->got, l->fds_pos - (long long)l->fds_len,
                 l->fds_out[0] ? l->fds_out : "-", l->fds_in[0] ? l->fds_in : "-");
  }
  if (!any) { free(*var); *var = NULL; }
  return 0;
}

/* an AF_UNIX socket's state from a record: its descriptors passed (the two
   files, how far each way went; "-": none) */
static void local_state(struct local * l, long long sent, long long got, long long pos,
                        const char * out, const char * in)
{
  l->sent = sent; l->got = got; l->fds_pos = pos;
  if (strcmp(out, "-")) snprintf(l->fds_out, sizeof l->fds_out, "%s", out);
  if (strcmp(in, "-")) snprintf(l->fds_in, sizeof l->fds_in, "%s", in);
}

/* SCM_RIGHTS of an AF_UNIX socket (mynos-m3mx.14; Wine passes a new
   process's to wineserver): its two pipes offered as files are (fileio.c),
   and its own state: "S TYPE BITS PID SENT GOT POS OUT IN|IN'S|OUT'S".
   It stays the sender's too, as after a fork; one that listens, or connects
   still, is not passed (EOPNOTSUPP) */
static int s_offer(int fd, char * rec, int size)
{
  struct msock * s;
  struct local * l;
  char a[PASS_LINE], b[PASS_LINE];
  int n;
  if (!s_owns(fd)) { errno = EBADF; return -1; }
  s = &socks[fd - SOCK_FD_BASE];
  if (!(l = s->local) || s->listening || s->connecting) { errno = EOPNOTSUPP; return -1; }
  greeted(s);
  if (l->in < 0 || l->out < 0 || l->waiting) { errno = ENOTCONN; return -1; }
  if (__mynos_fd_offer(l->in, a, sizeof a) < 0) return -1;
  if (__mynos_fd_offer(l->out, b, sizeof b) < 0) { __mynos_fd_unoffer(a); return -1; }
  n = snprintf(rec, size, "S %d %d %d %lld %lld %lld %s %s|%s|%s", s->type,
               (s->rd_shut ? B_RD_SHUT : 0) | (s->wr_shut ? B_WR_SHUT : 0) | (s->nonblock ? B_NONBLOCK : 0),
               l->pid, l->sent, l->got, l->fds_pos - (long long)l->fds_len,
               l->fds_out[0] ? l->fds_out : "-", l->fds_in[0] ? l->fds_in : "-", a, b);
  if (n < 0 || n >= size) { __mynos_fd_unoffer(a); __mynos_fd_unoffer(b); errno = EMSGSIZE; return -1; }
  return 0;
}

static int s_take(const char * rec, int cloexec)
{
  char out[48], in[48], part[PASS_LINE];
  const char * bar = strchr(rec, '|'), * bar2 = bar ? strchr(bar + 1, '|') : NULL;
  int type, bits, pid, fd, i;
  long long sent, got, pos;
  struct local * l;
  struct msock * s;
  /* (the paths up to a space or '|': %s took IN's '|' and what follows, and
     the taker never found its passed descriptors' file: wineserver got none
     of a new process's pipes) */
  if (sscanf(rec, "S %d %d %d %lld %lld %lld %47[^ |] %47[^ |]", &type, &bits, &pid, &sent, &got, &pos, out, in) != 8 ||
      !bar2) { errno = EINVAL; return -1; }
  if ((l = new_local()) == NULL) return -1;
  for (i = 0; i < 2; i++) {
    const char * from = i ? bar2 + 1 : bar + 1;
    int k = i ? (int)strlen(from) : (int)(bar2 - from), f;
    if (k <= 0 || k >= (int)sizeof part) { free_local(l); errno = EINVAL; return -1; }
    memcpy(part, from, k);
    part[k] = 0;
    if ((f = __mynos_fd_take_inner(part)) < 0) { int e = errno; free_local(l); errno = e; return -1; }
    if (i == 0) l->in = f; else l->out = f;
  }
  l->pid = pid;
  local_state(l, sent, got, pos, out, in);
  if ((fd = new_sock(type, -1)) < 0) { int e = errno; free_local(l); errno = e; return -1; }
  s = &socks[fd - SOCK_FD_BASE];
  s->local = l;
  s->rd_shut = (bits & B_RD_SHUT) != 0;
  s->wr_shut = (bits & B_WR_SHUT) != 0;
  if (bits & B_NONBLOCK) local_nonblock(s, 1);
  __mynos_cloexec[fd] = cloexec != 0;
  __mynos_fork_ready();
  if ((fd = __mynos_number(fd)) < 0) { errno = EMFILE; return -1; }
  return fd;
}

__attribute__((constructor)) static void take_socks(void)
{
  char * p = getenv("MYNOS_SOCKS");
  /* (ld-mynos: the program's to take, as fileio.c's MYNOS_FDS: ld-mynos's
     own copy of the library took them first, and the program found its
     sockets gone: a Linux program's stdio given as a socket pair, Bun's
     children, mynos-n1kt.3) */
  if (!p || getenv("MYNOS_EXEC")) return;
  if (strtol(p, &p, 10) == getpid())
    while (*p == ';') {
      int f[FIELDS], k;
      struct msock * s;
      for (k = 0; k < FIELDS && (*p == ';' || *p == ','); k++) f[k] = (int)strtol(p + 1, &p, 10);
      if (k < FIELDS || f[0] < 0 || f[0] >= SOCK_FD_MAX) break;
      s = &socks[f[0]];
      memset(s, 0, sizeof *s);
      s->type = f[1]; s->id = f[2]; s->port = f[3];
      s->listening = (f[4] & B_LISTENING) != 0;
      s->rd_shut = (f[4] & B_RD_SHUT) != 0;
      s->wr_shut = (f[4] & B_WR_SHUT) != 0;
      s->has_peer = (f[4] & B_PEER) != 0;
      s->nonblock = (f[4] & B_NONBLOCK) != 0;
      s->shared = (f[4] & B_SHARED) != 0;
      s->peer.sin_family = AF_INET;
      s->peer.sin_addr.s_addr = (in_addr_t)f[5];
      s->peer.sin_port = (in_port_t)f[6];
      s->timeout_ms = f[7];
      if (f[4] & B_LOCAL) {
        if ((s->local = new_local()) == NULL) break;
        s->local->in = f[8]; s->local->out = f[9]; s->local->pid = f[10];
      }
      s->used = 1;
      __mynos_sock_ops = &ops;
      __mynos_fork_ready();
    }
  while (*p == '|' && p[1] == 'L') {            /* (an AF_UNIX one's descriptors passed) */
    char out[48], in[48];
    long long sent, got, pos;
    int i, k = 0;
    if (sscanf(p + 2, "%d,%lld,%lld,%lld,%47[^,|],%47[^,|]%n", &i, &sent, &got, &pos, out, in, &k) < 6 || !k) break;
    if (i >= 0 && i < SOCK_FD_MAX && socks[i].used == 1 && socks[i].local)
      local_state(socks[i].local, sent, got, pos, out, in);
    p += 2 + k;
  }
  unsetenv("MYNOS_SOCKS");
}

/* a fork (fileio.c): the child takes each of its parent's sockets, which is
   then of both (net/1's take); a connect under way stays the parent's */
static int s_fork(int when, int pid)
{
  int i, last = -1, e = errno, r = 0;
  if (when == FORK_CHILD) {
    static const pthread_mutex_t fresh = PTHREAD_MUTEX_INITIALIZER;
    lock = fresh;
  }
  for (i = 0; i < SOCK_FD_MAX; i++) {
    struct msock * s = &socks[i];
    wire_writer w;
    if (s->used != 1) { if (when == FORK_CHILD) s->used = 0; continue; }
    if (s->connecting) {
      if (when == FORK_CHILD) { s->connecting = 0; s->error = ECONNABORTED; }
      continue;
    }
    if (s->id < 0) continue;
    if (when == FORK_BEFORE) s->shared = 1;
    else if (when == FORK_TAKEN) last = s->id;
    else {
      net_start(&w, N_TAKE);
      wire_put_int(&w, s->id);
      if (net_unit(&w) < 0) s->id = -1;
    }
  }
  if (when == FORK_TAKEN) {
    wire_writer w;
    wire_reader rd;
    mynos_msg_t * msg;
    if (last < 0) return 1;
    net_start(&w, N_HAS);
    wire_put_int(&w, last);
    wire_put_int(&w, pid);
    /* (a netd without it, or the socket closed meanwhile: no more to wait for) */
    if (net_call(&w, &rd, &msg) < 0) r = 1;
    else { r = wire_get_bool(&rd); mynos_freeMsg(&msg); }
  }
  errno = e;
  return r;
}

/* SHUT_RD stops the reads here; SHUT_WR is netd's Shutdown (the peer
   gets the end, reads go on); SHUT_RDWR closes the connection */
int shutdown(int fd, int how)
{
  wire_writer w;
  struct msock * s = sock_of(fd);
  if (s == NULL) return -1;
  if (s->local) {
    if (how != SHUT_RD && how != SHUT_WR && how != SHUT_RDWR) { errno = EINVAL; return -1; }
    if (s->local->in < 0 || s->listening) { errno = ENOTCONN; return -1; }
    if (how != SHUT_RD) shut(&s->local->out);
    if (how != SHUT_WR) s->rd_shut = 1;
    return 0;
  }
  if (s->type == SOCK_STREAM && (s->id < 0 || s->listening)) {
    errno = ENOTCONN;
    return -1;
  }
  switch (how) {
  case SHUT_RD: s->rd_shut = 1; return 0;
  case SHUT_RDWR:
    if (s->id >= 0) net_close(s->id);
    s->id = -1;
    s->rd_shut = 1;
    return 0;
  case SHUT_WR:
    if (s->type != SOCK_STREAM) { errno = ENOTCONN; return -1; }
    if (s->wr_shut) return 0;
    net_start(&w, N_SHUTDOWN);
    wire_put_int(&w, s->id);
    if (net_unit(&w) < 0) {
      if (errno == EIO) errno = EOPNOTSUPP;     /* an older netd */
      return -1;
    }
    s->wr_shut = 1;
    return 0;
  default: errno = EINVAL; return -1;
  }
}

/* ---- options ---- */

/* the options taken that do nothing here: what was set is said again. {what
   getsockopt says before, and is given back} */
static const struct { int level, name, first; } kept_options[] = {
  { SOL_SOCKET, SO_REUSEADDR, 0 }, { SOL_SOCKET, SO_KEEPALIVE, 0 }, { SOL_SOCKET, SO_BROADCAST, 0 },
  { SOL_SOCKET, SO_REUSEPORT, 0 }, { SOL_SOCKET, SO_SNDBUF, 65536 }, { SOL_SOCKET, SO_RCVBUF, 65536 },
  { IPPROTO_TCP, TCP_NODELAY, 0 },
};
static int kept_option(int level, int name)
{
  int i;
  for (i = 0; i < (int)(sizeof kept_options / sizeof kept_options[0]); i++)
    if (kept_options[i].level == level && kept_options[i].name == name) return i;
  return -1;
}

int setsockopt(int fd, int level, int name, const void * v, socklen_t len)
{
  struct msock * s = sock_of(fd);
  int k = kept_option(level, name), i;
  if (s == NULL) return -1;
  if (level == SOL_SOCKET && name == SO_RCVTIMEO) {
    const struct timeval * tv = v;
    if (len < sizeof *tv) { errno = EINVAL; return -1; }
    s->timeout_ms = tv->tv_sec * 1000 + (tv->tv_usec + 999) / 1000;
    if (s->id >= 0) return net_set_timeout(s->id, s->timeout_ms);
    return 0;
  }
  if (k >= 0) {                           /* accepted, nothing to do: kept, less its first value */
    if (len < sizeof i) { errno = EINVAL; return -1; }
    memcpy(&i, v, sizeof i);
    s->options[k] = i - kept_options[k].first;
    return 0;
  }
  if (level == SOL_SOCKET && (name == SO_SNDTIMEO || name == SO_LINGER)) return 0;
  errno = ENOPROTOOPT;
  return -1;
}

int getsockopt(int fd, int level, int name, void * v, socklen_t * len)
{
  struct msock * s = sock_of(fd);
  int i, k;
  if (s == NULL) return -1;
  if (level == SOL_SOCKET && name == SO_RCVTIMEO && *len >= sizeof(struct timeval)) {
    struct timeval tv;
    tv.tv_sec = s->timeout_ms / 1000;
    tv.tv_usec = (s->timeout_ms % 1000) * 1000;
    memcpy(v, &tv, sizeof tv);
    *len = sizeof tv;
    return 0;
  }
  if (s->local && level == SOL_SOCKET && name == SO_PEERCRED && *len >= sizeof(struct ucred)) {
    struct ucred c = { s->local->pid, 0, 0 };
    greeted(s);
    c.pid = s->local->pid;
    memcpy(v, &c, sizeof c);
    *len = sizeof c;
    return 0;
  }
  if (*len < sizeof(int)) { errno = EINVAL; return -1; }
  if ((k = kept_option(level, name)) >= 0) i = s->options[k] + kept_options[k].first;
  else if (level != SOL_SOCKET) { errno = ENOPROTOOPT; return -1; }
  else switch (name) {
  case SO_TYPE: i = s->type; break;
  case SO_ERROR: i = s->error; break;
  case SO_DOMAIN: i = s->local ? AF_UNIX : AF_INET; break;
  case SO_PROTOCOL: i = s->local ? 0 : s->type == SOCK_STREAM ? IPPROTO_TCP : IPPROTO_UDP; break;
  case SO_ACCEPTCONN: i = s->listening != 0; break;
  default: errno = ENOPROTOOPT; return -1;
  }
  if (name == SO_ERROR) s->error = 0;
  memcpy(v, &i, sizeof i);
  *len = sizeof i;
  return 0;
}

int getpeername(int fd, struct sockaddr * a, socklen_t * len)
{
  struct msock * s = sock_of(fd);
  if (s == NULL) return -1;
  if (s->local) {
    if (s->local->in < 0 || s->local->bound) { errno = ENOTCONN; return -1; }
    put_un(a, len, s->local->peer);
    return 0;
  }
  if (!s->has_peer || (s->type == SOCK_STREAM && s->id < 0)) {
    errno = ENOTCONN;
    return -1;
  }
  put_sin(a, len, &s->peer);
  return 0;
}

/* our address (netd's configuration), and the port bound if any */
int getsockname(int fd, struct sockaddr * a, socklen_t * len)
{
  struct msock * s = sock_of(fd);
  struct sockaddr_in sin;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  char mac[64], addr[64];
  if (s == NULL) return -1;
  if (s->local) { put_un(a, len, s->local->path); return 0; }
  make_sin("0.0.0.0", s->port, &sin);
  sin.sin_addr = s->at;
  /* (a datagram socket connected to this machine is at its own end of it) */
  if (s->type == SOCK_DGRAM && s->has_peer && !s->at.s_addr && ntohl(s->peer.sin_addr.s_addr) >> 24 == 127)
    sin.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  /* (netd chose the port of a connection, and of a datagram socket bound to
     port 0; one older than 2026-12-30 does not know the request: 0) */
  if (s->id >= 0 && !s->listening && (s->type == SOCK_STREAM || !s->port)) {
    int port;
    net_start(&w, N_LOCAL);
    wire_put_int(&w, s->id);
    if (net_call(&w, &r, &msg) == 0) {
      wire_get_cstring(&r, addr, sizeof addr);
      port = (int)wire_get_int(&r);
      if (!r.error && s->type == SOCK_STREAM) {
        make_sin(addr, port, &sin);
        mynos_freeMsg(&msg);
        put_sin(a, len, &sin);
        return 0;
      }
      if (!r.error) { s->port = port; sin.sin_port = htons((uint16_t)port); }
      mynos_freeMsg(&msg);
    }
  }
  if (s->id >= 0 && !s->listening && s->type == SOCK_STREAM && !s->at.s_addr) {
    net_start(&w, N_CONFIG);
    if (net_call(&w, &r, &msg) == 0) {
      wire_get_cstring(&r, mac, sizeof mac);
      wire_get_cstring(&r, addr, sizeof addr);
      if (!r.error) make_sin(addr, s->port, &sin);
      mynos_freeMsg(&msg);
    }
  }
  put_sin(a, len, &sin);
  return 0;
}

/* ---- names ---- */

/* a host's IPv4 address: dotted, "localhost", or a name netd resolves
   (DNS); 0, or an EAI_ code */
static int lookup(const char * host, int numeric_only, struct in_addr * out)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  char dotted[64];
  if (inet_pton(AF_INET, host, out) == 1) return 0;
  if (numeric_only) return EAI_NONAME;
  if (!strcmp(host, "localhost")) {
    out->s_addr = htonl(INADDR_LOOPBACK);
    return 0;
  }
  net_start(&w, N_RESOLVE);
  wire_put_cstring(&w, host);
  if (net_call(&w, &r, &msg) < 0)
    return errno == EHOSTUNREACH ? EAI_NONAME : EAI_AGAIN;
  wire_get_cstring(&r, dotted, sizeof dotted);
  mynos_freeMsg(&msg);
  if (r.error || inet_pton(AF_INET, dotted, out) != 1) return EAI_FAIL;
  return 0;
}

/* a service's port: a number, or one of the usual names; -1 if unknown */
static int service_port(const char * service, int numeric_only)
{
  static const struct { const char * name; int port; } names[] = {
    { "ftp", 21 }, { "ssh", 22 }, { "telnet", 23 }, { "smtp", 25 },
    { "domain", 53 }, { "http", 80 }, { "pop3", 110 }, { "ntp", 123 },
    { "imap", 143 }, { "https", 443 }, { "imaps", 993 }, { "pop3s", 995 },
  };
  char * end;
  long p;
  unsigned int i;
  if (service == NULL) return 0;
  p = strtol(service, &end, 10);
  if (*service && !*end) return p >= 0 && p <= 65535 ? (int)p : -1;
  if (numeric_only) return -1;
  for (i = 0; i < sizeof names / sizeof names[0]; i++)
    if (!strcmp(service, names[i].name)) return names[i].port;
  return -1;
}

/* each result one block: the addrinfo, its address, its name */
struct ai_block {
  struct addrinfo ai;
  struct sockaddr_in sin;
  char name[];
};

int getaddrinfo(const char * node, const char * service,
                const struct addrinfo * hints, struct addrinfo ** res)
{
  int family = hints ? hints->ai_family : AF_UNSPEC;
  int socktype = hints ? hints->ai_socktype : 0;
  int flags = hints ? hints->ai_flags : 0;
  int types[2], ntypes = 0, port, err, i;
  struct in_addr addr;
  struct addrinfo * head = NULL, ** tail = &head;

  if (node == NULL && service == NULL) return EAI_NONAME;
  if (family != AF_UNSPEC && family != AF_INET) return EAI_FAMILY;
  if (socktype != 0 && socktype != SOCK_STREAM && socktype != SOCK_DGRAM)
    return EAI_SOCKTYPE;
  if ((port = service_port(service, flags & AI_NUMERICSERV)) < 0)
    return EAI_SERVICE;
  if (node == NULL)
    addr.s_addr = htonl(flags & AI_PASSIVE ? INADDR_ANY : INADDR_LOOPBACK);
  else if ((err = lookup(node, flags & AI_NUMERICHOST, &addr)) != 0)
    return err;
  if (socktype) types[ntypes++] = socktype;
  else { types[ntypes++] = SOCK_STREAM; types[ntypes++] = SOCK_DGRAM; }

  for (i = 0; i < ntypes; i++) {
    const char * cname = (flags & AI_CANONNAME) && node ? node : NULL;
    struct ai_block * b = calloc(1, sizeof *b + (cname ? strlen(cname) + 1 : 0));
    if (b == NULL) { freeaddrinfo(head); return EAI_MEMORY; }
    b->sin.sin_family = AF_INET;
    b->sin.sin_port = htons(port);
    b->sin.sin_addr = addr;
    b->ai.ai_family = AF_INET;
    b->ai.ai_socktype = types[i];
    b->ai.ai_protocol = types[i] == SOCK_STREAM ? IPPROTO_TCP : IPPROTO_UDP;
    b->ai.ai_addrlen = sizeof b->sin;
    b->ai.ai_addr = (struct sockaddr *)&b->sin;
    if (cname) { strcpy(b->name, cname); b->ai.ai_canonname = b->name; }
    *tail = &b->ai;
    tail = &b->ai.ai_next;
  }
  *res = head;
  return 0;
}

void freeaddrinfo(struct addrinfo * ai)
{
  while (ai) {
    struct addrinfo * next = ai->ai_next;
    free(ai);                             /* the block it begins */
    ai = next;
  }
}

/* the old interface: one address, in a static entry */
struct hostent * gethostbyname(const char * name)
{
  static struct hostent h;
  static struct in_addr addr;
  static char * addrs[2], * aliases[1], hname[256];
  if (lookup(name, 0, &addr) != 0) { h_errno = HOST_NOT_FOUND; return NULL; }
  strncpy(hname, name, sizeof hname - 1);
  addrs[0] = (char *)&addr;
  addrs[1] = NULL;
  aliases[0] = NULL;
  h.h_name = hname;
  h.h_aliases = aliases;
  h.h_addrtype = AF_INET;
  h.h_length = sizeof addr;
  h.h_addr_list = addrs;
  return &h;
}

/* ---- the interfaces (mynos-7wqy.16) ----
   netd's (net/1's interfaces: lo, eth0, wg0 when up) as Linux's ioctls on
   any socket, for ifconfig and its kind: the list (SIOCGIFCONF), each
   one's flags, addresses, MAC, MTU. Setting them is netd's: refused,
   EPERM (and routes too) */

struct iface {
  char name[IFNAMSIZ];
  int up, loopback, p2p;
  unsigned char mac[6];
  struct in_addr addr, mask;
  int mtu;
};

#define IFACES_MAX 8

/* netd's interfaces in out[]: how many, or -1 (errno) */
static int ifaces(struct iface * out, int max)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int n, i, k = 0, bad;
  net_start(&w, N_INTERFACES);
  if (net_call(&w, &r, &msg) < 0) return -1;
  n = wire_get_int(&r);
  for (i = 0; i < n && !r.error; i++) {
    struct iface f;
    char card[32], s[32];
    unsigned int m[6];
    memset(&f, 0, sizeof f);
    wire_get_cstring(&r, f.name, sizeof f.name);
    wire_get_cstring(&r, card, sizeof card);
    f.up = wire_get_bool(&r);
    f.loopback = !strcmp(card, "loopback");
    f.p2p = !strcmp(card, "wireguard");
    wire_get_cstring(&r, s, sizeof s);
    if (sscanf(s, "%x:%x:%x:%x:%x:%x", &m[0], &m[1], &m[2], &m[3], &m[4], &m[5]) == 6) {
      int j;
      for (j = 0; j < 6; j++) f.mac[j] = (unsigned char)m[j];
    }
    wire_get_cstring(&r, s, sizeof s); inet_aton(s, &f.addr);
    wire_get_cstring(&r, s, sizeof s); inet_aton(s, &f.mask);
    wire_get_cstring(&r, s, sizeof s);                 /* (the gateway: route's, /proc/net/route) */
    f.mtu = wire_get_int(&r);
    wire_get_float(&r); wire_get_float(&r); wire_get_float(&r); wire_get_float(&r);
    if (k < max) out[k++] = f;
  }
  bad = r.error;
  mynos_freeMsg(&msg);
  if (bad) { errno = EIO; return -1; }
  return k;
}

static void put_inet(struct sockaddr * sa, struct in_addr a)
{
  struct sockaddr_in * in = (struct sockaddr_in *)sa;
  memset(in, 0, sizeof *in);
  in->sin_family = AF_INET;
  in->sin_addr = a;
}

/* req on any socket: 0, or -1 (errno); 1: not an interface request */
static int s_ifreq(unsigned long req, void * arg)
{
  struct iface f[IFACES_MAX];
  struct ifreq * ifr = arg;
  int n, i;
  switch (req) {
  case SIOCSIFFLAGS: case SIOCSIFADDR: case SIOCSIFDSTADDR: case SIOCSIFBRDADDR:
  case SIOCSIFNETMASK: case SIOCSIFMETRIC: case SIOCSIFMTU: case SIOCSIFHWADDR:
  case SIOCSIFTXQLEN: case SIOCSIFMAP: case SIOCSIFNAME: case SIOCADDRT: case SIOCDELRT:
  case SIOCDIFADDR:
    errno = EPERM;                         /* (the network's settings are netd's) */
    return -1;
  case SIOCGIFCONF: case SIOCGIFNAME: case SIOCGIFFLAGS: case SIOCGIFADDR: case SIOCGIFDSTADDR:
  case SIOCGIFBRDADDR: case SIOCGIFNETMASK: case SIOCGIFMETRIC: case SIOCGIFMTU:
  case SIOCGIFHWADDR: case SIOCGIFINDEX: case SIOCGIFTXQLEN: case SIOCGIFMAP:
    break;
  default:
    return 1;
  }
  if (!arg) { errno = EFAULT; return -1; }
  if ((n = ifaces(f, IFACES_MAX)) < 0) return -1;
  if (req == SIOCGIFCONF) {
    struct ifconf * ifc = arg;
    int room = ifc->ifc_len / (int)sizeof(struct ifreq), k = 0;
    if (ifc->ifc_req == NULL) { ifc->ifc_len = n * (int)sizeof(struct ifreq); return 0; }
    for (i = 0; i < n && k < room; i++) {
      memset(&ifc->ifc_req[k], 0, sizeof ifc->ifc_req[k]);
      snprintf(ifc->ifc_req[k].ifr_name, IFNAMSIZ, "%s", f[i].name);
      put_inet(&ifc->ifc_req[k].ifr_addr, f[i].addr);
      k++;
    }
    ifc->ifc_len = k * (int)sizeof(struct ifreq);
    return 0;
  }
  if (req == SIOCGIFNAME) {
    if (ifr->ifr_ifindex < 1 || ifr->ifr_ifindex > n) { errno = ENODEV; return -1; }
    snprintf(ifr->ifr_name, IFNAMSIZ, "%s", f[ifr->ifr_ifindex - 1].name);
    return 0;
  }
  for (i = 0; i < n && strncmp(f[i].name, ifr->ifr_name, IFNAMSIZ); i++) ;
  if (i == n) { errno = ENODEV; return -1; }
  switch (req) {
  case SIOCGIFFLAGS:
    ifr->ifr_flags = (f[i].up ? IFF_UP | IFF_RUNNING : 0) |
      (f[i].loopback ? IFF_LOOPBACK : f[i].p2p ? IFF_POINTOPOINT | IFF_NOARP : IFF_BROADCAST | IFF_MULTICAST);
    return 0;
  case SIOCGIFADDR: put_inet(&ifr->ifr_addr, f[i].addr); return 0;
  case SIOCGIFNETMASK: put_inet(&ifr->ifr_netmask, f[i].mask); return 0;
  case SIOCGIFBRDADDR: {
    struct in_addr b;
    if (f[i].loopback || f[i].p2p) { errno = EADDRNOTAVAIL; return -1; }
    b.s_addr = f[i].addr.s_addr | ~f[i].mask.s_addr;
    put_inet(&ifr->ifr_broadaddr, b);
    return 0;
  }
  case SIOCGIFDSTADDR: errno = EADDRNOTAVAIL; return -1;   /* (wg0's peers are many) */
  case SIOCGIFMETRIC: ifr->ifr_metric = 0; return 0;
  case SIOCGIFMTU: ifr->ifr_mtu = f[i].mtu; return 0;
  case SIOCGIFHWADDR:
    memset(&ifr->ifr_hwaddr, 0, sizeof ifr->ifr_hwaddr);
    ifr->ifr_hwaddr.sa_family = f[i].loopback ? ARPHRD_LOOPBACK : f[i].p2p ? ARPHRD_NONE : ARPHRD_ETHER;
    memcpy(ifr->ifr_hwaddr.sa_data, f[i].mac, 6);
    return 0;
  case SIOCGIFINDEX: ifr->ifr_ifindex = i + 1; return 0;
  case SIOCGIFTXQLEN: ifr->ifr_qlen = 1000; return 0;
  case SIOCGIFMAP: memset(&ifr->ifr_map, 0, sizeof ifr->ifr_map); return 0;
  }
  return 1;
}

/* The same list for if_nameindex, if_nametoindex, if_indextoname and
   getifaddrs, the index SIOCGIFINDEX's (its place, from 1). musl's ask
   Linux's netlink, which nobody answers here: if_nameindex said NULL, and
   Wine's nsiproxy.so, which takes it for a list, read through it inside
   a system call (mynos-m3mx.22). No netd (no network card): no
   interfaces, an empty list, not an error */
static int known_ifaces(struct iface * out, int max)
{
  int n = ifaces(out, max);
  if (n < 0 && errno == ENETDOWN) return 0;
  return n;
}

struct if_nameindex * if_nameindex(void)
{
  struct iface f[IFACES_MAX];
  struct if_nameindex * l;
  char * names;
  int n = known_ifaces(f, IFACES_MAX), i;
  if (n < 0) return NULL;
  /* (one block: the entries, the end's, then the names) */
  l = malloc((n + 1) * sizeof *l + n * IFNAMSIZ);
  if (!l) { errno = ENOBUFS; return NULL; }
  names = (char *)(l + n + 1);
  for (i = 0; i < n; i++) {
    l[i].if_index = i + 1;
    l[i].if_name = names + i * IFNAMSIZ;
    snprintf(l[i].if_name, IFNAMSIZ, "%s", f[i].name);
  }
  l[n].if_index = 0;
  l[n].if_name = NULL;
  return l;
}

void if_freenameindex(struct if_nameindex * l) { free(l); }

unsigned int if_nametoindex(const char * name)
{
  struct iface f[IFACES_MAX];
  int n = known_ifaces(f, IFACES_MAX), i;
  for (i = 0; i < n; i++)
    if (!strncmp(f[i].name, name, IFNAMSIZ)) return i + 1;
  if (n >= 0) errno = ENODEV;
  return 0;
}

char * if_indextoname(unsigned int index, char * name)
{
  struct iface f[IFACES_MAX];
  int n = known_ifaces(f, IFACES_MAX);
  if (n < 0) return NULL;
  if (index < 1 || index > (unsigned int)n) { errno = ENXIO; return NULL; }
  snprintf(name, IFNAMSIZ, "%s", f[index - 1].name);
  return name;
}

/* getifaddrs as Linux's: each interface's AF_PACKET entry (its hardware
   address), then an AF_INET one for each with an address; one block,
   freeifaddrs's to free */
struct ifaddrs_mynos {
  struct ifaddrs ifa;
  union { struct sockaddr_ll ll; struct sockaddr_in in; } addr;
  struct sockaddr_in mask, broad;
  char name[IFNAMSIZ];
};

int getifaddrs(struct ifaddrs ** out)
{
  struct iface f[IFACES_MAX];
  struct ifaddrs_mynos * e;
  int n = known_ifaces(f, IFACES_MAX), i, k = 0;
  if (n < 0) return -1;
  *out = NULL;
  if (n == 0) return 0;
  if (!(e = calloc(2 * n, sizeof *e))) { errno = ENOMEM; return -1; }
  for (i = 0; i < 2 * n; i++) {
    const struct iface * x = &f[i % n];
    unsigned int flags = (x->up ? IFF_UP | IFF_RUNNING : 0) |
      (x->loopback ? IFF_LOOPBACK : x->p2p ? IFF_POINTOPOINT | IFF_NOARP : IFF_BROADCAST | IFF_MULTICAST);
    struct ifaddrs_mynos * m = &e[k];
    if (i >= n && x->addr.s_addr == 0) continue;     /* (no address: no AF_INET entry) */
    snprintf(m->name, IFNAMSIZ, "%s", x->name);
    m->ifa.ifa_name = m->name;
    m->ifa.ifa_flags = flags;
    m->ifa.ifa_addr = (struct sockaddr *)&m->addr;
    if (i < n) {
      m->addr.ll.sll_family = AF_PACKET;
      m->addr.ll.sll_ifindex = i + 1;
      m->addr.ll.sll_hatype = x->loopback ? ARPHRD_LOOPBACK : x->p2p ? ARPHRD_NONE : ARPHRD_ETHER;
      m->addr.ll.sll_halen = x->p2p ? 0 : 6;
      memcpy(m->addr.ll.sll_addr, x->mac, 6);
    } else {
      put_inet((struct sockaddr *)&m->addr.in, x->addr);
      put_inet((struct sockaddr *)&m->mask, x->mask);
      m->ifa.ifa_netmask = (struct sockaddr *)&m->mask;
      if (!x->loopback && !x->p2p) {
        struct in_addr b;
        b.s_addr = x->addr.s_addr | ~x->mask.s_addr;
        put_inet((struct sockaddr *)&m->broad, b);
        m->ifa.ifa_broadaddr = (struct sockaddr *)&m->broad;
      }
    }
    if (k > 0) e[k - 1].ifa.ifa_next = &m->ifa;
    k++;
  }
  *out = &e[0].ifa;
  return 0;
}

void freeifaddrs(struct ifaddrs * l) { free(l); }
