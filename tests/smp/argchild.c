/* argrace's child: 0 if every argument and variable is one it may have */
#include <string.h>

static int fine(const char * s)
{
  const char * p = s;
  if (!strcmp(s, "good") || !strcmp(s, "A=good") || !strcmp(s, "B=good") || !strcmp(s, "argchild")) return 1;
  while (*p == 'g') p++;                    /* (the one that grows) */
  return *p == 0 && p > s;
}

int main(int argc, char ** argv, char ** envp)
{
  int i;
  for (i = 0; i < argc; i++) if (!fine(argv[i])) return 1;
  for (i = 0; envp[i]; i++) if (!fine(envp[i])) return 2;
  return 0;
}
