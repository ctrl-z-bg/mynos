# vase.py: the duel's vase frame's data (mynos-4zav.30), for fight.zt's
# vase_frame: its sides' dithered black glaze, ( on the left and ) on the
# right: close to the sides along the fight (B_MID pixels in), sweeping
# in steeply at the top and the foot (B_END, 3 cells), as a pot's
# shoulder and foot; a quarter of it (the top left: columns 0-1, lines
# 0-95, then columns 2-3 of lines 0-31, the deeper part's; the others
# mirrored), and each column's sag (the bands and the floor lower toward
# the middle). Prints them as fight.zt has them:  python3 art/vase.py
B8 = [[0, 32, 8, 40, 2, 34, 10, 42], [48, 16, 56, 24, 50, 18, 58, 26],
      [12, 44, 4, 36, 14, 46, 6, 38], [60, 28, 52, 20, 62, 30, 54, 22],
      [3, 35, 11, 43, 1, 33, 9, 41], [51, 19, 59, 27, 49, 17, 57, 25],
      [15, 47, 7, 39, 13, 45, 5, 37], [63, 31, 55, 23, 61, 29, 53, 21]]
B_MID, B_END, FADE = 3, 21, 8          # its edge 3 pixels in at the middle, 21 at the top; 8 to fade
POW = 6                                 # (flat along the fight, steep at the ends)
SAG = 4                                 # the middle's sag, in pixels

def byte(y, col):
    t = abs(y + 0.5 - 96) / 96
    b = B_MID + (B_END - B_MID) * t ** POW
    v = 0
    for k in range(8):
        x = 8 * col + k
        p = max(0.0, min(1.0, (b - x) / FADE + 0.5))
        if (B8[y & 7][x & 7] + 0.5) / 64 < p: v |= 0x80 >> k
    return v

def quarter():
    q = [byte(y, col) for y in range(96) for col in range(2)]
    deep = [byte(y, col) for y in range(32) for col in (2, 3)]
    assert all(byte(y, col) == 0 for y in range(32, 96) for col in (2, 3)), 'deeper than 2 cells past line 31'
    assert all(byte(y, col) == 0 for y in range(96) for col in (4, 5)), 'deeper than 4 cells'
    return q + deep

def sag():
    # by pairs of columns (the key's motifs, the horns: two cells, moved whole)
    pair = [round(SAG * (1 - ((16 * p + 8 - 128) / 128) ** 2)) for p in range(16)]
    return [pair[c // 2] for c in range(32)]

def rows(vals, per=16):
    return '\n'.join('        db ' + ','.join(str(v) for v in vals[i:i + per]) for i in range(0, len(vals), per))

if __name__ == '__main__':
    print('; the arc, a quarter (lines 0-95, columns 0 and 1; lines 0-31, columns 2 and 3)')
    print(rows(quarter()))
    print('; the sag, each column')
    print(rows(sag()))
