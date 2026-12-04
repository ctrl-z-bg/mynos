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
 * mse.h: Media Source Extensions in mediad (doc/decisions/media.md,
 * choice 7, V2): a page's MediaSource objects, their SourceBuffers' byte
 * streams (WebM, ISO BMFF) parsed into coded frames kept in track
 * buffers, as the MSE specification's algorithms say (3.5: the segment
 * parser loop, the initialization segment received, the coded frame
 * processing, removal and eviction); a media session attached to one
 * plays from them (format_mse).
 *
 * The calls (protocol mse/1, as webaudio/1: an operation, numbers and
 * blobs, a group: the page's script context, whose objects go with it).
 */

#ifndef MSE_H
#define MSE_H

#include "media.h"
#include "webaudio.h"

/* an mse/1 operation (wa_args, wa_out: webaudio.h's): 0, or -1 (out's
   error says why: "NotSupportedError: ...", "QuotaExceededError: ...",
   an append error's "decode: ...") */
int mse_call(int owner, int group, const char * op, const struct wa_args * a, struct wa_out * out);

/* a session's media attached to MediaSource id (a page's object URL):
   m's format format_mse, its state the MediaSource's; 0, or -1 (*err) */
int mse_attach(struct media * m, int id, const char ** err);
extern const struct format format_mse;

/* a fragmented MP4 file (mp4.c, its moov's mvex found): m played from
   then on through a MediaSource of its own, its bytes (from 0, m->src's)
   appended as they arrive (m's format and state replaced); 0, or -1
   (*err) */
int mse_file(struct media * m, const char ** err);

#endif
