/* BLAKE2s (RFC 7693), the hash of WireGuard's Noise handshake (wg.c):
   unkeyed or keyed, a digest of 1 to 32 bytes. */
#ifndef BLAKE2S_H
#define BLAKE2S_H

#include <stddef.h>
#include <stdint.h>

#define BLAKE2S_OUTBYTES   32
#define BLAKE2S_BLOCKBYTES 64
#define BLAKE2S_KEYBYTES   32

typedef struct {
  uint32_t h[8], t[2];
  uint8_t buf[BLAKE2S_BLOCKBYTES];
  size_t buflen, outlen;
} blake2s_state;

/* key: NULL or keylen 0 for an unkeyed hash */
void blake2s_init(blake2s_state * s, size_t outlen, const void * key, size_t keylen);
void blake2s_update(blake2s_state * s, const void * in, size_t inlen);
void blake2s_final(blake2s_state * s, void * out);
void blake2s(void * out, size_t outlen, const void * in, size_t inlen,
             const void * key, size_t keylen);

#endif
