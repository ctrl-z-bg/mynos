#!/bin/sh
# h264-sums: which decoder is right? mediatool's checksums of an H.264
# file's pictures (MEDIATOOL_CHECK=1 MEDIATOOL_SUMS=1: "sum: N HARDWARE
# OPENH264" lines, from a MyNOS machine) against FFmpeg's:
#
#   tests/media/h264-sums.sh FILE.mp4 LOG
#   tests/media/h264-sums.sh FILE.mp4      FFmpeg's pictures together, one
#                                          sum (mediatool's "together")
set -eu
d=$(mktemp -d "${TMPDIR:-/var/tmp}/h264sums.XXXXXX")
cat > "$d/sum.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
int main(int c, char ** v) { size_t n = (size_t)atol(v[1]), i; int k = 0; unsigned long long w = 0xcbf29ce484222325ull; unsigned char * b = malloc(n); (void)c;
  while (fread(b, 1, n, stdin) == n) { unsigned long long f = 0xcbf29ce484222325ull; for (i = 0; i < n; i++) f = (f ^ b[i]) * 0x100000001b3ull; printf("%d %016llx\n", k++, f); w = (w ^ f) * 0x100000001b3ull; } printf("together %016llx\n", w); return 0; }
C
cc -O2 -o "$d/sum" "$d/sum.c"
wh=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0 "$1" | tr ',' ' ')
set -- "$1" "${2:-}" $wh
ffmpeg -v error -i "$1" -map 0:v:0 -fps_mode passthrough -pix_fmt yuv420p -f rawvideo - | "$d/sum" $(( $3 * $4 * 3 / 2 )) > "$d/ref"
if [ -z "$2" ]; then
  sed -n 's/^together //p' "$d/ref"
  rm -f "$d/sum.c" "$d/sum" "$d/ref"; rmdir "$d"; exit 0
fi
tr -d '\r' < "$2" | awk -v ref="$d/ref" 'BEGIN { while ((getline l < ref) > 0) { split(l, a, " "); if (a[1] != "together") { r[a[1]] = a[2]; n++ } } }
  $1 == "sum:" { k++; if (r[$2] == $3) h++; if (r[$2] == $4) s++ }
  END { printf "%d pictures of %d: the hardware'"'"'s right %d, openh264'"'"'s right %d\n", k, n, h, s; exit !(k == n && h == n) }' && r=0 || r=1
rm -f "$d/sum.c" "$d/sum" "$d/ref"; rmdir "$d"
exit $r
