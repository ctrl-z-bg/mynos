/* Included before each of mg's files (ports/mg/build.sh): what mg, written
   for the BSDs and glibc, takes for granted and musl does not give without
   asking. None of it is MyNOS's: a Linux with musl needs the same. */

#include <stdint.h>        /* uint8_t, from <sys/types.h> on the BSDs */
#include <endian.h>        /* le32toh */
#include <utmp.h>          /* login_tty (batch mode's pseudo-terminal) */
