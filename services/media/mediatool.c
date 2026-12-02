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
 * mediatool: a media decoded on the host as mediad decodes it (media.c),
 * to a WAV file (stereo, 16-bit, at the media's rate), its bytes given a
 * piece at a time as a stream's arrive, with the MIME type its extension
 * says:
 *
 *   mediatool FILE [OUT.wav [PIECE [SEEK_MS [AFTER_MS]]]]
 *   (MEDIATOOL_LIVE set: fed as a live stream, its window's bytes told)
 *
 * With SEEK_MS, once AFTER_MS of the media have been decoded (0: at the
 * start), a seek to SEEK_MS (media_seek, as mediad's seek): the WAV holds
 * what follows it, and the place of its first frame is printed. A seek
 * past the bytes fed restarts the feeding where it says, as a client's
 * Range request would.
 *
 * prints the format, codec, rate, channels, duration, the frames decoded
 * and the tone heard (the left channel's zero crossings: the test files
 * are tones). For mediad's tests (tests/media) and fuzzing, on the host,
 * and in MyNOS (obj/mediatool), where its decoding is mediad's on each
 * architecture, sound card or not (tools/run-tests.sh, lane g).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "media.h"

static void put32(unsigned char * p, unsigned int v)
{
  p[0] = (unsigned char)v; p[1] = (unsigned char)(v >> 8); p[2] = (unsigned char)(v >> 16); p[3] = (unsigned char)(v >> 24);
}

static void wav_header(FILE * f, int rate, unsigned int bytes)
{
  unsigned char h[44];
  memcpy(h, "RIFF", 4); put32(h + 4, 36 + bytes); memcpy(h + 8, "WAVEfmt ", 8);
  put32(h + 16, 16); h[20] = 1; h[21] = 0; h[22] = 2; h[23] = 0;
  put32(h + 24, (unsigned int)rate); put32(h + 28, (unsigned int)rate * 4); h[32] = 4; h[33] = 0; h[34] = 16; h[35] = 0;
  memcpy(h + 36, "data", 4); put32(h + 40, bytes);
  fseek(f, 0, SEEK_SET);
  fwrite(h, 1, 44, f);
}

/* the MIME type a file's extension says, as play gives it to mediad */
static const char * hint(const char * name)
{
  static const char * types[][2] = {
    { ".mp3", "audio/mpeg" }, { ".ogg", "audio/ogg" }, { ".oga", "audio/ogg" }, { ".opus", "audio/ogg" },
    { ".flac", "audio/flac" }, { ".m4a", "audio/mp4" }, { ".mp4", "video/mp4" }, { ".aac", "audio/aac" },
    { ".webm", "video/webm" }, { ".mka", "audio/x-matroska" }, { ".wav", "audio/wav" },
  };
  const char * dot = strrchr(name, '.');
  size_t i;
  for (i = 0; dot && i < sizeof types / sizeof types[0]; i++)
    if (!strcmp(dot, types[i][0])) return types[i][1];
  return "";
}

int main(int argc, char ** argv)
{
  static struct media m;
  struct source src;
  FILE * in, * out = NULL;
  unsigned char * file;
  long size, fed = 0, piece = argc > 3 ? atol(argv[3]) : 4096;
  unsigned int bytes = 0;
  long long crossings = 0, seek_ms = argc > 4 ? atoll(argv[4]) : -1, after_ms = argc > 5 ? atoll(argv[5]) : 0;
  long long first = -1;
  size_t most = 0;
  int r, last = 0, seeking = seek_ms >= 0;
  if (argc < 2 || piece < 1) {
    fprintf(stderr, "usage: mediatool FILE [OUT.wav [PIECE [SEEK_MS [AFTER_MS]]]]\n");
    return 2;
  }
  if (!(in = fopen(argv[1], "rb"))) { perror(argv[1]); return 1; }
  fseek(in, 0, SEEK_END);
  size = ftell(in);
  fseek(in, 0, SEEK_SET);
  file = malloc(size ? (size_t)size : 1);
  if (!file || fread(file, 1, (size_t)size, in) != (size_t)size) { perror(argv[1]); return 1; }
  fclose(in);
  memset(&src, 0, sizeof src);
  m.src = &src;
  /* MEDIATOOL_LIVE set: fed as a live stream (mediad's live request):
     its window, and the most bytes it held, said at the end */
  src.live = getenv("MEDIATOOL_LIVE") != NULL;
  if (argc > 2) {
    if (!(out = fopen(argv[2], "wb"))) { perror(argv[2]); return 1; }
    wav_header(out, 0, 0);
  }
  for (;;) {
    r = m.opened ? MEDIA_OK : media_open(&m, hint(argv[1]));
    if (r == MEDIA_OK && seeking && m.opened && m.decoded >= after_ms * m.rate / 1000) seeking = 2;
    if (r == MEDIA_OK && seeking == 2) {     /* (asked: again until done) */
      size_t need;
      r = media_seek(&m, seek_ms * m.rate / 1000, 1, &need);
      if (r == MEDIA_OK) {
        seeking = 0;
        if (need != (size_t)-1) {
          printf("seek: fed from byte %zu\n", need);
          fed = (long)need;
        }
      }
      else if (r == MEDIA_ERROR) break;
    }
    if (r == MEDIA_OK) {
      if (m.pcm_len - m.pcm_at >= MEDIA_PCM_FRAMES / 2) r = MEDIA_OK;
      else r = media_decode(&m);
      if (seek_ms >= 0 && seeking) m.pcm_at = m.pcm_len;   /* before the seek: not kept */
      if (m.pcm_len > m.pcm_at && first < 0 && seek_ms >= 0) {
        first = m.decoded - (m.pcm_len - m.pcm_at);
        printf("seek: to %lld, from frame %lld\n", seek_ms * m.rate / 1000, first);
      }
      if (m.pcm_len > m.pcm_at) {
        long long i;
        if (out) fwrite(m.pcm + 2 * m.pcm_at, 4, (size_t)(m.pcm_len - m.pcm_at), out);
        for (i = m.pcm_at; i < m.pcm_len; i++) {
          int v = m.pcm[2 * i];
          if (v && last && (v < 0) != (last < 0)) crossings++;
          if (v) last = v;
        }
        bytes += (unsigned int)(m.pcm_len - m.pcm_at) * 4;
        m.pcm_at = m.pcm_len;
      }
    }
    if (r == MEDIA_END || r == MEDIA_ERROR) break;
    if (r == MEDIA_MORE) {
      long n = size - fed < piece ? size - fed : piece;
      if (n > 0 && source_feed(&src, file + fed, (size_t)n) < 0) { fprintf(stderr, "mediatool: too large\n"); return 1; }
      fed += n;
      if (fed >= size) src.ended = 1;
      if (src.len > most) most = src.len;
    }
  }
  if (src.live) printf("live: at most %zu KB held, %zu KB allocated, %llu KB skipped\n",
                       most >> 10, src.cap >> 10, src.skipped >> 10);
  if (out) { wav_header(out, m.rate, bytes); fclose(out); }
  printf("%s %s %d Hz %d ch, duration %lld, decoded %lld, tone %lld Hz%s%s\n", m.fmt ? m.fmt->name : "-",
         m.codec ? m.codec : "-", m.rate, m.channels, m.duration, m.decoded,
         bytes ? (crossings * m.rate / 2 + bytes / 8) / (bytes / 4) : 0LL,
         m.error ? ": " : "", m.error ? m.error : "");
  media_close(&m);
  source_free(&src);
  free(file);
  return r == MEDIA_ERROR ? 1 : 0;
}
