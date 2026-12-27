/*
 * inflate.h: a gzip file (RFC 1952) decompressed by pieces: from memory or
 * from a file's descriptor, as many bytes as asked at a time, in 600 KB of
 * its own whatever the file's size (inflate.c).
 */
#ifndef MYNOS_INFLATE_H
#define MYNOS_INFLATE_H
#include <stddef.h>

struct inflate;

/* the file's bytes: [mem], [n] of them, or (mem NULL) read from [fd]. NULL:
   no memory */
struct inflate * inflate_new(const unsigned char * mem, size_t n, int fd);
void inflate_free(struct inflate * s);

/* up to [want] bytes into [out]: how many; less than asked only at the end,
   0 after it, the CRC-32 and the length of the trailer checked. -1: the data
   are wrong, [inflate_why] says how; so again at every call after */
long inflate_read(struct inflate * s, unsigned char * out, size_t want);
const char * inflate_why(const struct inflate * s);

#endif
