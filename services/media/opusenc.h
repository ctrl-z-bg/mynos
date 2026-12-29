/* opusenc.c's interface: Opus in Ogg encoded for encode.c (mynos-dchy.65),
   at 48000 Hz. Each call's bytes are malloc'ed, the caller's to free. 0,
   or -1 */
#ifndef OPUSENC_H
#define OPUSENC_H
#include <stddef.h>
struct opusenc;
/* kbits: the bit rate (0: libopus' own); NULL: not those settings */
struct opusenc * opusenc_new(int channels, int floats, int kbits);
void opusenc_free(struct opusenc * e);
/* the OpusHead and OpusTags pages (the comments KEY=value) */
int opusenc_head(struct opusenc * e, int ntags, const char * const * keys, const char * const * values,
                 const unsigned * lens, unsigned char ** out, size_t * n);
int opusenc_samples(struct opusenc * e, const void * pcm, int frames, unsigned char ** out, size_t * n);
/* the last packets, the stream ended */
int opusenc_end(struct opusenc * e, unsigned char ** out, size_t * n);
#endif
