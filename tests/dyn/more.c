/* what tests/dyn loads with dlopen */
#include <stdlib.h>
static int * kept;
__attribute__((constructor)) static void start(void) { kept = malloc(sizeof *kept); *kept = 1; }
int more(int n) { return 2 * n + *kept; }
