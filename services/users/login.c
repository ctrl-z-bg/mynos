/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* login and su (mynos-t6ra.1, doc/decisions/users.md): this process becomes a
   user's, and then that user's shell. No program here has rights of its own:
   userd ("users") looks at the password and asks the kernel to change the
   number, mountd puts the process in the user's session (its home at
   /home/user), and execve does the rest, the pid and the console kept.

     login -f NAME [PROGRAM ARGS...]   without a password: for the system's
                                       programs (init's console, sshd,
                                       displayd); NAME "-": who the console
                                       is for
     login NAME                        asks for the password
     su [NAME] [-c COMMAND]            the same, for a shell in this one. In a
                                       window, which is a program of the
                                       user's that no other reaches: in a
                                       terminal that the system holds, and su
                                       carries keys and text between the two
     login -t NAME NUMBER PORT PID COMMAND   that terminal, for process PID,
                                       which has the port (userd starts it)
     sudo COMMAND ARGS...              the command as the system's (user 0), for
                                       an administrator, with one's own
                                       password; it holds five minutes in the
                                       same shell. No driver's privilege */

#include <errno.h>
#include <pthread.h>
#include <pty.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <mynos.h>
#include <mynos_mount.h>
#include <mynos_wire.h>

#define USERS_PROTOCOL "users/1"
#define USERS_BECOME 2
#define USERS_LOGIN  3
#define USERS_PASSWORD 7
#define USERS_RENAME 9
#define FIRST_FILE   "/etc/firstuser"
#define USERS_SUDO   11
#define USERS_TERMINAL 15

struct user { char name[64], home[256]; };

/* a request sent, its reply in *msg, r at its value: 0, or -1 and why */
static int ask(const char * service, wire_writer * w, wire_reader * r, mynos_msg_t ** msg, char * why, int size)
{
  int port = -1, c = -1, i;
  /* (at boot, before the service is there: ten seconds) */
  for (i = 0; i < 200 && (port = mynos_registryLookUp((char *)service)) < 0; i++) mynos_sleep(50000);
  if (port < 0 || (c = mynos_connectToPort(port)) < 0) { snprintf(why, size, "no service %s", service); goto bad; }
  if (w->error || mynos_send(c, w->buf, w->len, 0) < 0 || mynos_recv(c, msg, 0, 0) < 0) {
    snprintf(why, size, "%s does not answer", service);
    goto bad;
  }
  wire_writer_free(w);
  mynos_freeChannel(c);
  wire_reader_init(r, (*msg)->start, (*msg)->size);
  if (wire_get_int(r) == 0) return 0;
  wire_get_cstring(r, why, size);
  mynos_freeMsg(msg);
  return -1;
bad:
  wire_writer_free(w);
  if (c >= 0) mynos_freeChannel(c);
  return -1;
}

static int become(const char * name, const char * password, struct user * u, char * why, int size)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  wire_writer_init(&w);
  wire_put_cstring(&w, USERS_PROTOCOL);
  wire_put_int(&w, password ? USERS_LOGIN : USERS_BECOME);
  wire_put_cstring(&w, name);
  if (password) wire_put_cstring(&w, password);
  if (ask("users", &w, &r, &msg, why, size) < 0) return -1;
  wire_get_cstring(&r, u->name, sizeof u->name);
  wire_get_int(&r);
  wire_get_cstring(&r, u->home, sizeof u->home);
  if (r.error) { snprintf(why, size, "userd's answer is not understood"); mynos_freeMsg(&msg); return -1; }
  mynos_freeMsg(&msg);
  /* the session: without it /home/user, one's own home
     by its second name, would be the first user's */
  wire_writer_init(&w);
  wire_put_cstring(&w, MOUNT_PROTOCOL);
  wire_put_int(&w, MOUNT_SESSION);
  wire_put_cstring(&w, u->home);
  if (ask(MOUNT_SERVICE, &w, &r, &msg, why, size) < 0) return -1;
  mynos_freeMsg(&msg);
  return 0;
}

static char * ask_password(const char * name)
{
  static char line[128];
  struct termios was, now;
  int quiet = tcgetattr(0, &was) == 0, n;
  printf("Password for %s: ", name);
  fflush(stdout);
  if (quiet) { now = was; now.c_lflag &= ~ECHO; tcsetattr(0, TCSANOW, &now); }
  n = fgets(line, sizeof line, stdin) != NULL;
  if (quiet) tcsetattr(0, TCSANOW, &was);
  printf("\n");
  if (!n) return NULL;
  line[strcspn(line, "\r\n")] = 0;
  return line;
}

/* a request of strings only, answered with nothing: 0, or -1 and why */
static int tell(int kind, const char * a, const char * b, const char * c, char * why, int size)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  wire_writer_init(&w);
  wire_put_cstring(&w, USERS_PROTOCOL);
  wire_put_int(&w, kind);
  wire_put_cstring(&w, a);
  wire_put_cstring(&w, b);
  if (c) wire_put_cstring(&w, c);
  if (ask("users", &w, &r, &msg, why, size) < 0) return -1;
  mynos_freeMsg(&msg);
  return 0;
}

/* the first start of a new disk that wants to be asked (/etc/firstuser says
   "ask": tools/make-sd-raspi.sh; a name there is taken without asking, by
   userd; no file: "user"): who sits here. Only at the console */
static void first_start(void)
{
  char line[64] = "", name[64], why[256], * p, * q;
  FILE * f = fopen(FIRST_FILE, "r");
  int i;
  if (!f) return;
  if (!fgets(line, sizeof line, f)) line[0] = 0;
  fclose(f);
  line[strcspn(line, " \r\n")] = 0;
  if (strcmp(line, "ask")) return;
  printf("\nWelcome to MyNOS. This is its first start.\n");
  for (;;) {
    printf("Your name here (small letters and digits; Enter: user): ");
    fflush(stdout);
    if (!fgets(name, sizeof name, stdin)) return;       /* (asked again at the next start) */
    name[strcspn(name, "\r\n")] = 0;
    if (!name[0] || !strcmp(name, "user")) { strcpy(name, "user"); break; }
    if (tell(USERS_RENAME, "user", name, NULL, why, sizeof why) == 0) break;
    printf("%s\n", why);
  }
  for (i = 0; i < 3; i++) {
    char first[128];
    printf("A password, for ssh and sudo (Enter: none, for now).\n");
    if (!(p = ask_password(name)) || !p[0]) break;
    snprintf(first, sizeof first, "%s", p);
    printf("Again. ");
    q = ask_password(name);
    if (!q || strcmp(first, q)) printf("They are not the same.\n");
    else if (tell(USERS_PASSWORD, name, "", first, why, sizeof why) == 0) i = 3;
    else printf("%s\n", why);
    memset(first, 0, sizeof first);
  }
  remove(FIRST_FILE);
  printf("You are %s, this machine's administrator. More people: user add NAME.\n\n", name);
}

/* whose the console is: 0 the system's (consoled, sshd), a user's window
   else; -1: none found */
static int console_user(void)
{
  static mynos_reg_entry_t names[256];
  struct mynos_identity id;
  const char * c = getenv("MYNOS_CONSOLE");
  int i, n;
  if (!c || !c[0]) return 0;
  n = mynos_registryList(names, 256);
  for (i = 0; i < n && i < 256; i++)
    if (!strcmp(names[i].name, c)) return mynos_user(MYNOS_USER_OF, names[i].owner, &id) < 0 ? -1 : (int)id.user;
  return -1;
}

static int ask_sudo(const char * password, const char * command, char * why, int size)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  wire_writer_init(&w);
  wire_put_cstring(&w, USERS_PROTOCOL);
  wire_put_int(&w, USERS_SUDO);
  wire_put_cstring(&w, password);
  wire_put_cstring(&w, command);
  if (ask("users", &w, &r, &msg, why, size) < 0) return -1;
  mynos_freeMsg(&msg);
  return 0;
}

/* sudo: this process becomes the system's, then the command. What it is
   started with is ours to choose, not the caller's: only these of its
   environment */
static int sudo(int argc, char ** argv)
{
  static const char * const kept[] = { "TERM", "LANG", "TZ", "PWD", "MYNOS_CONSOLE", "MYNOS_STDIN", "MYNOS_STDOUT",
                                       "MYNOS_STDERR", "MYNOS_DISPLAY", "OCAMLLIB", NULL };
  static char * env[16];
  extern char ** environ;
  char command[512] = "", why[256], port[32], * console = getenv("MYNOS_CONSOLE"), * password;
  int i, n = 0, p = -1;
  if (argc < 2 || argv[1][0] == '-') { fprintf(stderr, "usage: sudo COMMAND ARGS...\n"); return 2; }
  umask(022);                       /* (what it makes is the system's: not the user's 002) */
  for (i = 1; i < argc; i++) {
    size_t l = strlen(command);
    snprintf(command + l, sizeof command - l, "%s%s", i > 1 ? " " : "", argv[i]);
  }
  if (console && console[0]) p = mynos_registryLookUp(console);
  if (getuid() != 0 && ask_sudo("", command, why, sizeof why) < 0) {
    struct user me = { "you", "" };
    const char * name = getenv("USER");
    int ok;
    if (strncmp(why, "password:", 9)) { fprintf(stderr, "sudo: %s\n", why); return 1; }
    if (name) snprintf(me.name, sizeof me.name, "%s", name);
    if (!(password = ask_password(me.name))) return 1;
    ok = ask_sudo(password, command, why, sizeof why) == 0;
    memset(password, 0, strlen(password));
    if (!ok) { fprintf(stderr, "sudo: %s\n", why); return 1; }
  }
  for (i = 0; kept[i]; i++) {
    char * v = getenv(kept[i]), * e;
    if (!v) continue;
    /* a user's window is no name for the system's programs: its port is */
    if (!strcmp(kept[i], "MYNOS_CONSOLE") && p >= 0 && mynos_registryLookUp(v) != p) {
      snprintf(port, sizeof port, "port:%d", p);
      v = port;
    }
    if ((e = malloc(strlen(kept[i]) + strlen(v) + 2)) == NULL) return 1;
    sprintf(e, "%s=%s", kept[i], v);
    env[n++] = e;
  }
  /* (MyNOX's commands are in /usr/bin too: BusyBox's id, ls...) */
  env[n++] = "PATH=/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin";
  /* (the home of who asks, as before: a path under /home or the first user's) */
  {
    static char at[300];
    const char * h = getenv("HOME");
    snprintf(at, sizeof at, "HOME=%s", h && !strncmp(h, "/home/", 6) && strlen(h) < 256 ? h : "/home/user");
    env[n++] = at;
  }
  env[n++] = "USER=system";
  env[n] = NULL;
  environ = env;
  execvp(argv[1], argv + 1);
  /* sh's own (ls, cat, kill...), and a .byte by its name: through sh, each
     argument in quotes */
  {
    size_t size = 1;
    char * line, * q, * sh[] = { "ocamlrun", "/bin/sh.byte", "-c", NULL, NULL };
    const char * s;
    for (i = 1; i < argc; i++) size += 4 * strlen(argv[i]) + 3;
    if (!(line = q = malloc(size))) return 1;
    for (i = 1; i < argc; i++) {
      if (i > 1) *q++ = ' ';
      *q++ = '\'';
      for (s = argv[i]; *s; s++)
        if (*s == '\'') { memcpy(q, "'\\''", 4); q += 4; } else *q++ = *s;
      *q++ = '\'';
    }
    *q = 0;
    sh[3] = line;
    /* a native shell where the system has one (MyNOX's), as login's */
    if (access("/bin/sh.byte", F_OK) != 0 && access("/bin/sh", X_OK) == 0) {
      char * native[] = { "sh", "-c", line, NULL };
      execv("/bin/sh", native);
    }
    execv("/bin/ocamlrun", sh);
  }
  perror(argv[1]);
  return 127;
}

/* ---- su in a window ----
   Two programs and a channel between them. su stays the user's, at its window's
   console; the other is the system's, which holds a pty where login makes the
   shell the other user's. Messages, one byte that says what and the bytes:
   'k' keys and 'w' the window's size (cols, rows) to the terminal; 'o' output
   and 'x' the shell's status from it */
#define PIECE 4096
static int link_ch = -1;
static pthread_mutex_t link_lock = PTHREAD_MUTEX_INITIALIZER;

static int say(char what, const void * p, int n)
{
  static char b[PIECE + 1];
  int r;
  pthread_mutex_lock(&link_lock);
  b[0] = what;
  memcpy(b + 1, p, n);
  r = mynos_send(link_ch, b, n + 1, 0);
  pthread_mutex_unlock(&link_lock);
  return r;
}

static void write_all(int fd, const char * p, int n)
{
  while (n > 0) {
    int k = write(fd, p, n);
    if (k < 0 && errno == EINTR) continue;
    if (k <= 0) return;
    p += k;
    n -= k;
  }
}

/* the terminal's side (login -t, the system's) */
static int master = -1, shell_pid;

static void * from_window(void * arg)
{
  mynos_msg_t * m;
  (void)arg;
  while (mynos_recv(link_ch, &m, 0, 0) >= 0) {
    const char * p = m->start;
    int n = (int)m->size - 1;
    if (n >= 0 && p[0] == 'k') write_all(master, p + 1, n);
    if (n == 2 * sizeof(int) && p[0] == 'w') {
      struct winsize w = { 0 };
      int s[2];
      memcpy(s, p + 1, sizeof s);
      w.ws_col = s[0]; w.ws_row = s[1];
      ioctl(master, TIOCSWINSZ, &w);
    }
    mynos_freeMsg(&m);
  }
  /* (su has ended, its window closed: a hang-up) */
  close(master);
  kill(-shell_pid, SIGHUP);
  mynos_sleep(500000);
  kill(-shell_pid, SIGKILL);
  _exit(1);
}

/* (a port that nobody listens on: not for ever) */
static void * too_late(void * arg)
{
  (void)arg;
  mynos_sleep(10000000);
  if (link_ch < 0) _exit(1);
  return NULL;
}

static int terminal(int argc, char ** argv)
{
  static char b[PIECE];
  pthread_t t;
  const char * command = argc > 6 ? argv[6] : "";
  int n, status = 0, code, ch;
  if (argc != 7 || getuid() != 0 || mynos_userOf(0) != 0) { fprintf(stderr, "login: -t is userd's\n"); return 2; }
  /* the port is of who asked userd, or not a word is said: the system reaches every
     port, and a user who named another's would have it speak there */
  if (pthread_create(&t, NULL, too_late, NULL) != 0 || (ch = mynos_connectToPort(atoi(argv[4]))) < 0) return 1;
  if (mynos_channelPeer(ch) != atoi(argv[5])) { mynos_log("login: a port that is not process %s's: no terminal\n", argv[5]); return 1; }
  link_ch = ch;
  shell_pid = mynos_forkptyFor(&master, atoi(argv[3]));
  if (shell_pid == 0) {
    char * c[] = { "login", "-f", argv[2], command[0] ? "ocamlrun" : NULL, "/bin/sh.byte", "-c", (char *)command, NULL };
    execv("/bin/login", c);
    _exit(127);
  }
  if (shell_pid < 0) {
    say('o', "su: no terminal\r\n", 17);
    code = 1;
    say('x', &code, sizeof code);
    return 1;
  }
  if (pthread_create(&t, NULL, from_window, NULL) != 0) return 1;
  while ((n = read(master, b, sizeof b)) > 0 || (n < 0 && errno == EINTR))
    if (n > 0 && say('o', b, n) < 0) mynos_sleep(100000);      /* (from_window ends us) */
  while (waitpid(shell_pid, &status, 0) < 0 && errno == EINTR) ;
  code = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
  say('x', &code, sizeof code);
  return 0;
}

/* su's side */
static void * to_terminal(void * arg)
{
  static char b[PIECE];
  int n, window = *(int *)arg;
  while ((n = read(0, b, sizeof b)) > 0 || (n < 0 && errno == EINTR)) if (n > 0 && say('k', b, n) < 0) break;
  /* (a file read to its end: so are the keys. A window: it is gone, and we with it;
     our end of the channel too, which is the terminal's hang-up) */
  if (!window) say('k', "\004", 1);
  else _exit(1);
  return NULL;
}

static void * sizes(void * arg)
{
  int was[2] = { 0, 0 };
  (void)arg;
  for (;;) {
    struct winsize w;
    int s[2];
    if (ioctl(0, TIOCGWINSZ, &w) == 0 && w.ws_col > 0) {
      s[0] = w.ws_col; s[1] = w.ws_row;
      if (memcmp(s, was, sizeof s)) { memcpy(was, s, sizeof s); if (say('w', s, sizeof s) < 0) return NULL; }
    }
    mynos_sleep(300000);
  }
}

static int in_window(const char * base, const char * name, char * password, const char * command)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  char why[256];
  struct termios was, raw;
  static int quiet;
  int port = mynos_allocPort(), pid, code = 1;
  const char * term = getenv("TERM");
  pthread_t t;
  if (port < 0) return 1;
  wire_writer_init(&w);
  wire_put_cstring(&w, USERS_PROTOCOL);
  wire_put_int(&w, USERS_TERMINAL);
  wire_put_cstring(&w, name);
  wire_put_cstring(&w, password);
  wire_put_int(&w, port);
  wire_put_cstring(&w, term ? term : "");
  wire_put_cstring(&w, command ? command : "");
  pid = ask("users", &w, &r, &m, why, sizeof why);
  memset(password, 0, strlen(password));
  if (pid < 0) { fprintf(stderr, "%s: %s\n", base, why); return 1; }
  pid = (int)wire_get_int(&r);
  mynos_freeMsg(&m);
  /* (the one that userd started, and nobody else who finds the port) */
  for (;;) {
    if ((link_ch = mynos_listenPort(port)) < 0) return 1;
    if (mynos_channelPeer(link_ch) == pid) break;
    mynos_freeChannel(link_ch);
  }
  if ((quiet = tcgetattr(0, &was) == 0)) { raw = was; cfmakeraw(&raw); tcsetattr(0, TCSANOW, &raw); }
  if (quiet) pthread_create(&t, NULL, sizes, NULL);
  pthread_create(&t, NULL, to_terminal, &quiet);
  while (mynos_recv(link_ch, &m, 0, 0) >= 0) {
    const char * p = m->start;
    int n = (int)m->size - 1, end = 0;
    if (n >= 0 && p[0] == 'o') write_all(1, p + 1, n);
    if (n == sizeof code && p[0] == 'x') { memcpy(&code, p + 1, sizeof code); end = 1; }
    mynos_freeMsg(&m);
    if (end) break;
  }
  if (quiet) tcsetattr(0, TCSANOW, &was);
  return code;
}

int main(int argc, char ** argv)
{
  const char * base = strrchr(argv[0], '/'), * name = NULL, * command = NULL, * shell;
  char why[256], * password = NULL, * args[8];
  int su, trusted = 0, i = 1, n = 0;
  struct user u;

  base = base ? base + 1 : argv[0];
  if (!strcmp(base, "sudo")) return sudo(argc, argv);
  if (!strcmp(base, "login") && argc > 1 && !strcmp(argv[1], "-t")) return terminal(argc, argv);
  su = !strcmp(base, "su");
  if (!su && i < argc && !strcmp(argv[i], "-f")) { trusted = 1; i++; }
  if (su && i < argc && !strcmp(argv[i], "-")) i++;
  if (i < argc && (trusted || argv[i][0] != '-')) name = argv[i++];
  if (su && i + 1 < argc && !strcmp(argv[i], "-c")) { command = argv[i + 1]; i += 2; }
  if ((!su && !name) || (!trusted && i < argc)) {
    fprintf(stderr, su ? "usage: su [NAME] [-c COMMAND]\n" : "usage: login NAME\n");
    return 2;
  }
  if (!name) name = "user";
  if (trusted && !strcmp(name, "-")) {
    name = "";
    if (isatty(0)) first_start();
  }
  if (!trusted && console_user() > 0) {
    if (!(password = ask_password(name))) return 1;
    return in_window(base, name, password, command);
  }
  if (!trusted && !(password = ask_password(name))) return 1;
  if (become(name, password, &u, why, sizeof why) < 0) {
    if (password) memset(password, 0, strlen(password));
    fprintf(stderr, "%s: %s\n", base, why);
    /* (an identity half changed is not to be used) */
    return 1;
  }
  if (password) memset(password, 0, strlen(password));

  /* (each user has a group of their own: what the group may do too opens nothing,
     and in /home/shared a file is changed by all) */
  if (getuid() != 0) umask(002);
  setenv("USER", u.name, 1);
  setenv("LOGNAME", u.name, 1);
  setenv("HOME", u.home, 1);
  if (!getenv("PATH")) setenv("PATH", "/usr/local/bin:/bin:/sbin", 1);
  if (chdir(u.home) < 0) chdir("/");

  if (i < argc) execvp(argv[i], argv + i);
  else {
    /* a native shell where the system has one (MyNOX's), else sh.byte */
    shell = getenv("SHELL");
    if (shell && shell[0] == '/' && access(shell, F_OK) == 0 && !(strlen(shell) > 5 && !strcmp(shell + strlen(shell) - 5, ".byte"))) {
      args[n++] = command ? (char *)shell : "-sh";
    } else {
      shell = "/bin/ocamlrun";
      args[n++] = "ocamlrun";
      args[n++] = "/bin/sh.byte";
      if (!command) args[n++] = "-l";
    }
    if (command) { args[n++] = "-c"; args[n++] = (char *)command; }
    args[n] = NULL;
    execv(shell, args);
  }
  perror(i < argc ? argv[i] : shell);
  return 127;
}
