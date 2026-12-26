/* Dates, permissions, links (doc/decisions/ext2.md, 3; mynos-8byl.3), in the
   directory given: links DIR [OTHER]; links -fat DIR: what FAT has of them. OTHER: a directory of another service,
   that links of DIR lead to. "links: ... ok" or FAIL for each check; exits 0
   if all passed. */
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <time.h>
#include <utime.h>
#include <sys/stat.h>
#include <sys/time.h>

static int failures;
static const char * dir, * other;

static void check(const char * what, int ok)
{
  int e = errno;
  printf("links: %s: %s", what, ok ? "ok\n" : "FAIL");
  if (!ok) { printf(" (errno %d, %s)\n", e, strerror(e)); failures++; }
  fflush(stdout);
}

/* four paths at a time */
static const char * F(const char * name)
{
  static char b[4][1200];
  static int i;
  i = (i + 1) & 3;
  snprintf(b[i], sizeof b[i], "%s/%s", dir, name);
  return b[i];
}

static int put(const char * path, const char * text)
{
  int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644), n;
  if (fd < 0) return -1;
  n = write(fd, text, strlen(text));
  return close(fd) == 0 && n == (int)strlen(text) ? 0 : -1;
}

static int holds(const char * path, const char * text)
{
  char b[256];
  int fd = open(path, O_RDONLY), n;
  if (fd < 0) return 0;
  n = read(fd, b, sizeof b);
  close(fd);
  return n == (int)strlen(text) && !memcmp(b, text, n);
}

static int says(const char * path, const char * text)
{
  char b[1200];
  int n = readlink(path, b, sizeof b);
  return n == (int)strlen(text) && !memcmp(b, text, n);
}

static int fails(int r, int with) { return r < 0 && errno == with; }

static int is(const char * path, int kind)       /* S_IFxxx, of the name itself */
{
  struct stat st;
  return lstat(path, &st) == 0 && (int)(st.st_mode & S_IFMT) == kind;
}

static void dates(void)
{
  struct stat st, st2;
  struct timespec t[2] = { { 1000000000, 0 }, { 0, UTIME_OMIT } };
  struct utimbuf u = { 1100000000, 1200000000 };
  time_t now = time(NULL);
  int fd;

  check("a file written", put(F("f"), "words\n") == 0);
  check("its date is now", stat(F("f"), &st) == 0 && st.st_mtime >= now - 3 && st.st_mtime <= time(NULL) + 3);
  check("its size, one name", st.st_size == 6 && st.st_nlink == 1 && S_ISREG(st.st_mode));
  check("utime", utime(F("f"), &u) == 0 && stat(F("f"), &st) == 0 && st.st_mtime == 1200000000 && st.st_atime == 1100000000);
  check("utimensat, one date left as it is", utimensat(AT_FDCWD, F("f"), t, 0) == 0 && stat(F("f"), &st) == 0 &&
        st.st_atime == 1000000000 && st.st_mtime == 1200000000);
  fd = open(F("f"), O_RDWR);
  check("fstat says what stat says", fd >= 0 && fstat(fd, &st2) == 0 && st2.st_mtime == st.st_mtime && st2.st_ino == st.st_ino &&
        st2.st_dev == st.st_dev && st2.st_mode == st.st_mode && st2.st_size == st.st_size);
  check("written again, the date moves", write(fd, "W", 1) == 1 && fstat(fd, &st2) == 0 && st2.st_mtime >= now - 3);
  t[0].tv_sec = 900000000; t[1].tv_nsec = 0; t[1].tv_sec = 950000000;
  check("futimens after a write, kept at the close", futimens(fd, t) == 0 && close(fd) == 0 && stat(F("f"), &st) == 0 &&
        st.st_mtime == 950000000);
  check("utimensat, now", utimensat(AT_FDCWD, F("f"), NULL, 0) == 0 && stat(F("f"), &st) == 0 && st.st_mtime >= now - 3);
  check("of a file that is not there", fails(utime(F("none"), &u), ENOENT));
}

static void modes(void)
{
  struct stat st;
  int fd;

  check("a new file's permissions", stat(F("f"), &st) == 0 && (st.st_mode & 07777) == 0644);
  check("chmod", chmod(F("f"), 0755) == 0 && stat(F("f"), &st) == 0 && st.st_mode == (S_IFREG | 0755));
  fd = open(F("f"), O_RDONLY);
  check("fchmod", fd >= 0 && fchmod(fd, 0600) == 0 && fstat(fd, &st) == 0 && st.st_mode == (S_IFREG | 0600));
  close(fd);
  check("chown", chown(F("f"), 1000, 70000) == 0 && stat(F("f"), &st) == 0 && st.st_uid == 1000 && st.st_gid == 70000);
  check("chown of the group only", chown(F("f"), -1, 5) == 0 && stat(F("f"), &st) == 0 && st.st_uid == 1000 && st.st_gid == 5);
  check("they stop nobody", chmod(F("f"), 0) == 0 && put(F("f"), "still\n") == 0 && holds(F("f"), "still\n") && access(F("f"), R_OK | W_OK) == 0);
  fd = open(F("x"), O_WRONLY | O_CREAT, 0777);
  check("open's mode, less umask's", fd >= 0 && close(fd) == 0 && stat(F("x"), &st) == 0 && (st.st_mode & 07777) == 0755);
  fd = open(F("x"), O_WRONLY | O_CREAT, 0600);
  check("not of a file that was there", fd >= 0 && close(fd) == 0 && stat(F("x"), &st) == 0 && (st.st_mode & 07777) == 0755);
  fd = open(F("x"), O_WRONLY | O_CREAT | O_EXCL, 0600);
  check("O_EXCL with a mode", fails(fd, EEXIST));
  check("umask", umask(077) == 022 && (fd = open(F("y"), O_WRONLY | O_CREAT, 0666)) >= 0 && close(fd) == 0 &&
        stat(F("y"), &st) == 0 && (st.st_mode & 07777) == 0600 && umask(022) == 077);
  check("mkdir's mode", mkdir(F("private"), 0700) == 0 && stat(F("private"), &st) == 0 && st.st_mode == (S_IFDIR | 0700));
  check("a directory's names", mkdir(F("d"), 0777) == 0 && mkdir(F("d/e"), 0755) == 0 && stat(F("d"), &st) == 0 &&
        st.st_mode == (S_IFDIR | 0755) && st.st_nlink == 3);
}

static void names(void)
{
  struct stat a, b;

  check("link", put(F("one"), "same\n") == 0 && link(F("one"), F("d/two")) == 0 && holds(F("d/two"), "same\n"));
  check("one file, two names", stat(F("one"), &a) == 0 && stat(F("d/two"), &b) == 0 && a.st_ino == b.st_ino && a.st_dev == b.st_dev &&
        a.st_nlink == 2 && b.st_nlink == 2);
  check("written by one, read by the other", put(F("d/two"), "other\n") == 0 && holds(F("one"), "other\n"));
  check("link on a name that is there", fails(link(F("one"), F("f")), EEXIST));
  check("link of a directory", fails(link(F("d"), F("d2")), EPERM));
  check("link of nothing", fails(link(F("none"), F("d2")), ENOENT));
  check("rename of a name onto the other: both stay", rename(F("one"), F("d/two")) == 0 && is(F("one"), S_IFREG) && is(F("d/two"), S_IFREG));
  check("one name removed, the file stays", unlink(F("one")) == 0 && holds(F("d/two"), "other\n") && stat(F("d/two"), &b) == 0 && b.st_nlink == 1);
}

static void symbolic(void)
{
  struct stat a, b;
  char text[1300], big[300];
  struct dirent * e;
  DIR * d;
  int fd, n, i;

  check("symlink, readlink", symlink("d/two", F("s")) == 0 && says(F("s"), "d/two"));
  check("lstat: the link; stat: the file", lstat(F("s"), &a) == 0 && S_ISLNK(a.st_mode) && a.st_size == 5 &&
        stat(F("s"), &a) == 0 && S_ISREG(a.st_mode) && stat(F("d/two"), &b) == 0 && a.st_ino == b.st_ino);
  check("read through it", holds(F("s"), "other\n"));
  check("written through it", put(F("s"), "through\n") == 0 && holds(F("d/two"), "through\n") && is(F("s"), S_IFLNK));
  check("symlink on a name that is there", fails(symlink("x", F("s")), EEXIST));
  check("readlink of a file", fails(readlink(F("f"), text, 10), EINVAL));
  check("readlink of nothing", fails(readlink(F("none"), text, 10), ENOENT));
  check("readlink, a short buffer", readlink(F("s"), text, 3) == 3 && !memcmp(text, "d/t", 3));
  check("one in a folder, relative to it", symlink("../f", F("d/up")) == 0 && holds(F("d/up"), "still\n"));
  check("one to a folder, on the way", symlink("d", F("to-d")) == 0 && holds(F("to-d/two"), "through\n") && holds(F("to-d/up"), "still\n"));
  check("a file made through it", put(F("to-d/new"), "n\n") == 0 && is(F("d/new"), S_IFREG));
  check("a folder made and removed through it", mkdir(F("to-d/g"), 0755) == 0 && is(F("d/g"), S_IFDIR) && rmdir(F("to-d/g")) == 0 && fails(access(F("d/g"), F_OK), ENOENT));
  check("rename through it", rename(F("to-d/new"), F("to-d/newer")) == 0 && is(F("d/newer"), S_IFREG) && rename(F("to-d/newer"), F("here")) == 0 && is(F("here"), S_IFREG));
  check("link through it", link(F("to-d/two"), F("to-d/three")) == 0 && is(F("d/three"), S_IFREG) && unlink(F("to-d/three")) == 0);
  for (n = i = 0, d = opendir(F("to-d")); d && (e = readdir(d)) != NULL; n++)
    if (!strcmp(e->d_name, "up")) i = e->d_type == DT_LNK || e->d_type == DT_UNKNOWN;
  if (d) closedir(d);
  check("its folder listed through it", d && n >= 3 && i);
  snprintf(text, sizeof text, "%s/d/two", dir);
  check("an absolute one", symlink(text, F("abs")) == 0 && holds(F("abs"), "through\n"));
  check("one to one to one", symlink("abs", F("abs2")) == 0 && symlink("abs2", F("abs3")) == 0 && holds(F("abs3"), "through\n"));
  check("one to itself", symlink("me", F("me")) == 0 && fails(open(F("me"), O_RDONLY), ELOOP) && fails(stat(F("me"), &a), ELOOP) && is(F("me"), S_IFLNK));
  check("one to nothing", symlink("nowhere", F("lost")) == 0 && fails(open(F("lost"), O_RDONLY), ENOENT) && is(F("lost"), S_IFLNK));
  check("O_CREAT through it makes what it leads to", put(F("lost"), "found\n") == 0 && holds(F("nowhere"), "found\n") && is(F("lost"), S_IFLNK));
  check("O_EXCL on one", symlink("nowhere2", F("lost2")) == 0 && fails(open(F("lost2"), O_WRONLY | O_CREAT | O_EXCL, 0644), EEXIST) && !is(F("nowhere2"), S_IFREG));
  check("O_EXCL with a mode on one", fails(open(F("lost2"), O_WRONLY | O_CREAT | O_EXCL, 0600), EEXIST));
  check("a mode through one", (fd = open(F("lost2"), O_WRONLY | O_CREAT, 0600)) >= 0 && close(fd) == 0 && stat(F("nowhere2"), &a) == 0 && (a.st_mode & 07777) == 0600);
  check("O_NOFOLLOW", fails(open(F("s"), O_RDONLY | O_NOFOLLOW), ELOOP) && (fd = open(F("f"), O_RDONLY | O_NOFOLLOW)) >= 0 && close(fd) == 0);
  check("O_DIRECTORY through one", (fd = open(F("to-d"), O_RDONLY | O_DIRECTORY)) >= 0 && close(fd) == 0);
  check("chdir through one", chdir(F("to-d")) == 0 && holds("two", "through\n") && chdir("/") == 0);
  check("chmod of the file it leads to", chmod(F("s"), 0640) == 0 && stat(F("d/two"), &a) == 0 && (a.st_mode & 07777) == 0640);
  check("lchown of the link", lchown(F("s"), 7, 8) == 0 && lstat(F("s"), &a) == 0 && a.st_uid == 7 && stat(F("s"), &a) == 0 && a.st_uid != 7);
  check("rename of a link", rename(F("s"), F("s2")) == 0 && says(F("s2"), "d/two") && !is(F("s"), S_IFLNK));
  check("unlink of a link leaves the file", unlink(F("s2")) == 0 && holds(F("d/two"), "through\n"));
  check("rmdir of a link", fails(rmdir(F("to-d")), ENOTDIR) && is(F("d"), S_IFDIR));
  check("a file on the way", fails(open(F("f/x"), O_RDONLY), ENOTDIR));
  memset(big, 'b', 200); big[200] = 0;
  snprintf(text, sizeof text, "%s/%s", big, big);
  check("a text of 401 characters", symlink(text, F("long")) == 0 && says(F("long"), text) && fails(open(F("long"), O_RDONLY), ENOENT));
  memset(text, 'c', 60); text[60] = 0;
  check("texts of 59 and 60 characters", symlink(text, F("c60")) == 0 && symlink(text + 1, F("c59")) == 0 && says(F("c60"), text) && says(F("c59"), text + 1));
  check("an empty text", fails(symlink("", F("empty")), ENOENT));
}

static void elsewhere(void)
{
  char there[1200], back[1200];
  struct stat a, b;

  snprintf(there, sizeof there, "%s/links-there", other);
  mkdir(there, 0755);
  check("a link to another service's folder", symlink(there, F("far")) == 0 && put(F("far/a"), "far\n") == 0);
  snprintf(back, sizeof back, "%s/a", there);
  check("written there", holds(back, "far\n") && holds(F("far/a"), "far\n"));
  check("stat of both: one file", stat(back, &a) == 0 && stat(F("far/a"), &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino);
  check("rename across the two", fails(rename(F("far/a"), F("near")), EXDEV) && rename(F("far/a"), F("far/b")) == 0);
  check("link across the two", fails(link(F("far/b"), F("near")), EXDEV));
  check("removed there", unlink(F("far/b")) == 0 && unlink(F("far")) == 0 && rmdir(there) == 0);
  check("one to the read-only root", symlink("/init.byte", F("etc")) == 0 && access(F("etc"), R_OK) == 0 && fails(access(F("etc"), W_OK), EROFS) &&
        fails(open(F("etc"), O_WRONLY), EROFS));
  /* (a Unix shell runs from PATH only a file with an x: mynos-7wqy.1) */
  check("the RAM disk's files: 0555", stat("/init.byte", &a) == 0 && a.st_mode == (S_IFREG | 0555));
  check("one to /dev/null", symlink("/dev/null", F("null")) == 0 && put(F("null"), "x") == 0);
}

static void fat(void)
{
  struct stat st;
  struct utimbuf u = { 1100000000, 1200000001 };
  time_t now = time(NULL);
  int fd;

  check("a file written, its date is now", put(F("Links.txt"), "words\n") == 0 && stat(F("Links.txt"), &st) == 0 &&
        st.st_mtime >= now - 4 && st.st_mtime <= time(NULL) + 3 && st.st_size == 6 && st.st_mode == (S_IFREG | 0755));
  check("utime, by two seconds", utime(F("Links.txt"), &u) == 0 && stat(F("Links.txt"), &st) == 0 && st.st_mtime == 1200000000);
  check("the last reading, by a day", st.st_atime == 1100000000 / 86400 * 86400);
  fd = open(F("Links.txt"), O_WRONLY | O_APPEND);
  check("written, not closed: now", fd >= 0 && write(fd, "x", 1) == 1 && fstat(fd, &st) == 0 && st.st_size == 7 && st.st_mtime >= now - 4);
  check("futimens after a write, kept at the close", futimens(fd, (struct timespec[2]){ { 0, UTIME_OMIT }, { 1000000000, 0 } }) == 0 &&
        close(fd) == 0 && stat(F("Links.txt"), &st) == 0 && st.st_mtime == 1000000000);
  check("before 1980: 1980", utime(F("Links.txt"), &(struct utimbuf){ 0, 5 }) == 0 && stat(F("Links.txt"), &st) == 0 && st.st_mtime == 315532800);
  check("a leap day", utime(F("Links.txt"), &(struct utimbuf){ 0, 1709210096 }) == 0 && stat(F("Links.txt"), &st) == 0 && st.st_mtime == 1709210096);
  check("chmod: write or not", chmod(F("Links.txt"), 0400) == 0 && stat(F("Links.txt"), &st) == 0 && st.st_mode == (S_IFREG | 0555));
  check("it stops nobody", access(F("Links.txt"), W_OK) == 0 && put(F("Links.txt"), "more\n") == 0 && holds(F("Links.txt"), "more\n"));
  check("chmod back", chmod(F("Links.txt"), 0600) == 0 && stat(F("Links.txt"), &st) == 0 && st.st_mode == (S_IFREG | 0755));
  check("no second names", fails(link(F("Links.txt"), F("two")), EPERM) && fails(access(F("two"), F_OK), ENOENT));
  check("no symbolic links", fails(symlink("Links.txt", F("s")), EPERM) && fails(access(F("s"), F_OK), ENOENT));
  check("readlink", fails(readlink(F("Links.txt"), (char[9]){ 0 }, 9), EINVAL) && fails(readlink(F("s"), (char[9]){ 0 }, 9), ENOENT));
  check("a folder", mkdir(F("Links"), 0755) == 0 && stat(F("Links"), &st) == 0 && st.st_mode == (S_IFDIR | 0755) && st.st_mtime >= now - 4 && rmdir(F("Links")) == 0);
  check("a file on the way", fails(open(F("Links.txt/x"), O_RDONLY), ENOTDIR));
  check("the volume's own folder", stat(dir, &st) == 0 && S_ISDIR(st.st_mode));
  check("removed while open, its size", (fd = open(F("Links.txt"), O_RDWR)) >= 0 && unlink(F("Links.txt")) == 0 && write(fd, "abcdefg", 7) == 7 &&
        fstat(fd, &st) == 0 && st.st_size == 7 && close(fd) == 0);
}

int main(int argc, char ** argv)
{
  if (argc > 2 && !strcmp(argv[1], "-fat")) {
    dir = argv[2];
    fat();
    printf(failures ? "links: FAT: checks FAIL\n" : "links: FAT: all checks passed\n");
    return failures != 0;
  }
  dir = argc > 1 ? argv[1] : "/tmp";
  other = argc > 2 ? argv[2] : NULL;
  dates();
  modes();
  names();
  symbolic();
  if (other) elsewhere();
  put(F("last"), "x");                    /* (for debugfs: run.sh) */
  chmod(F("last"), 0751);
  chown(F("last"), 1234, 70000);
  utime(F("last"), &(struct utimbuf){ 1100000000, 1200000000 });
  if (failures) printf("links: %d checks FAIL\n", failures);
  else printf("links: %s: all checks passed\n", dir);
  return failures != 0;
}
