# rooms.py: the labyrinth of Knossos (mynos-4zav.2): N x N rooms (room =
# N my + mx), built by the game as each is entered (palace.set, draw(255)):
# here only their doors, furnishings and labryses, a few bytes each. A
# maze (a walk from the entrance, seed fixed, a few more openings), doors
# in the middle of the walls rooms share; the entrance the room nearest
# us, its door to the south the way out; the Minotaur's chamber the
# farthest of the four in the middle. Writes labyrinth.zt (its tables, for
# knossos.zt) and rooms.txt (one room: the world's file wants one).
#   python3 art/rooms.py [N]      (in tests/zeta/games/knossos; N 8)
import os, random, sys
here = os.path.dirname(os.path.abspath(__file__)); out = os.path.dirname(here)
N = int(sys.argv[1]) if len(sys.argv) > 1 else 8
ENTRANCE = N * N - 1
LABS = 8
rnd = random.Random(1450)              # (BC: Knossos's palace at its height)
def nb(r):
    x, y = r % N, r // N
    for d, (dx, dy) in (('w', (-1, 0)), ('e', (1, 0)), ('n', (0, -1)), ('s', (0, 1))):
        if 0 <= x + dx < N and 0 <= y + dy < N: yield d, (y + dy) * N + x + dx
OPP = {'w': 'e', 'e': 'w', 'n': 's', 's': 'n'}
doors = {r: set() for r in range(N * N)}
seen = {ENTRANCE}; stack = [ENTRANCE]
while stack:
    r = stack[-1]
    opts = [(d, m) for d, m in nb(r) if m not in seen]
    if not opts: stack.pop(); continue
    d, m = rnd.choice(opts)
    doors[r].add(d); doors[m].add(OPP[d]); seen.add(m); stack.append(m)
walls = [(r, d, m) for r in range(N * N) for d, m in nb(r) if d not in doors[r] and r < m]
for r, d, m in rnd.sample(walls, N):    # a few loops: more than one way
    doors[r].add(d); doors[m].add(OPP[d])
doors[ENTRANCE].add('s')
dist = {ENTRANCE: 0}; q = [ENTRANCE]
while q:
    r = q.pop(0)
    for d, m in nb(r):
        if d in doors[r] and m not in dist: dist[m] = dist[r] + 1; q.append(m)
mid = [(N // 2 - 1 + j) * N + N // 2 - 1 + i for j in (0, 1) for i in (0, 1)]
MINOTAUR = max(mid, key=lambda r: dist[r])
# the blocks (blocks.txt's order, from 1); 0: nothing (a pit, in the floor)
PIT, ASHLAR, SLAB, SPIKES, LARNAX, COLUMN, CAPITAL = 0, 1, 2, 3, 4, 5, 6
SHAFT, MAZE = 11, 14
# a Minoan column: its foot, its upper shaft (wider), its capital
def col(x, y): return [(x, y, 0, COLUMN), (x, y, 1, SHAFT), (x, y, 2, CAPITAL)]
# each room its own few items, as Filmation's rooms (a block here, a pit
# there): columns, larnakes (some stacked), spikes, pits; off the middle
# cross (the ways between the doors), but now and then one across it, to
# be jumped
OFF = [(x, y) for x in (1, 2, 4, 5) for y in (1, 2, 4, 5)]
CROSS = [(3, 2), (3, 4), (2, 3), (4, 3)]
items = [[] for _ in range(N * N)]
for r in range(N * N):
    if r in (MINOTAUR, ENTRANCE): continue
    cells = OFF[:]; rnd.shuffle(cells)
    it = []
    for _ in range(rnd.choice([0, 1, 1, 2])):
        it += col(*cells.pop())
    for _ in range(rnd.choice([0, 1, 1, 2, 3])):
        x, y = cells.pop(); it.append((x, y, 0, LARNAX))
        if rnd.random() < 0.3: it.append((x, y, 1, LARNAX))
    for _ in range(rnd.choice([0, 0, 1, 2])):
        x, y = cells.pop(); it.append((x, y, 0, rnd.choice([SPIKES, PIT])))
    if rnd.random() < 0.25:
        x, y = rnd.choice(CROSS); it.append((x, y, 0, rnd.choice([SPIKES, PIT])))
    items[r] = it
def tops(it):   # its larnakes with nothing on them
    cells = {(x, y, z) for (x, y, z, b) in it}
    return [(x, y, z) for (x, y, z, b) in it if b == LARNAX and (x, y, z + 1) not in cells]
# the labryses, spread: each the room farthest from the others (and the
# entrance), in a room with a free larnax top
cands = [r for r in range(N * N) if r not in (ENTRANCE, MINOTAUR) and tops(items[r])]
labs = []
while len(labs) < LABS:
    labs.append(max((r for r in cands if r not in labs),
                    key=lambda r: (min([abs(r % N - l % N) + abs(r // N - l // N) for l in labs + [ENTRANCE]]), dist[r], -r)))
labs.sort()
lab_xyz = {}
for r in labs:
    x, y, z = tops(items[r])[0]
    lab_xyz[r] = (x * 16 + 4, y * 16 + 4, (z + 1) * 12)
# the labyrinth of Knossos's coins carved in some rooms' back walls (the
# middle course, off the doorways), four in the Minotaur's chamber
for r in range(N * N):
    if r == MINOTAUR: items[r] += [(1, 0, 1, MAZE), (5, 0, 1, MAZE), (0, 1, 1, MAZE), (0, 5, 1, MAZE)]
    elif r % 5 == 2: items[r].append((5, 0, 1, MAZE))
    elif r % 5 == 4: items[r].append((0, 5, 1, MAZE))
with open(os.path.join(out, 'labyrinth.zt'), 'w') as f:
    f.write("# labyrinth.zt: Knossos's labyrinth (made by art/rooms.py; no game line:\n"
            "# knossos.zt's, by use \"knossos\"): %d x %d rooms, built as entered\n\n" % (N, N))
    f.write('const N = %d                                # rooms a side; room = N my + mx\n' % N)
    f.write('const ENTRANCE = %d                        # the room nearest us: its south door the way out\n' % ENTRANCE)
    f.write('const MINOTAUR = %d                        # his chamber, at the heart\n' % MINOTAUR)
    f.write('const LABS = %d                              # the double axes\n' % LABS)
    f.write("# each room's doors: 1 west, 2 east, 4 north, 8 south\n")
    f.write('const DOORS: rom u8[] = [%s]\n' % ', '.join(str(sum(b for d, b in (('w', 1), ('e', 2), ('n', 4), ('s', 8)) if d in doors[r])) for r in range(N * N)))
    f.write("# each room's items, RS[r] to RS[r + 1] of IC (the cell: x + 8 y + 64 z)\n"
            "# and IB (the block there; 0 a pit in the floor); in bank 4, with build\n")
    rs = [0]
    for it in items: rs.append(rs[-1] + len(it))
    f.write('const RS: rom u16[] = [%s] bank 4\n' % ', '.join(map(str, rs)))
    flat = [c for it in items for c in it]
    f.write('const IC: rom u8[] = [%s] bank 4\n' % ', '.join(str(x + 8 * y + 64 * z) for (x, y, z, b) in flat))
    f.write('const IB: rom u8[] = [%s] bank 4\n' % ', '.join(str(b) for (x, y, z, b) in flat))
    # the way to the Minotaur from each room (the H key's hint): the door
    # to the neighbour nearer him, as the key that walks to it (1 LEFT,
    # west; 2 RIGHT, east; 3 UP, north; 4 DOWN, south; 0 his room)
    tm = {MINOTAUR: 0}; q = [MINOTAUR]
    while q:
        r = q.pop(0)
        for d, m in nb(r):
            if d in doors[r] and m not in tm: tm[m] = tm[r] + 1; q.append(m)
    way = []
    for r in range(N * N):
        best = 0
        for d, m in nb(r):
            if d in doors[r] and tm.get(m, 999) < tm.get(r, 999): best = {'w': 1, 'e': 2, 'n': 3, 's': 4}[d]
        way.append(best)
    f.write("# the way to the Minotaur (the H key): 1 LEFT, 2 RIGHT, 3 UP, 4 DOWN\n")
    f.write('const WAY: rom u8[] = [%s]\n' % ', '.join(map(str, way)))
    # each room's distance from the Minotaur in rooms (the sound's hint:
    # his call louder, the music too, the nearer Theseus is)
    f.write("# each room's distance from the Minotaur, in rooms (the sound's hint)\n")
    f.write('const DIST: rom u8[] = [%s] bank 4\n' % ', '.join(str(tm[r]) for r in range(N * N)))
    f.write("# each room's labrys (its number, 255 none), and theirs: x, y, z\n")
    f.write('const LAB: rom u8[] = [%s]\n' % ', '.join(str(labs.index(r) if r in labs else 255) for r in range(N * N)))
    for k, nm in enumerate(('LX', 'LY', 'LZ')):
        f.write('const %s: rom u8[] = [%s]\n' % (nm, ', '.join(str(lab_xyz[r][k]) for r in labs)))
with open(os.path.join(out, 'rooms.txt'), 'w') as f:
    f.write("; Knossos's rooms are built by the game as they are entered (palace.set,\n"
            "; draw(255): art/rooms.py, labyrinth.zt); the world's file wants one room\n"
            "room 0\n" + '\n'.join(['#######'] + ['#ffffff'] * 6) + '\n\n')
# the map, for the eye
for y in range(N):
    print(''.join('+' + ('  ' if 'n' in doors[y * N + x] else '--') for x in range(N)) + '+')
    print(''.join((' ' if 'w' in doors[y * N + x] else '|') + ('MM' if y * N + x == MINOTAUR else 'LL' if y * N + x in labs else 'EE' if y * N + x == ENTRANCE else '  ') for x in range(N)) + '|')
print(''.join('+' + ('  ' if 's' in doors[(N - 1) * N + x] else '--') for x in range(N)) + '+')
print('items', sum(len(i) for i in items), 'bytes', 2 * sum(len(i) for i in items) + 2 * (N * N + 1));
print('minotaur', MINOTAUR, 'dist', dist[MINOTAUR], 'labs', labs, 'longest', max(dist.values()))
