# stores.py: the storeroom and Daedalus's shell (mynos-4zav.71, the owner's
# choice, 2026-12-18; all mine): the storeroom's seals, one above each of
# its four great jars (the palace's pithos), painted on the north wall as
# the dancers are (a dark frame, the clay, the seal pressed in, twice its
# size); a spiral shell on a stand; a scribe's clay tablet (an object);
# the HUD's icons (a tile each): the tablet with each seal, clay red; the
# honey, gold.
# Writes its blocks (blocks.txt: the shell before the painted ones, after
# the veils; the seals last, after the dancers),
# its object (objects.txt: tablet) and knossos/seals.txt (tiles, 8 x 8):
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

def seal_panel(k):
    g = [['-'] * 16 for _ in range(12)]
    for y in range(1, 11):
        for x in range(1, 15): g[y][x] = 'X'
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
# the HUD's icons, one tile each (8 x 8): the tablet, a clay frame round
# its seal at the jars' size; the honey, a small jar
# the tablet, the HUD's (the owner's): a slab of dark red clay, its seal
# cut in cyan, a pixel of clay round it (the tile's paper its most
# frequent colour: D the clay, C the seal)
TABLET_SEALS = [["......", "C....C", ".C..C.", "..CC..", ".C..C.", "C....C"],
                ["CCCCCC", "C....C", "C.CC.C", "C.CC.C", "C....C", "CCCCCC"],
                ["..CC..", ".CCCC.", "C.CC.C", "..CC..", "..CC..", "..CC.."],
                ["C.CC.C", "C.CC.C", "CCCCCC", ".CCCC.", "..CC..", "..CC.."]]
def icon_tablet(k):
    g = [['D'] * 8 for _ in range(8)]
    for y, r in enumerate(TABLET_SEALS[k]):
        for x, ch in enumerate(r):
            if ch == 'C': g[1 + y][1 + x] = 'C'
    return g
def icon_honey(c='Y'):
    rows = ["..YYYY..",
            ".Y....Y.",
            "..YYYY..",
            ".YYYYYY.",
            "YYYYYYYY",
            "YYYYYYYY",
            ".YYYYYY.",
            "..YYYY.."]
    return [list(r.replace('Y', c)) for r in rows]
# the sword found under a hero's bones (mynos-4zav.72): a bronze blade,
# point up, its hilt and pommel, one tile
def icon_sword(c='Y'):
    # (the owner's: bolder; diagonal, as an 8 x 8 sword reads: upright, a cross)
    rows = ["......YY",
            ".....YYY",
            "....YYY.",
            "Y..YYY..",
            ".YYYY...",
            "..YY....",
            ".YY.Y...",
            "YY......"]
    return [list(r.replace('Y', c)) for r in rows]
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
    icons = [icon_tablet(k) for k in range(4)] + [icon_honey(), icon_sword()]
    with open(os.path.join(kn, 'seals.txt'), 'w') as f:
        for y in range(8): f.write(' '.join(''.join(ic[y]) for ic in icons) + '\n')
main()
