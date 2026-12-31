/* oggvorbis.c's interface: Vorbis in Ogg encoded for encode.c
   (mynos-dchy.66). Each call's bytes are malloc'ed, the caller's to free.
   0, or -1 */
#ifndef OGGVORBIS_H
#define OGGVORBIS_H
#include <stddef.h>
struct oggvorbis;
/* kbits > 0: an average bit rate (kbit/s); else quality 0 (the best,
   Vorbis's q10) to 9 (q1). NULL: not those settings */
struct oggvorbis * oggvorbis_new(int rate, int channels, int floats, int kbits, int quality);
void oggvorbis_free(struct oggvorbis * e);
/* the three header packets' pages (the comments KEY=value) */
int oggvorbis_head(struct oggvorbis * e, int ntags, const char * const * keys, const char * const * values,
                   const unsigned * lens, unsigned char ** out, size_t * n);
int oggvorbis_samples(struct oggvorbis * e, const void * pcm, int frames, unsigned char ** out, size_t * n);
/* the last packets, the stream ended */
int oggvorbis_end(struct oggvorbis * e, unsigned char ** out, size_t * n);
#endif
