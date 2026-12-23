/* what tests/dyn loads with dlopen */
#include <stdlib.h>
static int * kept;
static __thread int calls = 100;    /* (a new TLS, given to the threads that run already) */
__attribute__((constructor)) static void start(void) { kept = malloc(sizeof *kept); *kept = 1; }
int more(int n) { return 2 * n + *kept; }
int more_calls(void) { return ++calls; }
