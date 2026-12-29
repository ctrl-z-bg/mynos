/* flacenc.c's interface: FLAC encoded for encode.c (mynos-dchy.65). Each
   call's bytes are malloc'ed, the caller's to free. 0, or -1: out of memory */
#ifndef FLACENC_H
#define FLACENC_H
#include <stddef.h>
struct flacenc;
/* 16 bits from 16-bit samples, 24 from floats; NULL: not those settings */
struct flacenc * flacenc_new(int rate, int channels, int floats);
void flacenc_free(struct flacenc * e);
/* the file's head: fLaC, STREAMINFO, the Vorbis comments KEY=value */
int flacenc_head(struct flacenc * e, int ntags, const char * const * keys, const char * const * values,
                 const unsigned * lens, unsigned char ** out, size_t * n);
/* samples (interleaved): the frames of the blocks they fill */
int flacenc_samples(struct flacenc * e, const void * pcm, int frames, unsigned char ** out, size_t * n);
/* the last block; STREAMINFO again, to be written at [offset] */
int flacenc_end(struct flacenc * e, unsigned char ** out, size_t * n, unsigned char info[34], size_t * offset);
#endif
