/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* decoders.c: the two single-header decoders' code, once (minimp3,
   dr_flac; third_party/minimp3, third_party/dr_flac) */

#define MINIMP3_IMPLEMENTATION
#include "minimp3.h"

#define DR_FLAC_IMPLEMENTATION
#define DR_FLAC_NO_STDIO
#define DR_FLAC_NO_WCHAR
#include "dr_flac.h"
