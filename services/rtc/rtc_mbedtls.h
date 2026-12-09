/* rtc_mbedtls.h: rtcd's mbedTLS, its default configuration and DTLS-SRTP
   (RFC 5764: the use_srtp extension), which WebRTC needs
   (-DMBEDTLS_USER_CONFIG_FILE='"rtc_mbedtls.h"') */
#define MBEDTLS_SSL_DTLS_SRTP
