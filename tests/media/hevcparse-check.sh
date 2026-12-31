#!/bin/sh
# hevcparse-check: services/media/hevcparse.c against FFmpeg, on a PC with
# a GPU that decodes HEVC through VA-API (its headers and libva installed):
#
#   tests/media/hevcparse-check.sh FILE.bit ...
#
# Each stream decoded by the GPU from hevcparse's output (hevcparse-va.c)
# and by FFmpeg, their pictures compared, all of them, in their order. Of
# the conformance streams four differ though right (RPS_D_ericsson_5 and _6,
# NUT_A_ericsson_4 and _5: FFmpeg leaves pictures out; all of ours match the
# checksums in the streams). VACFLAGS: where VA's headers are.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
cc -O1 -g -fsanitize=address,undefined ${VACFLAGS:-} -o "$t/va" "$here/hevcparse-va.c" "$here/../../services/media/hevcparse.c" ${VALIBS:--lva -lva-drm}
export ASAN_OPTIONS=detect_leaks=0
bad=0
for f; do
    n=$(basename "$f")
    d=$(ffprobe -v error -select_streams v:0 -show_entries stream=pix_fmt -of csv=p=0 "$f" 2>/dev/null | head -1)
    case $d in yuv420p | yuvj420p) p=nv12 ;; yuv420p10le) p=p010le ;; *) echo "--   $n $d"; continue ;; esac
    a=$(ffmpeg -v quiet -i "$f" -fps_mode passthrough -pix_fmt $p -f rawvideo - | md5sum)
    b=$("$t/va" "$f" 2> "$t/log" | md5sum)
    if [ "$a" = "$b" ]; then echo "ok   $n"; else echo "DIFF $n $(tail -1 "$t/log")"; bad=1; fi
done
rm -f "$t/va" "$t/log"; rmdir "$t"
exit $bad
