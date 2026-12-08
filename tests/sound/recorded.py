#!/usr/bin/env python3
"""What the sound card played (QEMU's recording, a WAV file), checked:
the tones lane g plays, in their order, each long enough.

  recorded.py WAV ARCH        exit status 0 if all are there, else 1 and
                              what is missing

The recording of an emulated card runs up to 4% fast or slow on a loaded
host, unevenly (mynos-m1kl): a tone is taken within 5%. The order tells
apart those that are nearer than that allows (740 and 800 Hz)."""
import struct, sys

# (Hz, seconds): play's WAV files, 440 Hz at 11025 and 880 at 44100; 660
# through a shared ring at 48000; soundd's own tone; then the files of
# tests/media through mediad: MP3, Vorbis, Opus, FLAC, AAC, Opus in WebM
FILES = [(440, .5), (880, .4), (660, .4), (1320, .3),
         (500, .5), (560, .5), (620, .5), (740, .5), (800, .5), (1000, .5)]
VIDEO = [(1250, 1.)]                        # a video's sound (vtest)
PAGE = [(1100, .5), (1100, .5), (1500, .5)] # a page's Web Audio (ariadne --check-media)
STEP = .05

def samples(path):
    """the first channel and its rate (read by hand: QEMU, stopped, leaves
    the RIFF and data sizes at 0, which Python 3.14's wave refuses)"""
    b = open(path, "rb").read()
    if len(b) < 44: return [], 44100
    channels, rate = struct.unpack("<HI", b[22:28]); i = 12
    while i + 8 <= len(b) and b[i:i + 4] != b"data": i += 8 + struct.unpack("<I", b[i + 4:i + 8])[0]
    d = b[i + 8:]; d = d[:len(d) // (2 * channels) * 2 * channels]
    return struct.unpack("<%dh" % (len(d) // 2), d)[::channels], rate

def pitches(s, rate):
    """each window's frequency, between its first rise through 0 and its
    last; 0 if it is silent"""
    n = int(rate * STEP); out = []
    for i in range(0, len(s) - n, n):
        w = s[i:i + n]; f = 0
        if max(w) > 1000 and min(w) < -1000:
            up = [k + a / (a - b) for k, (a, b) in enumerate(zip(w, w[1:])) if a < 0 <= b]
            if len(up) > 2: f = (len(up) - 1) * rate / (up[-1] - up[0])
        out.append(f)
    return out

def missing(hz, tones):
    """the first of the tones that is not there after those before it, or
    None: at least half its windows, within its length and 0.3 s"""
    at = 0
    for f0, secs in tones:
        need, span = int(secs / STEP / 2), int((secs + .3) / STEP)
        near = [abs(f - f0) <= f0 * .05 for f in hz]
        while at < len(hz) and not (near[at] and sum(near[at:at + span]) >= need): at += 1
        if at >= len(hz): return f0
        end = at + span
        while not (end <= len(hz) and near[end - 1]): end -= 1
        at = end
    return None

if __name__ == "__main__":
    hz = pitches(*samples(sys.argv[1])); ok = True
    for what, tones in [("files", FILES), ("video", VIDEO)] + ([("page", PAGE)] if sys.argv[2] != "i386" else []):
        f = missing(hz, tones)
        if f: ok = False; print("sound: %s: no %d Hz in its turn in the recording" % (what, f), file=sys.stderr)
    sys.exit(0 if ok else 1)
