/* a library of tests/dyn's: a constructor, thread-local data, a call back
   into the program, and libc's own functions */
#include <stdio.h>
#include <string.h>
int greet_ready;
__thread int greet_count = 5;
extern int program_value __attribute__((weak));
__attribute__((constructor)) static void start(void) { greet_ready = 1; }
int greet(const char * who, char * out, int size)
{
  greet_count++;
  return snprintf(out, size, "hello %s %d", who, &program_value ? program_value : -1);
}
