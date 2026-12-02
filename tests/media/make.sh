#!/bin/sh
# The media test files (doc/decisions/media.md, Testing): half a second of
# a tone each, at a frequency of its own, so that the recording of what
# the card played (tools/run-tests.sh, lane g) tells which played. Made on
# the host with FFmpeg; kept in git (small), made again only by hand:
#   tests/media/make.sh
set -eu
cd "$(dirname "$0")"
tone() {  # frequency, rate, output, codec options...
    hz=$1 rate=$2 out=$3; shift 3
    ffmpeg -v error -y -f lavfi -i "sine=frequency=$hz:sample_rate=$rate:duration=0.5" \
        -af volume=3 -ac 2 -map_metadata -1 -fflags +bitexact "$@" "$out"
}
tone 500 44100 tone-500.mp3 -c:a libmp3lame -b:a 96k
tone 560 44100 tone-560.ogg -c:a libvorbis -q:a 2
tone 620 48000 tone-620.opus -c:a libopus -b:a 48k
tone 740 44100 tone-740.flac -c:a flac
tone 800 44100 tone-800.m4a -c:a aac -b:a 96k
tone 1000 48000 tone-1000.webm -c:a libopus -b:a 48k
