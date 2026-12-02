/* mbedTLS's configuration for jsd (webcrypto.c: crypto.subtle's
   primitives): the default one less what MyNOS cannot use; jsd links
   only the modules it calls (an archive). mbedTLS reads it after its
   defaults (MBEDTLS_USER_CONFIG_FILE). */
#ifndef MBEDTLS_JSD_H
#define MBEDTLS_JSD_H

/* no sockets, no timing, no files, no keys kept by PSA */
#undef MBEDTLS_NET_C
#undef MBEDTLS_TIMING_C
#undef MBEDTLS_FS_IO
#undef MBEDTLS_PSA_ITS_FILE_C
#undef MBEDTLS_PSA_CRYPTO_STORAGE_C

/* entropy (unused here: webcrypto.c's own generator is the kernel's
   getrandom, which the platform's source also is) */

#endif
