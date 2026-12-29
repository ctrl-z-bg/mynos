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
 * h264parse-test: h264parse.c on the host, over an H.264 stream in
 * Annex B with an access unit delimiter before each access unit (FFmpeg:
 * -c:v copy -bsf:v h264_mp4toannexb,h264_metadata=aud=insert):
 *
 *   h264parse-test FILE.h264
 *
 * prints each parameter set's and slice header's syntax elements as
 * "name = value", each NAL unit's from its forbidden_zero_bit on
 * (tests/media/h264parse-check.py compares them with FFmpeg's
 * trace_headers), and for each picture a line
 *
 *   pic N idr I ref R fn F poc T B mmco5 M gap G l0 A l1 B types X refs fi:top:bottom[:L][:X] ...
 *
 * (its reference frames before it is decoded: short-term newest first,
 * then long-term, L; X a frame of a gap), and after a reference picture
 * "dpb N ..." the same after its marking. Exit 1 at the first error.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "h264parse.h"

static void tr(void * cookie, const char * name, long long v)
{
  (void)cookie;
  printf("  %s = %lld\n", name, v);
}

int main(int argc, char ** argv)
{
  FILE * f;
  unsigned char * b;
  long n;
  size_t at = 0, st, len, au_start = 0;
  static struct h264_parser p;
  struct h264_picture pic;
  int count = 0, first = 1;
  if (argc != 2) { fprintf(stderr, "usage: h264parse-test FILE.h264\n"); return 2; }
  if (!(f = fopen(argv[1], "rb"))) { perror(argv[1]); return 2; }
  fseek(f, 0, SEEK_END);
  n = ftell(f);
  fseek(f, 0, SEEK_SET);
  b = malloc((size_t)n + 1);
  if (!b || fread(b, 1, (size_t)n, f) != (size_t)n) { fprintf(stderr, "h264parse-test: not read\n"); return 2; }
  fclose(f);
  h264_parser_init(&p);
  p.trace = tr;
  /* the access units: from one delimiter (type 9) to the next */
  for (;;) {
    int more = h264_next_nal(b, (size_t)n, &at, &st, &len);
    int aud = more && len > 0 && (b[st] & 31) == 9;
    size_t end = more ? st - 3 : (size_t)n;
    if (!more || aud) {
      if (!first) {
        int r = h264_parse_au(&p, b + au_start, end - au_start, &pic);
        if (r < 0) { printf("error at access unit %d: %s\n", count, p.error); return 1; }
        if (r > 0) {
          int i;
          printf("pic %d idr %d ref %d fn %d poc %d %d mmco5 %d gap %d l0 %d l1 %d types %x refs", count, pic.idr,
                 pic.reference, pic.first.frame_num, pic.poc_top, pic.poc_bottom, pic.mmco5, pic.gap_frames,
                 pic.num_ref_idx_l0_active_minus1, pic.num_ref_idx_l1_active_minus1, pic.slice_types);
          for (i = 0; i < pic.nrefs; i++)
            printf(" %d:%d:%d%s%s", pic.refs[i].frame_idx, pic.refs[i].poc_top, pic.refs[i].poc_bottom,
                   pic.refs[i].long_term ? ":L" : "", pic.refs[i].non_existing ? ":X" : "");
          printf("\n");
          if (pic.reference) {                    /* (the references after its marking) */
            struct h264_ref r[H264_MAX_REFS];
            int k = h264_references(&p, r);
            printf("dpb %d", count);
            for (i = 0; i < k; i++)
              printf(" %d:%d:%d%s%s", r[i].frame_idx, r[i].poc_top, r[i].poc_bottom, r[i].long_term ? ":L" : "",
                     r[i].non_existing ? ":X" : "");
            printf("\n");
          }
          count++;
        }
      }
      first = 0;
      au_start = more ? st - 3 : (size_t)n;
      if (!more) break;
    }
  }
  printf("pictures %d\n", count);
  return 0;
}
