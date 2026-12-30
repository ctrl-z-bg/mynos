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

/* SHA-256 by the processor's instructions where an ARMv8 one has them
   (AT_HWCAP; AES and GCM are so by default): mynos-3709 */
#ifdef __aarch64__
#define MBEDTLS_SHA256_USE_ARMV8_A_CRYPTO_IF_PRESENT
#endif

/* entropy (unused here: webcrypto.c's own generator is the kernel's
   getrandom, which the platform's source also is) */

#endif
