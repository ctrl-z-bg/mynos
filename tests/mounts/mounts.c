/* The mount tables and namespaces (mynos-ewyy.1, doc/decisions/
   filesystem.md): mountd, libmynos's table, the registry's names per
   namespace. Run as a boot module beside the registry, memrofs and
   mountd, with a RAM disk that holds itself and etc/fstab:

     mounts                     the checks (the parent)
     mounts ns PORT             a child: a namespace of its own, a mount and
                                a name in it, a grandchild that inherits
                                them; then it tells PORT and waits
     mounts inherit             the grandchild: sees its parent's
     mounts confine PORT        a child confined by profile t (mynos-ewyy.4):
                                its checks, then it tells PORT and waits
*/
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_mount.h>

static int failed;

static void check(const char * what, int ok)
{
  printf("mounts: %-58s %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) failed = 1;
}

/* a request of mount/1: 0, or -1 (Error, or no mountd); a value in *v */
static int mreq(int kind, const char * a, const char * b, int ro, long long * v)
{
  int port = mynos_registryLookUp(MOUNT_SERVICE), c, ret = -1;
  mynos_msg_t * msg;
  wire_writer w;
  wire_reader r;
  if (port < 0 || (c = mynos_connectToPort(port)) < 0) return -1;
  wire_writer_init(&w);
  wire_put_cstring(&w, MOUNT_PROTOCOL);
  wire_put_int(&w, kind);
  if (kind == MOUNT_MOUNT || kind == MOUNT_BIND) {
    wire_put_cstring(&w, a);
    wire_put_cstring(&w, b);
    wire_put_bool(&w, ro);
  } else if (kind == MOUNT_UMOUNT) wire_put_cstring(&w, a);
  if (mynos_send(c, w.buf, w.len, 0) >= 0 && mynos_recv(c, &msg, 0, 0) >= 0) {
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0) {
      ret = 0;
      if (v) *v = wire_get_int(&r);
    }
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  mynos_freeChannel(c);
  return ret;
}

static int can_open(const char * path)
{
  int fd = open(path, O_RDONLY);
  if (fd < 0) return 0;
  close(fd);
  return 1;
}

static int listed(const char * dir, const char * name)
{
  DIR * d = opendir(dir);
  struct dirent * e;
  int yes = 0;
  if (!d) return 0;
  while ((e = readdir(d)) != NULL) if (!strcmp(e->d_name, name)) yes = 1;
  closedir(d);
  return yes;
}

/* confine: (profile, [(name, value)]) -> the namespace's number */
static long long confine(const char * profile, const char * var, const char * value)
{
  int port = mynos_registryLookUp(MOUNT_SERVICE), c;
  long long v = -1;
  mynos_msg_t * msg;
  wire_writer w;
  wire_reader r;
  if (port < 0 || (c = mynos_connectToPort(port)) < 0) return -1;
  wire_writer_init(&w);
  wire_put_cstring(&w, MOUNT_PROTOCOL);
  wire_put_int(&w, MOUNT_CONFINE);
  wire_put_cstring(&w, profile);
  wire_put_int(&w, 1);
  wire_put_cstring(&w, var);
  wire_put_cstring(&w, value);
  if (mynos_send(c, w.buf, w.len, 0) >= 0 && mynos_recv(c, &msg, 0, 0) >= 0) {
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0) v = wire_get_int(&r);
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  mynos_freeChannel(c);
  return v;
}

/* the confined child: a bit for each check that failed */
static int child_confined(int port, int unnamed)
{
  int bad = 0, c;
  mynos_msg_t * msg;
  if (confine("t", "PROJECT", "/") <= 0) bad |= 1;
  if (!can_open("/mounts")) bad |= 2;                       /* / read-only, there */
  if (can_open("/etc/fstab")) bad |= 4;                     /* hidden */
  if (!can_open("/p/mounts")) bad |= 8;                     /* $PROJECT at /p */
  if (mreq(MOUNT_UMOUNT, "/etc/fstab", NULL, 0, NULL) == 0 || can_open("/etc/fstab")) bad |= 16;
  if (mreq(MOUNT_MOUNT, "/x", "memrofs", 1, NULL) == 0) bad |= 32;  /* asked: no approvalsd */
  /* a service the profile names; and a port of the same kind, by its number,
     that it does not (mynos-belk) */
  if (mynos_registryLookUp("mounts-parent") != port) bad |= 256;
  if (mynos_connectToPort(unnamed) >= 0 || mynos_registryLookUp("mounts-other") >= 0) bad |= 512;
  if ((c = mynos_connectToPort(port)) < 0) return 64 | bad;
  mynos_send(c, &bad, sizeof bad, 0);
  if (mynos_recv(c, &msg, 0, 0) >= 0) mynos_freeMsg(&msg);
  mynos_freeChannel(c);
  return bad ? 1 : 0;
}

/* a service of another process: its port said to back, then it waits */
static int other(int back)
{
  int port = mynos_registryRegister("mounts-other"), c = mynos_connectToPort(back);
  if (c < 0) return 1;
  mynos_send(c, &port, sizeof port, 0);
  mynos_freeChannel(c);
  while ((c = mynos_listenPort(port)) >= 0) mynos_freeChannel(c);
  return 0;
}

/* view: (pid, service) -> confined, the count of folders, one hidden */
static int view_of(int pid, const char * service, int * folders, int * hidden)
{
  int port = mynos_registryLookUp(MOUNT_SERVICE), c, confined = -1;
  mynos_msg_t * msg;
  wire_writer w;
  wire_reader r;
  *folders = *hidden = 0;
  if (port < 0 || (c = mynos_connectToPort(port)) < 0) return -1;
  wire_writer_init(&w);
  wire_put_cstring(&w, MOUNT_PROTOCOL);
  wire_put_int(&w, MOUNT_VIEW);
  wire_put_int(&w, pid);
  wire_put_cstring(&w, service);
  if (mynos_send(c, w.buf, w.len, 0) >= 0 && mynos_recv(c, &msg, 0, 0) >= 0) {
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0) {
      long long n, i;
      char root[MOUNT_PATHMAX];
      confined = wire_get_bool(&r);
      n = wire_get_int(&r);
      for (i = 0; i < n && !r.error; i++) {
        wire_get_cstring(&r, root, sizeof root);
        wire_get_bool(&r);
        *hidden += wire_get_bool(&r);
        (*folders)++;
      }
    }
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  mynos_freeChannel(c);
  return confined;
}

/* the grandchild: its parent's namespace, mount and name */
static int inherit(void)
{
  int ok = mynos_namespace(MYNOS_NS_OF, 0, 0) > 0 && can_open("/x/mounts") &&
           mynos_registryLookUp("mounts-ns") >= 0;
  return ok ? 0 : 1;
}

/* the child: 0 if all its checks passed (the parent checks the rest while
   it waits) */
static int child_ns(int port)
{
  long long id = -1;
  char * args[] = { "mounts", "inherit", NULL };
  int pid, status = -1, c, bad = 0, name_port;
  mynos_msg_t * msg;
  if (mreq(MOUNT_UNSHARE, NULL, NULL, 0, &id) < 0 || id <= 0) bad |= 1;
  if (mynos_namespace(MYNOS_NS_OF, 0, 0) != id) bad |= 2;
  if (mreq(MOUNT_MOUNT, "/x", "memrofs", 1, NULL) < 0 || !can_open("/x/mounts")) bad |= 4;
  if ((name_port = mynos_registryRegister("mounts-ns")) < 0) bad |= 8;
  pid = mynos_spawn("mounts", args, NULL);
  if (pid < 0 || waitpid(pid, &status, 0) != pid || !WIFEXITED(status) || WEXITSTATUS(status))
    bad |= 16;
  /* the parent checks it from outside, then answers */
  if ((c = mynos_connectToPort(port)) < 0) return 32 | bad;
  mynos_send(c, &bad, sizeof bad, 0);
  if (mynos_recv(c, &msg, 0, 0) >= 0) mynos_freeMsg(&msg);
  mynos_freeChannel(c);
  (void)name_port;
  return bad;
}

int main(int argc, char ** argv)
{
  struct stat st;
  long long gen0;
  int fd;

  if (argc > 1 && !strcmp(argv[1], "inherit")) return inherit();
  if (argc > 2 && !strcmp(argv[1], "ns")) return child_ns(atoi(argv[2]));
  if (argc > 3 && !strcmp(argv[1], "confine")) return child_confined(atoi(argv[2]), atoi(argv[3]));
  if (argc > 2 && !strcmp(argv[1], "other")) return other(atoi(argv[2]));

  /* mountd up: the boot's order is not ours to know */
  for (fd = 0; fd < 300 && mynos_registryLookUp(MOUNT_SERVICE) < 0; fd++) mynos_sleep(10000);

  check("/etc/fstab: a file in a folder of the RAM disk", can_open("/etc/fstab"));
  check("/ lists etc as a folder", listed("/", "etc") && stat("/etc", &st) == 0 && S_ISDIR(st.st_mode));
  check("our namespace: the system's, 0", mynos_namespace(MYNOS_NS_OF, 0, 0) == 0);

  /* a mount and an unmount while running */
  gen0 = mynos_namespace(MYNOS_NS_GENERATION, 0, 0);
  check("mount memrofs at /m, read-only", mreq(MOUNT_MOUNT, "/m", "memrofs", 1, NULL) == 0);
  check("the generation moved on", mynos_namespace(MYNOS_NS_GENERATION, 0, 0) != gen0);
  check("/m/mounts opens", can_open("/m/mounts"));
  check("/ lists m, a folder", listed("/", "m") && stat("/m", &st) == 0 && S_ISDIR(st.st_mode));
  errno = 0;
  fd = open("/m/new", O_WRONLY | O_CREAT, 0644);
  check("a write there: EROFS", fd < 0 && errno == EROFS);
  check("umount /m", mreq(MOUNT_UMOUNT, "/m", NULL, 0, NULL) == 0);
  check("/m/mounts no longer opens", !can_open("/m/mounts") && !listed("/", "m"));
  check("umount /m again: not mounted", mreq(MOUNT_UMOUNT, "/m", NULL, 0, NULL) < 0);

  /* a bind: a folder of a service at another path, a folder deeper */
  check("bind /etc /a/b/conf", mreq(MOUNT_BIND, "/etc", "/a/b/conf", 0, NULL) == 0);
  check("/a/b/conf/fstab is /etc/fstab", can_open("/a/b/conf/fstab"));
  check("/a: a folder by its mount point, listed in /",
        stat("/a", &st) == 0 && S_ISDIR(st.st_mode) && listed("/", "a") && listed("/a", "b"));
  mreq(MOUNT_UMOUNT, "/a/b/conf", NULL, 0, NULL);

  /* a child in a namespace of its own; a grandchild inherits it */
  {
    int port = mynos_allocPort(), c, pid, status = -1, bad = -1, child_ns_id;
    char p[16];
    char * args[] = { "mounts", "ns", p, NULL };
    mynos_msg_t * msg;
    snprintf(p, sizeof p, "%d", port);
    pid = mynos_spawn("mounts", args, NULL);
    c = pid >= 0 ? mynos_listenPort(port) : -1;
    if (c >= 0 && mynos_recv(c, &msg, 0, 10000) >= 0) {
      memcpy(&bad, msg->start, sizeof bad);
      mynos_freeMsg(&msg);
    }
    child_ns_id = mynos_namespace(MYNOS_NS_OF, pid, 0);
    check("a child unshares, mounts /x, registers mounts-ns", c >= 0 && (bad & ~16) == 0);
    check("its child inherits them (spawn)", c >= 0 && !(bad & 16));
    check("the child's namespace is not ours", child_ns_id > 0 && mynos_namespace(MYNOS_NS_OF, 0, 0) == 0);
    check("its mount is not seen here", !can_open("/x/mounts") && !listed("/", "x"));
    check("its name is not seen here", mynos_registryLookUp("mounts-ns") < 0);
    if (c >= 0) { mynos_send(c, "x", 1, 0); mynos_freeChannel(c); }
    check("the child ended well",
          pid >= 0 && waitpid(pid, &status, 0) == pid && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    mynos_freePort(port);
  }

  /* a child confined by a profile (mynos-ewyy.4) */
  {
    int port = mynos_registryRegister("mounts-parent"), c, pid, status = -1, bad = -1, folders, hidden;
    int back = mynos_allocPort(), unnamed = -1, opid;
    char p[16], u[16];
    char * args[] = { "mounts", "confine", p, u, NULL }, * oargs[] = { "mounts", "other", u, NULL };
    mynos_msg_t * msg;
    /* another process's service, outside: it says its port and waits */
    snprintf(u, sizeof u, "%d", back);
    opid = mynos_spawn("mounts", oargs, NULL);
    if ((c = mynos_listenPort(back)) >= 0) {
      if (mynos_recv(c, &msg, 0, 10000) >= 0) { memcpy(&unnamed, msg->start, sizeof unnamed); mynos_freeMsg(&msg); }
      mynos_freeChannel(c);
    }
    check("another service, outside", opid >= 0 && unnamed >= 0 && mynos_registryLookUp("mounts-other") == unnamed);
    snprintf(p, sizeof p, "%d", port);
    snprintf(u, sizeof u, "%d", unnamed);
    pid = mynos_spawn("mounts", args, NULL);
    c = pid >= 0 ? mynos_listenPort(port) : -1;
    if (c >= 0 && mynos_recv(c, &msg, 0, 10000) >= 0) {
      memcpy(&bad, msg->start, sizeof bad);
      mynos_freeMsg(&msg);
    }
    check("confined (profile t): / read-only there, $PROJECT at /p", c >= 0 && !(bad & (1 | 2 | 8)));
    check("its /etc/fstab hidden, and kept hidden (no umount)", c >= 0 && !(bad & (4 | 16)));
    check("a mount there asked of a person: none, refused", c >= 0 && !(bad & 32));
    check("a service its profile names", c >= 0 && !(bad & 256));
    check("one it does not: not by its name, nor its port", c >= 0 && !(bad & 512));
    if (opid >= 0) mynos_kill(opid);
    check("view: confined, memrofs's folders, one hidden",
          view_of(pid, "memrofs", &folders, &hidden) == 1 && folders >= 3 && hidden == 1);
    check("view: this namespace, not confined", view_of(getpid(), "memrofs", &folders, &hidden) == 0);
    if (c >= 0) { mynos_send(c, "x", 1, 0); mynos_freeChannel(c); }
    check("the confined child ended well",
          pid >= 0 && waitpid(pid, &status, 0) == pid && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    check("view: of a process that ended: nothing is its", view_of(pid, "memrofs", &folders, &hidden) == 1 && folders == 0);
    mynos_freePort(port);
  }

  printf(failed ? "mounts: SOME CHECKS FAILED\n" : "mounts: all checks passed\n");
  return failed;
}
