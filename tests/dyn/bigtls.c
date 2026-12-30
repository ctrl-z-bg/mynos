/* A program with much thread-local data of its own, more than the loader's
   first place holds, whose library is found through a symbolic link
   (/tmp/dyn-lib/libgreet.so, dyn.c's): the loader follows it while it has no
   more than that place (mynos-8724; CMake was one). Its data as it should
   be, in the main thread and in another. */
#include <pthread.h>
#include <string.h>
int greet(const char * who, char * out, int size);
int program_value = 9;
static __thread char big[24000];
static __thread int first = 11, last[4] = { 1, 2, 3, 4 };

static int right(void)
{
  char out[40];
  unsigned int i;
  if (first != 11 || last[3] != 4) return 0;
  for (i = 0; i < sizeof big; i++) if (big[i]) return 0;
  memset(big, 0x5A, sizeof big);
  return greet("tls", out, sizeof out) == 11 && !strcmp(out, "hello tls 9") && first == 11 && last[0] == 1;
}

static void * other(void * arg) { (void)arg; return (void *)(long)right(); }

int main(void)
{
  pthread_t t;
  void * r = NULL;
  if (!right()) return 1;
  if (pthread_create(&t, NULL, other, NULL) || pthread_join(t, &r) || !r) return 2;
  return big[100] == 0x5A && first == 11 ? 0 : 3;
}
