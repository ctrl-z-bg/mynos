/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* C's stdio on MyNOS (mynos-d6k): fopen and friends reach the file
   services through libmynos, and stdin gives lines typed at the console
   or a file a shell redirected. Run from sh (tools/run-tests.sh, seventh
   boot): /home/user/stdio-test, then a typed line; and with a pipe. */

#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <poll.h>
#include <dirent.h>
#include <sys/resource.h>
#include <termios.h>

static int failures = 0;

/* the console's answer to a question written to it (raw mode): read up to
   its final byte, waiting at most 2 s for each piece; ESC shown as ^[ */
static void answer(const char * question, char final, char * out, int max)
{
  char c;
  int n = 0;
  struct pollfd p = { 0, POLLIN, 0 };
  write(1, question, strlen(question));
  while (n < max - 3 && poll(&p, 1, 2000) == 1 && read(0, &c, 1) == 1) {
    if (c == 0x1B) { out[n++] = '^'; out[n++] = '['; }
    else out[n++] = c;
    if (c == final) break;
  }
  out[n] = 0;
}

static void check(const char * what, int ok)
{
  printf("stdio: %-44s %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) failures++;
}

int main(void)
{
  char line[256], raw[256], a[32] = "", b[32] = "", c[32] = "";
  FILE * f;
  int fd, n, ok;

  /* a file of the RAM disk, through fopen and through open: the same */
  f = fopen("/sbin/init.rc", "r");
  fd = open("/sbin/init.rc", O_RDONLY);
  n = fd >= 0 ? read(fd, raw, sizeof raw - 1) : -1;
  if (fd >= 0) close(fd);
  check("fopen reads a file of the RAM disk",
        f && n > 0 && fgets(line, sizeof line, f) &&
        strncmp(line, raw, strlen(line)) == 0);
  if (f) fclose(f);

  /* written, appended, read back, sought, on /tmp (tmpfs) */
  f = fopen("/tmp/stdio.txt", "w");
  check("fopen creates a file", f != NULL);
  if (f) { fprintf(f, "one %d\n", 1); fputs("two\n", f); fclose(f); }
  if ((f = fopen("/tmp/stdio.txt", "a")) != NULL) { fputs("three\n", f); fclose(f); }
  f = fopen("/tmp/stdio.txt", "r");
  ok = f && fgets(a, sizeof a, f) && fgets(b, sizeof b, f) && fgets(c, sizeof c, f)
    && !strcmp(a, "one 1\n") && !strcmp(b, "two\n") && !strcmp(c, "three\n")
    && fgets(a, sizeof a, f) == NULL && feof(f);
  check("fprintf, fputs, append, fgets, end of file", ok);
  if (f) {
    check("fseek and ftell", fseek(f, 4, SEEK_SET) == 0 && ftell(f) == 4 && fgetc(f) == '1');
    fclose(f);
  }
  errno = 0;
  check("a missing file: NULL and ENOENT",
        fopen("/tmp/no-such-file", "r") == NULL && errno == ENOENT);
  /* descriptors: getrlimit says how many (GNU ld keeps an eighth of
     them open, mynos-ejb8; 1021 since wineserver needed more than 253,
     mynos-m3mx.18), and more than the old 64 open at once */
  {
    struct rlimit rl;
    int fds[100], n = 0, i;
    check("getrlimit(RLIMIT_NOFILE): 1021",
          getrlimit(RLIMIT_NOFILE, &rl) == 0 && rl.rlim_cur == 1021);
    while (n < 100 && (fds[n] = open("/tmp/stdio.txt", O_RDONLY)) >= 0) n++;
    check("100 files open at once", n == 100);
    for (i = 0; i < n; i++) close(fds[i]);
  }

  /* access (no permissions on MyNOS): what exists can be read; what is
     on a writable service, written; the RAM disk is read only */
  errno = 0;
  check("access: a missing file, ENOENT",
        access("/tmp/no-such-file", F_OK) < 0 && errno == ENOENT);
  check("access: a file of /tmp, read and written",
        access("/tmp/stdio.txt", F_OK) == 0 && access("/tmp/stdio.txt", R_OK | W_OK) == 0);
  check("access: /home/user, a directory to write in",
        access("/home/user", R_OK | W_OK | X_OK) == 0);
  errno = 0;
  check("access: the RAM disk read, not written (EROFS)",
        access("/sbin/init.rc", R_OK) == 0 && access("/sbin/init.rc", W_OK) < 0 && errno == EROFS);

  /* mkdir: what exists is EEXIST (a service's root too); a new folder on
     the RAM disk, EROFS; one on /home/user, made (/tmp has no folders) */
  errno = 0;
  check("mkdir /home/user, /tmp and /: EEXIST",
        mkdir("/home/user", 0755) < 0 && errno == EEXIST &&
        mkdir("/tmp", 0755) < 0 && errno == EEXIST &&
        mkdir("/", 0755) < 0 && errno == EEXIST);
  errno = 0;
  check("mkdir: a file of the RAM disk, EEXIST; a new name there, EROFS",
        mkdir("/sbin/init.rc", 0755) < 0 && errno == EEXIST &&
        mkdir("/no-such-dir", 0755) < 0 && errno == EROFS);
  errno = 0;
  check("mkdir: a folder made on /home/user, then EEXIST",
        mkdir("/home/user/stdio-dir", 0755) == 0 &&
        mkdir("/home/user/stdio-dir", 0755) < 0 && errno == EEXIST && rmdir("/home/user/stdio-dir") == 0);

  /* an empty path names nothing: ENOENT, never the current directory, which
     an rmdir("") removed (mynos-ge0l) */
  {
    struct stat st;
    char was[256];
    int in = getcwd(was, sizeof was) != NULL && mkdir("/home/user/stdio-empty", 0755) == 0 &&
             chdir("/home/user/stdio-empty") == 0;
    check("in a folder of its own", in);
    if (in) {
#define EMPTY(call) check("an empty path, " #call ": ENOENT", (errno = 0, (call)) && errno == ENOENT)
      EMPTY(stat("", &st) < 0);
      EMPTY(lstat("", &st) < 0);
      EMPTY(access("", F_OK) < 0);
      EMPTY(open("", O_RDONLY) < 0);
      EMPTY(open("", O_WRONLY | O_CREAT, 0644) < 0);
      EMPTY(opendir("") == NULL);
      EMPTY(chdir("") < 0);
      EMPTY(mkdir("", 0755) < 0);
      EMPTY(unlink("") < 0);
      EMPTY(rename("", "x") < 0);
      EMPTY(rename("/home/user/stdio-empty", "") < 0);
      EMPTY(rmdir("") < 0);
#undef EMPTY
      check("an empty path: the folder it ran in is there still",
            stat("/home/user/stdio-empty", &st) == 0 && stat(".", &st) == 0);
      chdir(was);
      rmdir("/home/user/stdio-empty");
    }
  }

  /* isatty follows the shell's redirections: 1 on the console, 0 in a
     file */
  printf("stdio: isatty(1) %d\n", isatty(1));
  {
    /* and fstat agrees (mynos-1ev): a character device, or a file */
    struct stat st;
    check("fstat(1): the console, or the file",
          fstat(1, &st) == 0 && (isatty(1) ? S_ISCHR(st.st_mode) : S_ISREG(st.st_mode)));
  }

  /* mmap of a file: through the external pager, pagerd (mynos-vzp) */
  {
    const char * path = "/home/user/mm-test.txt";
    FILE * mf = fopen(path, "w");
    char * m, back[64] = "";
    int fd, ok;
    if (mf) { fputs("mapped file: hello\n", mf); fclose(mf); }
    fd = open(path, O_RDWR);
    m = mmap(NULL, 19, PROT_READ, MAP_PRIVATE, fd, 0);
    check("mmap of a file, read-only", m != MAP_FAILED && memcmp(m, "mapped file: hello", 18) == 0);
    if (m != MAP_FAILED) munmap(m, 19);
    m = mmap(NULL, 19, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    ok = m != MAP_FAILED;
    if (ok) {
      memcpy(m + 13, "HELLO", 5);
      ok = msync(m, 19, MS_SYNC) == 0;
      munmap(m, 19);
    }
    close(fd);
    if ((mf = fopen(path, "r")) != NULL) { if (!fgets(back, sizeof back, mf)) back[0] = 0; fclose(mf); }
    check("mmap MAP_SHARED: the change written to the file", ok && strcmp(back, "mapped file: HELLO\n") == 0);
  }

  /* the kernel console answers a program's questions on its input, as a
     terminal does (mynos-racb): the cursor's place (the character sets
     chosen on the way, ESC ( B and ESC ) 0, are not printed: the cursor
     stays), and what terminal it is */
  /* fdopen on a regular file: libmynos's 16 KB buffer from its first write,
     as fopen's (wineserver's registry save, mynos-m3mx.36): 10000 bytes put
     one at a time reach the file only at fflush (musl's 1 KB wrote each
     full one); read back whole, a byte pushed back; a FILE given its own
     buffer (setvbuf) keeps it */
  {
    struct stat st;
    int k, good;
    fd = open("/tmp/fdopen.bin", O_RDWR | O_CREAT | O_TRUNC, 0644);
    f = fd >= 0 ? fdopen(fd, "w") : NULL;
    if (f) {
      for (k = 0; k < 10000; k++) fputc('a' + k % 26, f);
      check("fdopen, a file: 10000 bytes kept till fflush", fstat(fd, &st) == 0 && st.st_size == 0);
      fflush(f);
      check("fdopen, a file: all 10000 after fflush", fstat(fd, &st) == 0 && st.st_size == 10000);
      for (k = 0; k < 20000; k++) fprintf(f, "%05d\n", k);
      fclose(f);
    } else check("fdopen, a file", 0);
    /* a flush first (the bigger buffer then taken at a write of nothing) */
    fd = open("/tmp/fdopen2.bin", O_RDWR | O_CREAT | O_TRUNC, 0644);
    f = fd >= 0 ? fdopen(fd, "w") : NULL;
    if (f) {
      fputs("head\n", f);
      fflush(f);
      for (k = 0; k < 10000; k++) fputc('b', f);
      check("fdopen, a flush first: then 10000 kept", fstat(fd, &st) == 0 && st.st_size == 5);
      fclose(f);
      check("fdopen, a flush first: all there at fclose", stat("/tmp/fdopen2.bin", &st) == 0 && st.st_size == 10005);
    } else check("fdopen, a flush first", 0);
    unlink("/tmp/fdopen2.bin");
    fd = open("/tmp/fdopen.bin", O_RDONLY);
    f = fd >= 0 ? fdopen(fd, "r") : NULL;
    good = f != NULL;
    if (f) {
      int c = getc(f);
      good = c == 'a' && ungetc(c, f) == c && getc(f) == 'a';
      for (k = 1; k < 10000 && good; k++) good = getc(f) == 'a' + k % 26;
      for (k = 0; k < 20000 && good; k++) good = fgets(line, sizeof line, f) && atoi(line) == k && strlen(line) == 6;
      good = good && getc(f) == EOF;
      fclose(f);
    }
    check("fdopen, a file: read back, ungetc", good);
    fd = open("/tmp/fdopen.bin", O_WRONLY | O_TRUNC);
    f = fd >= 0 ? fdopen(fd, "w") : NULL;
    if (f) {
      static char own[1032];
      setvbuf(f, own, _IOFBF, sizeof own);
      for (k = 0; k < 3000; k++) fputc('z', f);
      check("fdopen, setvbuf's own buffer kept", fstat(fd, &st) == 0 && st.st_size >= 1024 && st.st_size < 3000);
      fclose(f);
    } else check("fdopen, setvbuf", 0);
    unlink("/tmp/fdopen.bin");
  }

  if (isatty(0) && isatty(1)) {
    struct termios t, raw;
    char pos[32], da[32];
    tcgetattr(0, &t);
    raw = t;
    raw.c_lflag &= ~(ICANON | ECHO);
    raw.c_cc[VMIN] = 1;
    raw.c_cc[VTIME] = 0;
    tcsetattr(0, TCSANOW, &raw);
    answer("\0337\033[5;7H\033(B\033)0\033[6n", 'R', pos, sizeof pos);
    answer("\0338\033[c", 'c', da, sizeof da);
    tcsetattr(0, TCSANOW, &t);
    printf("stdio: the console's answers [%s] [%s]\n", pos, da);
  }

  /* standard input: the console, or what the shell redirected. poll
     (mynos-x8i): at once, nothing typed yet (a file: ready); then it waits
     for the line */
  {
    struct pollfd p = { 0, POLLIN, 0 };
    printf("stdio: poll on stdin, at once: %d\n", poll(&p, 1, 0));
    printf("stdio: type a line\n");
    printf("stdio: poll on stdin, waiting: %d\n", poll(&p, 1, -1));
  }
  if (fgets(line, sizeof line, stdin)) {
    line[strcspn(line, "\n")] = 0;
    printf("stdio: read [%s]\n", line);
  } else
    printf("stdio: read nothing\n");
  printf(failures ? "stdio: SOME CHECKS FAILED\n" : "stdio: all checks passed\n");
  return failures != 0;
}
