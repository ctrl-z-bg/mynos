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
 * encode.h: sound encoded, for programs that write media files
 * (doc/decisions/media.md, "Encoding"): media/1's requests from
 * ENCODE_FIRST on. Each encoding has a thread of its own, outside
 * mediad's lock: what plays does not wait for it, and several run at once
 * on several processors.
 */

#ifndef ENCODE_H
#define ENCODE_H

#include <mynos.h>

#define ENCODE_FIRST 24          /* encode_open, encode, encode_end, encode_close */
#define ENCODE_LAST  27

/* one of those requests (m, from caller, to be answered on ch): both are
   encode.c's from here on. From mediad's main thread only */
void encode_request(int kind, int ch, mynos_msg_t * m, int caller);

#endif
