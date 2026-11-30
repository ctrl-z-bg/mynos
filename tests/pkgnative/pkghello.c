/* pkghello: the native package of pkg's tests (tests/pkgnative/package,
   doc/decisions/binary-packages.md). Without arguments: its processor and
   the first line of its configuration, /disk/.pkghello.conf (copied
   there by pkg); with --service (its service, which pkg starts at the
   install and init at each boot): /tmp/pkghello.svc, then it ends. */
#include <stdio.h>
#include <string.h>
#include <sys/utsname.h>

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
