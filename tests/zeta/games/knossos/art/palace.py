"""the owner's picture of Knossos (2050 x 767; the loading screen, 2026-12-16) adapted to the Spectrum's
256 x 96 (the loading screen's top half): shrunk, then each 8 x 8 cell its
two colours of the eight bright ones (the picture's are) that fit it best;
dithered (the error spread, Floyd-Steinberg at three quarters, within the
cell's two), or flat (each pixel the nearer: adapt(False)).
   python3 art/palace.py SOURCE.png knossos/palace.png"""
import sys
from PIL import Image
import numpy as np
src = Image.open(sys.argv[1]).convert('RGB')
small = np.asarray(src.resize((256, 96), Image.LANCZOS), dtype=float)
PAL = {}
for b, v in ((0, 0xD7), (1, 0xFF)):
    for c in range(8):
        PAL[(c, b)] = np.array([v if c & 2 else 0, v if c & 4 else 0, v if c & 1 else 0], float)
pairs = []
for p in range(8):                       # (bright only, as the picture is)
    for i in range(p, 8):
        pairs.append(((p, 1), (i, 1)))
def best_pair(cell):
    flat = cell.reshape(-1, 3); best = None
    for a, c in pairs:
        A, C = PAL[a], PAL[c]
        e = np.minimum(((flat - A) ** 2).sum(1), ((flat - C) ** 2).sum(1)).sum()
        if best is None or e < best[0]: best = (e, A, C)
    return best[1], best[2]
def adapt(dither):
    img = small.copy(); out = np.zeros_like(img)
    choice = [[best_pair(small[r*8:r*8+8, c*8:c*8+8]) for c in range(32)] for r in range(12)]
    for y in range(96):
        for x in range(256):
            A, C = choice[y // 8][x // 8]
            v = img[y, x]
            q = A if ((v - A) ** 2).sum() <= ((v - C) ** 2).sum() else C
            out[y, x] = q
            if dither:
                err = v - q
                for dx, dy, w in ((1, 0, 7), (-1, 1, 3), (0, 1, 5), (1, 1, 1)):
                    X, Y = x + dx, y + dy
                    if 0 <= X < 256 and Y < 96: img[Y, X] += err * w / 16 * 0.75
    return Image.fromarray(out.clip(0, 255).astype('uint8'))
# (the owner chose the dithered one: knossos/palace.png)
adapt(True).save(sys.argv[2] if len(sys.argv) > 2 else "palace.png")
