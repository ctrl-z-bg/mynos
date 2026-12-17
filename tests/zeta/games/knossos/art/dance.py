# dance.py: Ariadne's dancing floor (mynos-4zav.68): four marked floor
# tiles (flat, the slab's diamond with a mark in its middle) and four
# painted panels for the north wall (the dancers' order), the same four
# marks: python3 art/dance.py prints both; in blocks.txt the tiles go
# before the frescoes (the painted blocks last), the dancers at the end
SLAB = [l for l in """
................................
................................
................................
................................
................................
................................
................................
................................
................................
................................
................................
................................
..............XXXX..............
............XX----XX............
..........XX--------XX..........
........XX------------XX........
......XX----------------XX......
....XX--------------------XX....
..XX------------------------XX..
XX----------------------------XX
--------------------------------
..----------------------------..
....------------------------....
......--------------------......
........----------------........
..........------------..........
............--------............
..............----..............
""".split()]
# the marks (the owner's choice, 2026-12-17): a labrys, the horns of
# consecration, a dagger, a bull's cloven hoof; on the tiles 14 x 7 (the
# floor seen flat), on the panels 12 x 9 (# the mark)
TILE = {
 'labrys': ["##....##....##",
            "###...##...###",
            "##############",
            "###...##...###",
            "##....##....##",
            "......##......",
            "......##......"],
 'horns': ["#............#",
           "##..........##",
           ".##........##.",
           "..###....###..",
           "...########...",
           "..##########..",
           "..##########.."],
 'dagger': ["...#..........",
            "...##.........",
            "##.#########..",
            "##############",
            "##.#########..",
            "...##.........",
            "...#.........."],
 'hoof': ["..###....###..",
          ".####....####.",
          "#####....#####",
          "#####....#####",
          "####......####",
          ".###......###.",
          "..##......##.."],
}
PANEL = {
 'labrys': ["##...##...##",
            "###..##..###",
            "####.##.####",
            "############",
            "####.##.####",
            "###..##..###",
            "##...##...##",
            ".....##.....",
            ".....##....."],
 'horns': ["#..........#",
           "#..........#",
           "##........##",
           ".##......##.",
           "..###..###..",
           "...######...",
           "..########..",
           "..########..",
           "..########.."],
 'dagger': [".....#......",
            "....###.....",
            "....###.....",
            "....###.....",
            "....###.....",
            "..#######...",
            ".....#......",
            ".....#......",
            "....###....."],
 'hoof': ["..##....##..",
          ".###....###.",
          "####....####",
          "####....####",
          "####....####",
          "###......###",
          ".##......##.",
          ".#........#.",
          "............"],
}
ORDER = ['labrys', 'horns', 'dagger', 'hoof']
# a panel: plaster (ink) in a dark frame (the owner's: the wall's joints
# kept off the mark), the mark dark in its middle
def panel(m):
    rows = []
    for y in range(12):
        if y in (0, 11): rows.append('-' * 16); continue
        r = ['-'] + ['X'] * 14 + ['-']
        if 1 <= y <= 9:
            for x, c in enumerate(PANEL[m][y - 1]):
                if c == '#': r[2 + x] = '-'
        rows.append(''.join(r))
    return rows
print('; the dancing floor (art/dance.py): its tiles')
for m in ORDER:
    g = [list(r) for r in SLAB]
    for y, r in enumerate(TILE[m]):
        for x, c in enumerate(r):
            if c == '#': g[16 + y][9 + x] = 'X'
    print('block dance_%s flat' % m)
    for r in g: print(''.join(r))
    print()
print('; the dancing floor\'s dancers (art/dance.py)')
for m in ORDER:
    print('block dancer_%s face ashlar left' % m)
    for r in panel(m): print(r)
    print()
