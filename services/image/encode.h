/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* Pictures encoded (encode.c): PNG and JPEG. */

#ifndef __ENCODE_H__
#define __ENCODE_H__

/* w x h pixels, 4 bytes each (blue, green, red, alpha, as picture.h's),
   encoded as format ("png" or "jpeg"; quality from 1 to 100 for JPEG, 0:
   85): 0 and *data (malloc'd) of *len bytes, or -1 and *err says why */
int picture_encode(const unsigned char * bgra, int w, int h, const char * format, int quality,
                   unsigned char ** data, unsigned int * len, const char ** err);

#endif
