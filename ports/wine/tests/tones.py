#!/usr/bin/env python3
"""Tones in a WAV file, checked (mynos-m3mx.35, ports/wine/check-sound.sh):
QEMU's recording of the sound card, or a recording a Windows program made.

  tones.py WAV LEFT:RIGHT:SECONDS ...

Each LEFT:RIGHT:SECONDS is a tone expected, in this order: the left
channel's frequency and the right's (0: silent), heard at least SECONDS
without a break. Within each, no dropout: no run of near-silence longer
than 3 ms on a channel that has the tone (a ring that ran dry). Prints the
tones found, then "tones: ok" (exit 0), or "tones: FAIL ..." (exit 1).
A frequency is taken within 5%: an emulated card's recording runs up to 4%
off on a loaded host (mynos-m1kl)."""
import struct, sys

STEP = .05                      # the windows' length, seconds

def read(path):
    """each channel's samples (16-bit) and the rate; read by hand: QEMU,
    stopped, leaves the RIFF and data sizes at 0"""
    b = open(path, "rb").read()
    if len(b) < 44: return [[], []], 44100
    channels, rate = struct.unpack("<HI", b[22:28])
    i = 12
    while i + 8 <= len(b) and b[i:i + 4] != b"data": i += 8 + struct.unpack("<I", b[i + 4:i + 8])[0]
    d = b[i + 8:]; d = d[:len(d) // (2 * channels) * 2 * channels]
    s = struct.unpack("<%dh" % (len(d) // 2), d)
    return [s[c::channels] for c in range(min(channels, 2))] + ([s] if channels == 1 else []), rate

def pitch(w, rate):
    """a window's frequency, between its first rise through 0 and its last; 0 if silent"""
    if max(w) < 1000 or min(w) > -1000: return 0
    up = [k + a / (a - b) for k, (a, b) in enumerate(zip(w, w[1:])) if a < 0 <= b]
    return (len(up) - 1) * rate / (up[-1] - up[0]) if len(up) > 2 else 0

def near(f, want):
    return (f == 0) if want == 0 else abs(f - want) <= want * .05

def dropouts(s, a, b, rate):
    """runs of near-silence longer than 3 ms in s[a:b]"""
    longest = int(rate * .003); out = []; run = 0
    for k in range(a, b):
        if abs(s[k]) < 200: run += 1
        else:
            if run > longest: out.append(((k - run) / rate, run / rate))
            run = 0
    return out

def main():
    chans, rate = read(sys.argv[1]); left, right = chans[0], chans[1]
    want = [tuple(float(x) for x in a.split(":")) for a in sys.argv[2:]]
    n = int(rate * STEP)
    wins = [(pitch(left[i:i + n], rate), pitch(right[i:i + n], rate)) for i in range(0, len(left) - n, n)]
    # the tones: runs of windows alike
    runs = []
    for k, (fl, fr) in enumerate(wins):
        if runs and abs(runs[-1][2] - fl) <= max(fl, 1) * .05 and abs(runs[-1][3] - fr) <= max(fr, 1) * .05:
            runs[-1][1] = k + 1
        else:
            runs.append([k, k + 1, fl, fr])
    found = [r for r in runs if (r[2] or r[3]) and (r[1] - r[0]) * STEP >= .2]
    for r in found:
        print("tones: %.2f s: %4.0f Hz left, %4.0f Hz right, %.2f s" % (r[0] * STEP, r[2], r[3], (r[1] - r[0]) * STEP))
    bad = []; at = 0
    for wl, wr, secs in want:
        while at < len(found) and not (near(found[at][2], wl) and near(found[at][3], wr) and (found[at][1] - found[at][0]) * STEP >= secs):
            at += 1
        if at == len(found):
            bad.append("no %g/%g Hz for %g s" % (wl, wr, secs)); break
        r = found[at]; at += 1
        # (the first and last windows aside: the tone's start and end)
        a, b = (r[0] + 1) * n, (r[1] - 1) * n
        for name, s, w in (("left", left, wl), ("right", right, wr)):
            if w:
                for t, d in dropouts(s, a, b, rate):
                    bad.append("%g Hz %s: %.1f ms of silence at %.2f s" % (w, name, d * 1000, t))
    print("tones: ok" if not bad else "tones: FAIL " + "; ".join(bad[:6]))
    return 0 if not bad else 1

if __name__ == "__main__":
    sys.exit(main())
