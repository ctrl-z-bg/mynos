# Mbed TLS

[Mbed TLS](https://github.com/Mbed-TLS/mbedtls) 3.6.8 (LTS), the TLS and
cryptography library, from its release archive
(`mbedtls-3.6.8.tar.bz2`, SHA-256 `bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b`),
taken on 2026-11-17. Licensed under Apache-2.0 OR GPL-2.0-or-later (see
`LICENSE`); MyNOS uses it under GPL-2.0-or-later.

Only `include/` and `library/` are kept, unchanged but for one thing
(2026-12-10, the owner's decision, doc/decisions/webrtc.md's choice 11):
DTLS's use_srtp knows RFC 7714's two AEAD profiles, 0x0007 and 0x0008
(`include/mbedtls/ssl.h`'s two constants, `library/ssl_misc.h`'s
`mbedtls_ssl_check_srtp_profile_value`), as rtcd offers them (Meet's media
servers take only AES-256-GCM); the SRTP itself is rtcd's. netd links all of it
(`services/net/Makefile`); its configuration is the default one with the
changes in `services/net/mbedtls_mynos.h` (no BSD sockets, no files, no
DTLS). lwIP's adapter, `third_party/lwip/src/apps/altcp_tls/`, was written
for 2.x and adapted to 3.6 (see `third_party/lwip/README.md`).
