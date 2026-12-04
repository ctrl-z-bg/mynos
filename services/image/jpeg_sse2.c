/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * stb_image's JPEG decoder built with SSE2 (-msse2), for i386 only
 * (mynos-gyzz.19): there GCC lets stb_image use SSE2 only in a file
 * built for it, which would then need SSE2 throughout. picture.c calls
 * it where the processor has SSE2, its own (plain) copy elsewhere.
 * Bit-exact with the plain decoder (stb_image's SIMD is built to be).
 */

#define STB_IMAGE_IMPLEMENTATION
#define STB_IMAGE_STATIC
#define STBI_ONLY_JPEG
#define STBI_NO_STDIO
#define STBI_MAX_DIMENSIONS 16384
#include "../../third_party/stb/stb_image.h"

unsigned char * jpeg_sse2_load(const unsigned char * data, int len, int * w, int * h)
{
  int n;
  return stbi_load_from_memory(data, len, w, h, &n, 4);
}
