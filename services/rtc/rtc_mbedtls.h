/* rtc_mbedtls.h: rtcd's mbedTLS (-DMBEDTLS_USER_CONFIG_FILE='"rtc_mbedtls.h"'):
   its default configuration, with DTLS-SRTP (RFC 5764: the use_srtp
   extension), which WebRTC needs; without what MyNOS cannot use, as netd's
   (services/net/mbedtls_mynos.h): BSD sockets and its timing (rtcd has its
   own), files, PSA's keys in files. Entropy: getrandom, which MyNOS's
   kernel serves */
#define MBEDTLS_SSL_DTLS_SRTP
#undef MBEDTLS_NET_C
#undef MBEDTLS_TIMING_C
#undef MBEDTLS_FS_IO
#undef MBEDTLS_PSA_ITS_FILE_C
#undef MBEDTLS_PSA_CRYPTO_STORAGE_C
