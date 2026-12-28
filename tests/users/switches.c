/* switches.c: the drivers' switches as a driver finds them (mynos_switch,
   mynos-t6ra.14), for tests/users/switches.py: each NAME's place, its word */
#include <stdio.h>
#include <mynos.h>
int main(int argc, char ** argv)
{
  char word[8];
  int i;
  for (i = 1; i < argc; i++) {
    const char * at = mynos_switch(argv[i], word, sizeof word);
    printf("switch %s: %s [%s]\n", argv[i], at ? at : "none", word);
    if ((mynos_switch(argv[i], NULL, 0) != NULL) != (at != NULL)) printf("switch %s: FAIL: twice, not alike\n", argv[i]);
  }
  return 0;
}
