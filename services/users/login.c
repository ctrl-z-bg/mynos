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
     su [NAME] [-c COMMAND]            the same, for a shell in this one
     sudo COMMAND ARGS...              the command as the system's (user 0), for
                                       an administrator, with one's own
                                       password; it holds five minutes in the
                                       same shell. No driver's privilege */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>
#include <sys/stat.h>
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
  /* the session: without it /home/user would be the first user's */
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
  env[n++] = "PATH=/usr/local/bin:/bin:/sbin";
  env[n++] = "HOME=/home/user";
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
    execv("/bin/ocamlrun", sh);
  }
  perror(argv[1]);
  return 127;
}

int main(int argc, char ** argv)
{
  const char * base = strrchr(argv[0], '/'), * name = NULL, * command = NULL, * shell;
  char why[256], * password = NULL, * args[8];
  int su, trusted = 0, i = 1, n = 0;
  struct user u;

  base = base ? base + 1 : argv[0];
  if (!strcmp(base, "sudo")) return sudo(argc, argv);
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
    /* (its keys and its text go through a program of the user's whose window
       it is, which the kernel keeps from another's) */
    fprintf(stderr, "%s: not in a window of the screen: on the console, or with ssh %s@127.0.0.1\n", base, name);
    return 1;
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
  setenv("HOME", "/home/user", 1);
  if (!getenv("PATH")) setenv("PATH", "/usr/local/bin:/bin:/sbin", 1);
  if (chdir("/home/user") < 0) chdir("/");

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
