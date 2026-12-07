/* pkghello: the native package of pkg's tests (tests/pkgnative/package,
   doc/decisions/binary-packages.md). Without arguments: its processor and
   the first line of its configuration, /disk/.pkghello.conf (copied
   there by pkg); with --service (its service, which pkg starts at the
   install and init at each boot): /tmp/pkghello.svc, then it ends; with
   --serve NAME (the service of pkgsvc, tests/pkgnative/service): NAME
   registered, kept until it is ended; with --fail, it ends with 3. */
#include <stdio.h>
#include <string.h>
#include <sys/utsname.h>
#include <mynos.h>

int main(int argc, char ** argv)
{
  struct utsname u;
  char line[128] = "none";
  FILE * f;
  if (argc > 1 && strcmp(argv[1], "--service") == 0) {
    if ((f = fopen("/tmp/pkghello.svc", "w")) == NULL) return 1;
    fprintf(f, "pkghello: its service ran\n");
    fclose(f);
    return 0;
  }
  if (argc > 2 && strcmp(argv[1], "--serve") == 0) {
    int port = mynos_registryRegister(argv[2]);
    if (port < 0) { mynos_log("%s: cannot register (%d)\n", argv[2], port); return 1; }
    mynos_log("%s: serving\n", argv[2]);
    for (;;) {
      int ch = mynos_listenPort(port);
      if (ch >= 0) mynos_freeChannel(ch);
    }
  }
  if (argc > 1 && strcmp(argv[1], "--fail") == 0) return 3;
  /* pkg's command, "#!!": none but those typed (the script's path would
     be one with "#!") */
  if (argc > 1) {
    printf("pkghello: unexpected argument %s\n", argv[1]);
    return 2;
  }
  if ((f = fopen("/disk/.pkghello.conf", "r")) != NULL) {
    if (fgets(line, sizeof line, f) != NULL) line[strcspn(line, "\n")] = 0;
    fclose(f);
  }
  uname(&u);
  printf("pkghello: native code for %s, configuration: %s\n", u.machine, line);
  return 0;
}
