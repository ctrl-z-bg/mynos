#!/bin/sh
# The hardware round's H.264 clips for the Radeon Palm's UVD and Intel's
# media engine (mynos-rawl.2, .6):
# made with ffmpeg and libx264 (aleforce2 has them), into a folder that
# tools/make-usb-pc.sh puts on a round's stick (UVD_CLIPS, tmp/uvd-clips
# by default: /home/user/uvd):
#
#   tests/hwround/uvd-clips.sh [DIR]
#
# 720p, 5 s, 30 frames a second, FFmpeg's moving test picture (testsrc2):
#   high.mp4   High, B-frames (3, a pyramid), 4 references, weighted P
#   main.mp4   Main (CABAC, B-frames, no 8x8 transform)
#   base.mp4   Constrained Baseline (CAVLC, no B-frames: POC type 2)
#   cqm.mp4    High with the standard's default matrices sent (scaling
#              lists in the SPS: their order in the UVD's message)
#   play.mp4   High, 30 s: played through mediad and the UVD in Orpheus,
#              for mediad's and displayd's frame times
# The clips are ours (FFmpeg's test source): nothing of another's.
set -eu
dir=${1:-tmp/uvd-clips}
mkdir -p "$dir"
src="-f lavfi -i testsrc2=size=1280x720:rate=30"
enc() {
  n=$1; t=$2; shift 2
  ffmpeg -hide_banner -loglevel error -y $src -t "$t" -c:v libx264 -pix_fmt yuv420p -movflags +faststart "$@" "$dir/$n.mp4"
}
enc high 5 -profile:v high -preset medium -bf 3 -refs 4 -x264-params b-pyramid=normal:weightp=2
enc main 5 -profile:v main -preset medium
enc base 5 -profile:v baseline -preset medium
enc cqm 5 -profile:v high -preset medium -x264-params cqm=jvt
enc play 30 -profile:v high -preset medium -b:v 3M
# (FFmpeg's pictures of each, one checksum: the round's reference)
here=$(cd "$(dirname "$0")" && pwd)
for c in high main base cqm; do "$here/../media/h264-sums.sh" "$dir/$c.mp4" > "$dir/$c.sum"; done
ls -l "$dir"
