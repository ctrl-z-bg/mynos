/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* CCMP on the host (ccmp.c): a data frame's body, its 802.11 header
   given (as it is sent: the protected bit set or not, both are fine) */

#ifndef __CCMP_H__
#define __CCMP_H__

#include <stdint.h>

/* the body encrypted into out: the CCMP header (8 bytes, its PN and key
   id), the cipher text, the MIC (8); its length, or -1 */
int ccmp_encrypt(const uint8_t tk[16], uint64_t pn, int keyid, const uint8_t * hdr, int hdrlen,
                 const uint8_t * plain, int len, uint8_t * out);

/* a protected frame's body (from its CCMP header to its MIC) decrypted
   into plain, its MIC checked: the plain text's length, or -1; its PN
   and key id */
int ccmp_decrypt(const uint8_t tk[16], const uint8_t * hdr, int hdrlen, const uint8_t * in, int inlen,
                 uint8_t * plain, uint64_t * pn, int * keyid);

#endif
