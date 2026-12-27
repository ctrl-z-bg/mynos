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
 * webaudio.h: the Web Audio API's graph, rendered in C (doc/decisions/
 * media.md, choice 8): contexts, their nodes and AudioParams, rendered in
 * quanta of 128 frames as the specification says. No input or output
 * here: mediad's webaudio/1 requests call wa_call, and a host program
 * (watool) can too.
 *
 * The samples stay here: an AudioBuffer is a buffer of mediad's (decoded
 * here by decodeAudioData, rendered here by an OfflineAudioContext), the
 * script holding its handle; a channel's samples go to the script only
 * when it reads them (getChannelData), and back only if it changed them.
 * A game's sounds never leave mediad.
 */

#ifndef WEBAUDIO_H
#define WEBAUDIO_H

#include <stddef.h>

#define WA_QUANTUM 128
#define WA_MAXCH   32               /* channels a bus may have */

/* a call's arguments and results: numbers, and blobs (bytes: Float32
   samples, strings) */
struct wa_args {
  int nn, nb;
  const double * n;
  const char * const * b;
  const unsigned int * blen;
};

struct wa_out {
  int nn, nb;
  double n[64];
  /* blobs answered: malloc'd, freed by wa_out_free */
  char * b[WA_MAXCH + 2];
  unsigned int blen[WA_MAXCH + 2];
  const char * error;               /* set: the call failed (its message) */
  char errbuf[160];
};

/* the call op of the caller (an owner: a process; its objects its own),
   for its group (jsd's: a page's script context; "forget" frees a
   group's objects when it goes): 0, or -1 with out->error */
int wa_call(int owner, int group, const char * op, const struct wa_args * a, struct wa_out * out);
void wa_out_free(struct wa_out * out);

/* a realtime context's sound, mediad's: soundd's ring (or, without a
   card, a clock) of 16-bit stereo frames at the context's rate */
struct wa_sink_ops {
  void * (*open)(int rate);
  unsigned int (*room)(void * sink);    /* frames it takes now */
  void (*write)(void * sink, const short * pcm, unsigned int n);
  void (*pause)(void * sink, int paused);
  void (*close)(void * sink);
};
void wa_set_sink(const struct wa_sink_ops * ops);

/* MediaElementAudioSourceNode (1.22): a media session's sound into a
   node, through its feed (16-bit stereo at the media's rate): the
   session writes what there is room for, the node takes it at its
   context's rate; consumed counts the frames taken (the session's time).
   A feed is the node's and the session's: each lets go of it */
struct wa_feed;
struct wa_feed * wa_feed_of(int node_id);       /* (any owner's: the session's
                                                   owner routes it) */
void wa_feed_start(struct wa_feed * f, int rate);
unsigned int wa_feed_room(struct wa_feed * f);
void wa_feed_write(struct wa_feed * f, const short * pcm, unsigned int n);
long long wa_feed_consumed(struct wa_feed * f);
unsigned int wa_feed_held(struct wa_feed * f);
void wa_feed_pause(struct wa_feed * f, int paused);
void wa_feed_release(struct wa_feed * f);
/* the calls' rings (rtcd's, ../rtc/rtc_ring.h), lent to mediad: attached
   (0, or -1), taken back, the microphone started if one wants it */
int wa_rtc_attach(double token, void * mem, unsigned long size);
void wa_rtc_detach(double token);
/* the microphone: the process the calls that follow are for; whether any node hears
   it; who is at the screen now */
void wa_mic_for(int who);
int wa_mic_used(void);
void wa_mic_at(int at);
void wa_rtc_mic(void);

/* the realtime contexts that run, rendered ahead into their sinks (the
   player's turn: under mediad's lock); 1 if some context runs */
int wa_turn(void);

#endif
