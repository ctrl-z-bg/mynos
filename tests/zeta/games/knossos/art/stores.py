# stores.py: the storeroom and Daedalus's shell (mynos-4zav.71, the owner's
# choice, 2026-12-18; all mine): the storeroom's seals, one above each of
# its four great jars (the palace's pithos), painted on the north wall as
# the dancers are (a dark frame, the clay, the seal pressed in, twice its
# size); a spiral shell on a stand; a scribe's clay tablet (an object);
# the HUD's: the tablet with each seal, the honey, the torch, the sword.
# Writes its blocks (blocks.txt: the shell before the painted ones, after
# the veils; the seals last, after the dancers),
# its object (objects.txt: tablet), knossos/tablet.txt (the HUD's tablet:
# its strips, its four seals, 20 tiles) and knossos/slot.txt (the honey,
# the torch, the sword, four blanks: 15 tiles):
#   python3 art/stores.py
import os
here = os.path.dirname(os.path.abspath(__file__)); kn = os.path.dirname(here)
# the seals, 5 across and 4 down (X: pressed in, dark on the jar)
SEALS = [["X...X", ".X.X.", ".X.X.", "X...X"],      # two strokes crossed
         ["XXXXX", "X...X", "X...X", "XXXXX"],      # a frame
         ["..X..", ".XXX.", "X.X.X", "..X.."],      # a sprig
         ["X.X.X", "X.X.X", "XXXXX", "..X.."]]      # a trident
def block(name):
    rows, on = [], False
    for l in open(os.path.join(kn, 'blocks.txt')):
        t = l.rstrip('\n')
        if t.startswith('block '): on = t.split()[1] == name; continue
        if on:
            if not t.strip(): break
            rows.append(t)
    return rows
# Poseidon's altar in the pool room (the owner's: Hermes's altar of
# art/blocks.py, its wings taken off, a trident engraved on its lit side):
# the trident cut dark into its lit face, upright
TRIDENT = ["X..X..X",
           "X..X..X",
           ".XXXXX.",
           "...X...",
           "...X...",
           "...X..."]
def sea_altar():
    # (art/blocks.py's altar(), without its wings, and wider, the owner's:
    # 20 across, its trident readable; its lit face plain, its moulding
    # left off: the trident's)
    g = [['.'] * 32 for _ in range(28)]
    cx, hw, ty, body = 15.5, 10, 14, 8
    hh = hw / 2
    for x in range(6, 26):
        d = abs(x + .5 - cx) / hw
        yt = int(round(ty - hh * (1 - d))); yn = int(round(ty + hh * (1 - d)))
        for y in range(yt, yn + 1):
            g[y][x] = 'X' if y in (yt, yn) or x in (6, 25) else '-'
        for y in range(yn + 1, yn + body + 1):
            k = y - yn
            edge = (y == yn + body) or x in (6, 25)
            if x < 16: g[y][x] = 'X'
            else: g[y][x] = 'X' if edge or k == 2 or y % 2 else '-'
    # the trident cut upright in the face's middle (rows 19 to 24 are on
    # the face in all seven columns; down its slant it was unreadable)
    for k, row in enumerate(TRIDENT):
        for i, c in enumerate(row):
            if c == 'X': g[19 + k][8 + i] = '-'
    return [''.join(r) for r in g]

# the crossed strokes drawn at the panel's size (the owner's, 2026-12-22:
# doubled from 5 x 4 its halves never met, a cleft, not the tablet's X)
PANEL_X = ["XX......XX",
           ".XX....XX.",
           "..XX..XX..",
           "...XXXX...",
           "...XXXX...",
           "..XX..XX..",
           ".XX....XX.",
           "XX......XX"]
def seal_panel(k):
    g = [['-'] * 16 for _ in range(12)]
    for y in range(1, 11):
        for x in range(1, 15): g[y][x] = 'X'
    if k == 0:
        for y, r in enumerate(PANEL_X):
            for x, c in enumerate(r):
                if c == 'X': g[2 + y][3 + x] = '-'
        return [''.join(r) for r in g]
    for y, r in enumerate(SEALS[k]):
        for x, c in enumerate(r):
            if c == 'X':
                for dy in (0, 1):
                    for dx in (0, 1): g[2 + 2 * y + dy][3 + 2 * x + dx] = '-'
    return [''.join(r) for r in g]
SHELL = [
    "................................",
    "................................",
    "................................",
    "................................",
    "................................",
    "................................",
    "................................",
    "............XXXXXX..............",
    "..........XX------XX............",
    ".........X--XXXXXX--X...........",
    "........X--X------X--X..........",
    "........X-X--XXXX--X-XX.........",
    "........X-X-X----X-X--XX........",
    ".........X-X-XX--X-X---XX.......",
    "..........X--XX-X--X-----X......",
    "...........XX--XX-X--XXXX.......",
    "...........XXXXXXXXXXXX.........",
    "..........XX----------XX........",
    "...........XXXXXXXXXXXX.........",
    ".............XX----XX...........",
    ".............XX----XX...........",
    "..............XXXXXX............",
    "............XXXXXXXXXX..........",
    "...........XX--------XX.........",
    "............XXXXXXXXXX..........",
    "................................",
    "................................",
    "................................",
]
TABLET = ["..XXXXXXXXXX..",
          ".X----------X.",
          "X--X-X--XX--XX",
          "X-----------X.",
          "X--XX-X-X---X.",
          ".XXXXXXXXXXXX."]
# the HUD's slot beside Hermes's caduceus (the owner's, 2026-12-22: the
# tablet larger and readable, a cell's gap from the caduceus, its corners
# chipped): a page-shaped tablet of bright red clay, 16 x 24, half a cell
# low (its top and bottom 4 lines in cells of their own, clay and black: the
# chips; its middle 16 x 16 clay and the seal, cyan, 12 x 12, drawn at that
# size); the honey, then Hecate's torch, in its middle 16 x 16 when the
# tablet is spent; the sword (the bronze one under a hero's bones), 8 x 24,
# a horned guard, where the tablet and the sword were (column 31, rows 6-8)
SEALS12 = [["XX........XX", "XXX......XXX", ".XXX....XXX.", "..XXX..XXX..",   # two strokes crossed
            "...XXXXXX...", "....XXXX....", "....XXXX....", "...XXXXXX...",
            "..XXX..XXX..", ".XXX....XXX.", "XXX......XXX", "XX........XX"],
           ["XXXXXXXXXXXX", "XXXXXXXXXXXX", "XX........XX", "XX........XX",   # a frame
            "XX..XXXX..XX", "XX..XXXX..XX", "XX..XXXX..XX", "XX..XXXX..XX",
            "XX........XX", "XX........XX", "XXXXXXXXXXXX", "XXXXXXXXXXXX"],
           [".....XX.....", "....XXXX....", ".....XX.....", ".X...XX...X.",   # a sprig
            ".XX..XX..XX.", "..XX.XX.XX..", "...XXXXXX...", ".X..XXXX..X.",
            ".XX..XX..XX.", "..XX.XX.XX..", "...XXXXXX...", ".....XX....."],
           ["XX...XX...XX", "XX...XX...XX", "XX...XX...XX", "XX...XX...XX",   # a trident
            "XX...XX...XX", "XXX..XX..XXX", ".XXXXXXXXXX.", "..XXXXXXXX..",
            ".....XX.....", ".....XX.....", ".....XX.....", ".....XX....."]]
HONEY16 = ["................", ".....YYYYYY.....", "....Y......Y....", ".....YYYYYY.....",
           "....YYYYYYYY....", "..YYYYYYYYYYYY..", ".YYYYYYYYYYYYYY.", ".YYYYYYYYYYYYYY.",
           "YYYYYYYYYYYYYYYY", "YYYYYYYYYYYYYYYY", "YYYYYYYYYYYYYYYY", ".YYYYYYYYYYYYYY.",
           ".YYYYYYYYYYYYYY.", "..YYYYYYYYYYYY..", "....YYYYYYYY....", "................"]
# (its cup and handle bronze, the flame red: the owner's, 2026-12-22)
TORCH16 = ["......R.........", ".....RR.........", ".....RRR..R.....", "....RRRR.RR.....",
           "...RRRRRRRR.....", "...RRRRRRRRR....", "....RRRRRRR.....", ".....RRRRR......",
           "....YYYYYYY.....", ".....YYYYY......", "......YYY.......", "......YYY.......",
           "......YYY.......", "......YYY.......", "......YYY.......", ".....YYYYY......"]
SWORD24 = ["...YY...", "...YY...", "..YYYY..", "..YYYY..", "..YYYY..", ".YYYYYY.",
           ".YYYYYY.", ".YYYYYY.", ".YYYYYY.", "..YYYY..", "..YYYY..", "..YYYY..",
           "..YYYY..", "..YYYY..", "Y..YY..Y", "YYYYYYYY", ".YYYYYY.", "...YY...",
           "...YY...", "...YY...", "...YY...", "..YYYY..", "..YYYY..", "........"]
def slab(k):            # the tablet, 16 x 24: D the clay, C the seal
    g = [['D'] * 16 for _ in range(24)]
    for y, x in [(0, 0), (0, 1), (1, 0), (0, 14), (0, 15), (1, 15),
                 (23, 0), (23, 1), (22, 0), (23, 14), (23, 15), (22, 15)]: g[y][x] = '.'
    for y, r in enumerate(SEALS12[k]):
        for x, ch in enumerate(r):
            if ch == 'X': g[6 + y][2 + x] = 'C'
    return g
def cells(g, x, y):     # the 8 x 8 cell at (x, y) of a picture
    return [''.join(g[y * 8 + r][x * 8:x * 8 + 8]) for r in range(8)]
def slot_tiles():
    """the slot's tiles, in the order game.zt counts them: the tablet's
    top strip (left, right), its bottom strip (left, right); each seal's
    middle (top left, top right, bottom left, bottom right); the honey's,
    the torch's; the sword's three, top to bottom; four blanks. Each strip cell its 4
    black lines and 4 of clay (the tablet half a cell low)"""
    g = slab(0)
    pad = [['.'] * 16 for _ in range(4)]
    top = pad + [list(r) for r in g[:4]]            # (the cells' rows: 4 black, then the tablet's first 4)
    bot = [list(r) for r in g[20:]] + pad
    t = [cells(top, 0, 0), cells(top, 1, 0), cells(bot, 0, 0), cells(bot, 1, 0)]
    for k in range(4):
        m = slab(k)[4:20]
        t += [cells(m, 0, 0), cells(m, 1, 0), cells(m, 0, 1), cells(m, 1, 1)]
    for pic in (HONEY16, TORCH16):
        t += [cells(pic, 0, 0), cells(pic, 1, 0), cells(pic, 0, 1), cells(pic, 1, 1)]
    t += [SWORD24[0:8], SWORD24[8:16], SWORD24[16:24]]
    t += [['.' * 8] * 8] * 4                        # (blanks: the slot empty, its strips gone with the tablet)
    return t
def main():
    shell = '\n'.join(['block shell inset 3'] + SHELL + ['', 'block altar_sea inset 1'] + sea_altar() + ['']) + '\n'
    seals = '\n'.join(sum([['block seal_%d face ashlar left' % k] + seal_panel(k) + [''] for k in range(4)], [])) + '\n'
    p = os.path.join(kn, 'blocks.txt'); s = open(p).read()
    head = "; Daedalus's shell, Poseidon's altar (art/stores.py)\n"
    old = "; the storeroom's jars and Daedalus's shell (art/stores.py)\n"
    old2 = "; Daedalus's shell (art/stores.py)\n"
    if old in s: head_at = old
    elif old2 in s: head_at = old2
    elif head in s: head_at = head
    else: head_at = None
    crack = "; the escape's cracked slab (art/cracked.py)\n"   # (after the shell and the altar, kept)
    j = s.index(crack) if crack in s else s.index('block fresco_tl face ashlar left')
    if head_at: s = s[:s.index(head_at)] + head + shell + s[j:]
    else: s = s[:j] + head + shell + s[j:]
    tail = "; the storeroom's seals, on the north wall above its jars (art/stores.py)\n"
    rest = ''                               # (a section after the seals, another script's: kept after them)
    if tail in s:
        i = s.index(tail); k = s.find('\n; ', i + 1)
        if k >= 0: rest = s[k + 1:]
        s = s[:i]
    s = s.rstrip('\n') + '\n\n' + tail + seals + ('\n' + rest if rest else '')
    open(p, 'w').write(s)
    p = os.path.join(kn, 'objects.txt'); s = open(p).read()
    obj = "; a scribe's clay tablet on the floor (art/stores.py)\nobject tablet foot 8\n" + '\n'.join(TABLET) + '\n'
    if 'object tablet foot 8' in s:
        i = s.index("; a scribe's clay tablet on the floor"); j = s.find('\n\n', i)
        j = len(s) if j < 0 else j + 1
        s = s[:i] + obj + s[j:]
    else:
        s = s.rstrip('\n') + '\n\n' + obj
    open(p, 'w').write(s)
    t = slot_tiles()                    # (two sets, a data bank each: no bank had room for one)
    for name, part in (('tablet.txt', t[:20]), ('slot.txt', t[20:])):
        with open(os.path.join(kn, name), 'w') as f:
            for y in range(8): f.write(' '.join(c[y] for c in part) + '\n')
main()
