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
# a live stream's chain (RFC 3533, 4; Icecast's): three Vorbis links, one
# after the other, each its own serial number; played through as a live
# stream (MEDIATOOL_LIVE), the tone their average, 550 Hz
for hz in 440 550 660; do
    tone $hz 44100 link-$hz.ogg -c:a libvorbis -q:a 2 -serial_offset $hz
done
cat link-440.ogg link-550.ogg link-660.ogg > tone-chain.ogg
rm link-440.ogg link-550.ogg link-660.ogg
# videos (V1): a second of solid colours, a quarter of a second each (red,
# green, blue, white; 12 frames a second, 160x120: mediatool names each
# run's colour and time), with a tone of their own (Opus)
video() {  # frequency, output, codec options...
    hz=$1 out=$2; shift 2
    ffmpeg -v error -y \
        -f lavfi -i "color=c=red:s=160x120:r=12:d=0.25" -f lavfi -i "color=c=lime:s=160x120:r=12:d=0.25" \
        -f lavfi -i "color=c=blue:s=160x120:r=12:d=0.25" -f lavfi -i "color=c=white:s=160x120:r=12:d=0.25" \
        -f lavfi -i "sine=frequency=$hz:sample_rate=48000:duration=1" \
        -filter_complex "[0:v][1:v][2:v][3:v]concat=n=4:v=1:a=0,format=yuv420p[v]" -map "[v]" -map 4:a \
        -af volume=3 -ac 2 -c:a libopus -b:a 48k -map_metadata -1 -fflags +bitexact "$@" "$out"
}
video 1250 video-vp9.webm -c:v libvpx-vp9 -b:v 100k -g 6
video 1750 video-vp8.webm -c:v libvpx -b:v 100k -g 6
video 2000 video-av1.webm -c:v libaom-av1 -b:v 100k -g 6 -cpu-used 8 -row-mt 0
# H.264 (High, B-frames: reordered) and AAC in MP4
video 2250 video-h264.mp4 -c:v libx264 -profile:v high -bf 2 -g 6 -c:a aac -b:a 64k -movflags +faststart
# Media Source Extensions (V2): each track a stream of its own, as
# streaming players fetch them: fragmented MP4 (a fragment at each key
# frame) and WebM, remuxed from the videos above
frag="-movflags frag_keyframe+empty_moov+default_base_moof -fflags +bitexact -map_metadata -1"
ffmpeg -v error -y -i video-h264.mp4 -map 0:v -c copy $frag mse-h264.mp4
ffmpeg -v error -y -i video-h264.mp4 -map 0:a -c copy $frag mse-aac.mp4
ffmpeg -v error -y -i video-av1.webm -map 0:v -c copy $frag mse-av1.mp4
ffmpeg -v error -y -i video-av1.webm -map 0:a -c copy $frag mse-opus.mp4
ffmpeg -v error -y -i video-vp9.webm -map 0:v -c copy -fflags +bitexact -map_metadata -1 -dash 1 mse-vp9.webm
ffmpeg -v error -y -i video-vp9.webm -map 0:a -c copy -fflags +bitexact -map_metadata -1 -dash 1 mse-opus.webm
# Tags (Orpheus 2): a quarter of a second each, its title, artist and
# album as each format writes them (ID3v2.3's UTF-16 for MP3, Vorbis
# comments in Ogg, Opus and FLAC, MP4's ilst, Matroska's Tags, WAV's
# LIST INFO)
tagged() {  # output, codec options...
    out=$1; shift
    ffmpeg -v error -y -f lavfi -i "sine=frequency=660:sample_rate=44100:duration=0.25" -ac 2 \
        -metadata title="Orfeo ed Euridice" -metadata artist="Gluck à Vienne" -metadata album="Opere" \
        -fflags +bitexact "$@" "$out"
}
tagged tags.mp3 -c:a libmp3lame -b:a 64k -id3v2_version 3
tagged tags.ogg -c:a libvorbis -q:a 2
tagged tags.opus -c:a libopus -b:a 32k
tagged tags.flac
tagged tags.m4a -c:a aac -b:a 64k
tagged tags.webm -c:a libopus -b:a 32k
tagged tags.wav
