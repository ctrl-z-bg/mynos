#!/bin/sh
# intel-avc-pc: the H.264 decoder for Intel's media engine (services/gpud/
# intel_avc.c) against FFmpeg, on a Linux PC with a Gen9 Intel GPU:
#
#   tests/gpu/intel-avc-pc.sh [-d /dev/dri/renderD128] FILE.264 ...
#
# Every picture compared. "--": not for this engine (interlaced, 4:2:2...),
# as the decoder said. One stream at a time, nothing large in memory or in
# /tmp. It stops at the first hang of the engine.
set -u
here=$(cd "$(dirname "$0")" && pwd)
dev=/dev/dri/renderD128
[ "$1" = -d ] && { dev=$2; shift 2; }
t=$(mktemp -d)
cc -O1 -g -fsanitize=address,undefined -Wall -Wextra -o "$t/pc" "$here/intel-avc-pc.c" "$here/../../services/gpud/intel_avc.c" "$here/../../services/media/h264parse.c" || exit 2
export ASAN_OPTIONS=detect_leaks=0
bad=0
for f; do
    n=$(basename "$f")
    b=$( { "$t/pc" "$dev" "$f" 2> "$t/log"; echo $? > "$t/r"; } | md5sum); r=$(cat "$t/r")
    [ $r = 3 ] && { echo "HUNG $n $(tail -1 "$t/log")"; bad=1; break; }
    [ $r -gt 1 ] && { echo "FAIL $n $(tail -1 "$t/log")"; bad=1; continue; }
    if [ $r = 1 ]; then echo "--   $n $(tail -1 "$t/log")"; continue; fi
    a=$(ffmpeg -v quiet -flags +output_corrupt -i "$f" -fps_mode passthrough -pix_fmt nv12 -f rawvideo - | md5sum)
    if [ "$a" = "$b" ]; then echo "ok   $n $(tail -1 "$t/log")"; else echo "DIFF $n $(tail -1 "$t/log")"; bad=1; fi
done
rm -f "$t/pc" "$t/log" "$t/r"; rmdir "$t"
exit $bad
