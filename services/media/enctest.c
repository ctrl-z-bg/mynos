/*
 * enctest.c: the FLAC, Opus and Vorbis encoders' check (mynos-dchy.65, .66), on the host:
 * a tone (440 Hz left, 660 Hz right, 3.1 s, 48000 Hz) through flacenc.c
 * at 24 bits (from floats) and 16 bits, decoded by dr_flac: the same
 * numbers, as many; through opusenc.c, decoded by libopus out of its Ogg
 * pages: as many frames once the pre-skip and the padding are trimmed,
 * and close to the tone (lossy: their correlation); through oggvorbis.c
 * (mynos-dchy.66), at quality 3 (q7) and at 128 kbit/s, decoded by
 * libvorbis out of its Ogg pages: as many frames, the comment read back,
 * close to the tone.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdint.h>
#include <opus.h>
#include <ogg/ogg.h>
#define DR_FLAC_IMPLEMENTATION
#include "dr_flac.h"
#include "flacenc.h"
#include "opusenc.h"
#include "oggvorbis.h"
#include <vorbis/codec.h>

static int failures;
static void check(const char * what, int ok) { printf("%s  %s\n", ok ? "ok  " : "FAIL", what); if (!ok) failures++; }

typedef struct { unsigned char * b; size_t n; } file_t;
static void add(file_t * f, unsigned char * p, size_t n)
{
  f->b = realloc(f->b, f->n + n + 1);
  memcpy(f->b + f->n, p, n); f->n += n; free(p);
}

#define RATE 48000
#define FRAMES (RATE * 31 / 10)

int main(void)
{
  float * x = malloc(sizeof(float) * 2 * FRAMES);
  int16_t * x16 = malloc(sizeof(int16_t) * 2 * FRAMES);
  const char * keys[] = { "TITLE" }, * values[] = { "a tone" };
  unsigned lens[] = { 6 };
  for (int i = 0; i < FRAMES; i++) {
    x[2 * i] = 0.5f * sinf(2 * (float)M_PI * 440.f * i / RATE);
    x[2 * i + 1] = 0.3f * sinf(2 * (float)M_PI * 660.f * i / RATE);
    x16[2 * i] = (int16_t)lrintf(x[2 * i] * 32767.f); x16[2 * i + 1] = (int16_t)lrintf(x[2 * i + 1] * 32767.f);
  }
  /* ---- FLAC, 24 bits and 16, in pieces of 1000 frames ---- */
  for (int bits = 24; bits >= 16; bits -= 8) {
    struct flacenc * e = flacenc_new(RATE, 2, bits == 24);
    file_t f = { 0 };
    unsigned char * p, si[34];
    size_t n, at;
    flacenc_head(e, 1, keys, values, lens, &p, &n); add(&f, p, n);
    for (int i = 0; i < FRAMES; i += 1000) {
      int k = FRAMES - i < 1000 ? FRAMES - i : 1000;
      flacenc_samples(e, bits == 24 ? (void *)(x + 2 * i) : (void *)(x16 + 2 * i), k, &p, &n); add(&f, p, n);
    }
    flacenc_end(e, &p, &n, si, &at); add(&f, p, n);
    memcpy(f.b + at, si, 34);
    flacenc_free(e);
    drflac * d = drflac_open_memory(f.b, f.n, NULL);
    int same = d != NULL, count = 0;
    if (d) {
      int32_t * back = malloc(sizeof(int32_t) * 2 * FRAMES);
      count = (int)drflac_read_pcm_frames_s32(d, FRAMES + 10, back);
      for (int i = 0; i < count && same && i < FRAMES; i++)
        for (int c = 0; c < 2; c++) {
          int32_t want = bits == 24 ? (int32_t)lrintf(x[2 * i + c] * 8388608.f) * 256 : (int32_t)x16[2 * i + c] * 65536;
          if (back[2 * i + c] != want) same = 0;
        }
      same = same && count == FRAMES && d->totalPCMFrameCount == FRAMES && d->bitsPerSample == bits;
      free(back);
      drflac_close(d);
    }
    char what[160];
    snprintf(what, sizeof what, "FLAC %d bits: %d frames back, the very samples, %zu bytes (%.0f%% of raw)",
             bits, count, f.n, 100. * f.n / (FRAMES * 2. * bits / 8));
    check(what, same);
    free(f.b);
  }
  /* ---- Opus, 128 kbit/s ---- */
  {
    struct opusenc * e = opusenc_new(2, 1, 128);
    file_t f = { 0 };
    unsigned char * p;
    size_t n;
    opusenc_head(e, 1, keys, values, lens, &p, &n); add(&f, p, n);
    for (int i = 0; i < FRAMES; i += 1000) {
      int k = FRAMES - i < 1000 ? FRAMES - i : 1000;
      opusenc_samples(e, x + 2 * i, k, &p, &n); add(&f, p, n);
    }
    opusenc_end(e, &p, &n); add(&f, p, n);
    opusenc_free(e);
    /* (decoded: its pages, its packets) */
    ogg_sync_state oy; ogg_stream_state os; ogg_page og; ogg_packet op;
    int err, packets = 0, preskip = 0, got = 0;
    long long last_granule = 0;
    float * back = malloc(sizeof(float) * 2 * (FRAMES + 48000));
    OpusDecoder * dec = opus_decoder_create(48000, 2, &err);
    ogg_sync_init(&oy);
    memcpy(ogg_sync_buffer(&oy, (long)f.n), f.b, f.n); ogg_sync_wrote(&oy, (long)f.n);
    int started = 0;
    while (ogg_sync_pageout(&oy, &og) == 1) {
      if (!started) { ogg_stream_init(&os, ogg_page_serialno(&og)); started = 1; }
      ogg_stream_pagein(&os, &og);
      while (ogg_stream_packetout(&os, &op) == 1) {
        if (packets == 0) preskip = op.packet[10] | (op.packet[11] << 8);
        else if (packets > 1) {
          int k = opus_decode_float(dec, op.packet, (opus_int32)op.bytes, back + 2 * got, 5760, 0);
          if (k > 0) got += k;
        }
        if (op.granulepos >= 0) last_granule = op.granulepos;
        packets++;
      }
    }
    int frames_out = (int)(last_granule - preskip);
    double sxy = 0, sxx = 0, syy = 0;
    for (int i = 0; i < FRAMES && i + preskip < got; i++)
      for (int c = 0; c < 2; c++) {
        double a = x[2 * i + c], b = back[2 * (i + preskip) + c];
        sxy += a * b; sxx += a * a; syy += b * b;
      }
    double corr = sxy / sqrt(sxx * syy + 1e-30);
    char what[200];
    snprintf(what, sizeof what, "Opus 128 kbit/s: %d frames once trimmed (pre-skip %d), correlation %.4f, %zu bytes",
             frames_out, preskip, corr, f.n);
    check(what, frames_out == FRAMES && corr > 0.99 && err == OPUS_OK);
    opus_decoder_destroy(dec);
    free(back); free(f.b);
  }
  /* ---- Vorbis: VBR quality 3 (Vorbis's q7), and 128 kbit/s; s16 the second ---- */
  for (int run = 0; run < 2; run++) {
    struct oggvorbis * e = oggvorbis_new(RATE, 2, run == 0, run == 0 ? 0 : 128, 3);
    file_t f = { 0 };
    unsigned char * p;
    size_t n;
    if (!e) { check("Vorbis: the encoder made", 0); continue; }
    oggvorbis_head(e, 1, keys, values, lens, &p, &n); add(&f, p, n);
    for (int i = 0; i < FRAMES; i += 1000) {
      int k = FRAMES - i < 1000 ? FRAMES - i : 1000;
      oggvorbis_samples(e, run == 0 ? (void *)(x + 2 * i) : (void *)(x16 + 2 * i), k, &p, &n); add(&f, p, n);
    }
    oggvorbis_end(e, &p, &n); add(&f, p, n);
    oggvorbis_free(e);
    /* (decoded: libvorbis's synthesis, out of its pages) */
    ogg_sync_state oy; ogg_stream_state os; ogg_page og; ogg_packet op;
    vorbis_info vi; vorbis_comment vc; vorbis_dsp_state vd; vorbis_block vb;
    int packets = 0, got = 0, started = 0, ok = 1;
    float * back = malloc(sizeof(float) * 2 * (FRAMES + 48000));
    vorbis_info_init(&vi); vorbis_comment_init(&vc);
    ogg_sync_init(&oy);
    memcpy(ogg_sync_buffer(&oy, (long)f.n), f.b, f.n); ogg_sync_wrote(&oy, (long)f.n);
    while (ogg_sync_pageout(&oy, &og) == 1) {
      if (!started) { ogg_stream_init(&os, ogg_page_serialno(&og)); started = 1; }
      ogg_stream_pagein(&os, &og);
      while (ogg_stream_packetout(&os, &op) == 1) {
        if (packets < 3) {
          if (vorbis_synthesis_headerin(&vi, &vc, &op) != 0) ok = 0;
          if (packets == 2 && ok) { vorbis_synthesis_init(&vd, &vi); vorbis_block_init(&vd, &vb); }
        } else if (ok && vorbis_synthesis(&vb, &op) == 0) {
          float ** pcm;
          int k;
          vorbis_synthesis_blockin(&vd, &vb);
          while ((k = vorbis_synthesis_pcmout(&vd, &pcm)) > 0) {
            for (int i = 0; i < k && got + i < FRAMES + 48000; i++) { back[2 * (got + i)] = pcm[0][i]; back[2 * (got + i) + 1] = pcm[1][i]; }
            got += k;
            vorbis_synthesis_read(&vd, k);
          }
        }
        packets++;
      }
    }
    const char * title = ok ? vorbis_comment_query(&vc, "TITLE", 0) : NULL;
    double sxy = 0, sxx = 0, syy = 0;
    for (int i = 0; i < FRAMES && i < got; i++)
      for (int c = 0; c < 2; c++) {
        double a = x[2 * i + c], b = back[2 * i + c];
        sxy += a * b; sxx += a * a; syy += b * b;
      }
    double corr = sxy / sqrt(sxx * syy + 1e-30);
    char what[220];
    snprintf(what, sizeof what, "Vorbis %s: %d frames back, title %s, correlation %.4f, %zu bytes (%.0f kbit/s)",
             run == 0 ? "quality 3 (q7), f32" : "128 kbit/s, s16", got, title ? title : "(none)", corr, f.n,
             f.n * 8. / ((double)FRAMES / RATE) / 1000.);
    check(what, ok && got == FRAMES && title && strcmp(title, "a tone") == 0 && corr > 0.99);
    if (packets > 2 && ok) { vorbis_block_clear(&vb); vorbis_dsp_clear(&vd); }
    if (started) ogg_stream_clear(&os);
    ogg_sync_clear(&oy);
    vorbis_comment_clear(&vc); vorbis_info_clear(&vi);
    free(back); free(f.b);
  }
  free(x); free(x16);
  printf(failures ? "enctest: %d failed\n" : "enctest: all checks passed\n", failures);
  return failures != 0;
}
