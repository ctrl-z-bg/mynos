"""Who is talking to whom: a window that shows, live, which programs of
MyNOS call which services (mynos-r0g0.6, the RFC's example; the manual,
chapter 26).

    python3.13 -m mynos.talkers [SECONDS]

Each second the kernel's recorder (mynos.trace) records the machine; the
calls rebuilt from it are counted by caller and service; each process is
one node, named by the service it registered (displayd is "display"),
else by its program; a line between two that talked, as thick as they
talked, fading when they stop. An administrator sees every program's
calls, another user their own. The recorder is one for the machine:
while this runs, `trace` finds it busy (or, an administrator's, takes it
from a user's). Close the window, or Esc, to end it; SECONDS, to end by
itself (and print what it saw).
"""

import math
import os
import sys
import time

import mynos

W, H = 640, 480
BACK, NODE, TEXT, LINE = 0x102030, 0x3FA34D, 0xFFFFFF, 0xFFB000

# A 5 x 7 font: each glyph 7 rows of 5 bits (the leftmost the highest)
FONT = {
    "a": "0e11111f111111", "b": "1e11111e11111e", "c": "0e11101010110e", "d": "1e11111111111e",
    "e": "1f10101e10101f", "f": "1f10101e101010", "g": "0f10101713110f", "h": "1111111f111111",
    "i": "0e04040404040e", "j": "0702020202120c", "k": "11121418141211", "l": "1010101010101f",
    "m": "111b1515111111", "n": "11191513111111", "o": "0e11111111110e", "p": "1e11111e101010",
    "q": "0e111111150d0e", "r": "1e11111e141211", "s": "0f10100e01011e", "t": "1f040404040404",
    "u": "1111111111110e", "v": "11111111110a04", "w": "11111115151b11", "x": "11110a040a1111",
    "y": "11110a04040404", "z": "1f01020408101f", "0": "0e11131519110e", "1": "040c040404040e",
    "2": "0e11010204081f", "3": "1f02040201110e", "4": "02060a121f0202", "5": "1f101e0101110e",
    "6": "060810101e110e", "7": "1f010204080808", "8": "0e11110e11110e", "9": "0e11110f01020c",
    "(": "02040808080402", ")": "08040202020408", "-": "0000001f000000", "_": "0000000000001f",
    ".": "0000000000000c", "/": "01010204081010", ":": "000c0c000c0c00", " ": "00000000000000",
    "?": "0e110102040004", ">": "08040201020408", "<": "02040810080402", "=": "00001f001f0000",
    ",": "0000000000040c", "@": "0e11170d17100e", "#": "0a0a1f0a1f0a0a", "+": "0004041f040400",
}


def text(w, x, y, s, colour=TEXT):
    """Write s at (x, y) in the window's pixels, 6 pixels a character."""
    for ch in s.lower():
        rows = FONT.get(ch, FONT["?"])
        for r in range(7):
            bits = int(rows[2 * r:2 * r + 2], 16)
            for c in range(5):
                if bits & (16 >> c):
                    px(w, x + c, y + r, colour)
        x += 6


def px(w, x, y, colour):
    if 0 <= x < w.width and 0 <= y < w.height:
        i = (y * w.width + x) * 4
        w.pixels[i:i + 3] = bytes((colour & 255, (colour >> 8) & 255, (colour >> 16) & 255))


def line(w, x0, y0, x1, y1, colour, thick=1):
    """A line, thick pixels wide (Bresenham's, repeated)."""
    dx, dy = abs(x1 - x0), -abs(y1 - y0)
    sx, sy = (1 if x0 < x1 else -1), (1 if y0 < y1 else -1)
    err, x, y = dx + dy, x0, y0
    while True:
        for k in range(-(thick // 2), thick - thick // 2):
            if dx > -dy:
                px(w, x, y + k, colour)
            else:
                px(w, x + k, y, colour)
        if x == x1 and y == y1:
            return
        e2 = 2 * err
        if e2 >= dy:
            err += dy
            x += sx
        if e2 <= dx:
            err += dx
            y += sy


def dim(colour, f):
    """colour, f of its brightness (0 to 1) over the background."""
    out = 0
    for s in (16, 8, 0):
        a, b = (colour >> s) & 255, (BACK >> s) & 255
        out |= int(b + (a - b) * f) << s
    return out





def main(seconds=None):
    me = os.getpid()
    links = {}            # (caller's pid, server's pid) -> recent weight
    names = {}            # pid -> its name (the service it registered, or its program)
    t0 = time.time()
    seen = set()
    with mynos.window("Who talks to whom", W, H) as w:
        while seconds is None or time.time() - t0 < seconds:
            with mynos.trace() as t:
                e = w.next_event(1.0)       # (a second of the machine, and our window's event)
            if e is not None and (e.kind == "close" or (e.kind == "key" and e.key == "\x1b")):
                break
            for k in links:
                links[k] *= 0.6             # (what stopped fades)
            for c in t.calls():
                if c.client_pid == me or c.service_pid == me:
                    continue                # (not our own calls: the window, the recorder)
                k = (c.client_pid, c.service_pid)
                for p in k:                 # (one node a process: displayd is "display")
                    names[p] = t.label(p)
                links[k] = links.get(k, 0) + 1
                seen.add((names[c.client_pid], names[c.service_pid]))
            links = {k: v for k, v in links.items() if v > 0.05}
            pids = sorted({p for k in links for p in k}, key=lambda p: names.get(p, "?"))
            w.fill(BACK)
            text(w, 10, 8, "who talks to whom: %d processes, %d links" % (len(pids), len(links)))
            cx, cy, r = W // 2, H // 2 + 10, min(W, H) // 2 - 50
            at = {}
            for i, p in enumerate(pids):
                a = 2 * math.pi * i / max(1, len(pids)) - math.pi / 2
                at[p] = (int(cx + r * math.cos(a)), int(cy + r * math.sin(a)))
            top = max(links.values(), default=1)
            for (a, b), v in links.items():
                (x0, y0), (x1, y1) = at[a], at[b]
                line(w, x0, y0, x1, y1, dim(LINE, 0.35 + 0.65 * min(1, v / top)), 1 + int(4 * v / top))
            for p, (x, y) in at.items():
                n = names.get(p, "?")
                w.fill(NODE, (x - 4, y - 4, 9, 9))
                text(w, x + 8 if x >= cx else x - 8 - 6 * len(n), y - 3, n)
            w.show()
    return seen


if __name__ == "__main__":
    s = float(sys.argv[1]) if len(sys.argv) > 1 else None
    seen = main(s)
    if s is not None:
        print("talkers: %d links seen: %s" % (len(seen), " ".join("%s->%s" % k for k in sorted(seen))[:600]), flush=True)
