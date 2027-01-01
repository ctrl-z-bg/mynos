# maze.py: Knossos's labyrinth for a seed, made as the game makes it
# (labyrinth.zt's labyrinth(), furnish(); the runtime's xorshift, rand(n)
# as zt compiles it), drawn for the eye; and the seeds whose labyrinths
# the tests want (knossos.zt's scenarios poke maze_seed).
#   python3 art/maze.py SEED          (in tests/zeta/games/knossos)
#   python3 art/maze.py --find        the tests' seed
import sys

N, NY, ENTRANCE, LABS = 16, 8, 127, 12      # (16 x 8: mynos-4zav.58; 8 x 8, 63, 8 before)
NR = N * NY
NLOCKS = 2 + 1
HARDER = 3                                   # (labyrinth.zt's harder: wins counted, at most; each 8 walls more opened, the chamber 4 deeper)
DEEPEST = 42                                 # (labyrinth.zt's: his chamber's depth at most)
FRESCOES = 5
EAST, SOUTH, UNSEEN = 64, 128, 255           # (the distance apart: self.dist)
LARNAX, SPIKES, PIT, COLUMN = 4, 3, 0, 5
SKELETON, PITHOS, LAMP, ALTAR = 18, 20, 21, 22
QUART = [1, 2, 4, 5]
MID = (55, 56, 71, 72)                       # the four in the middle (27, 28, 35, 36 in 8 x 8)
CROSS_X, CROSS_Y = [3, 3, 2, 4], [2, 4, 3, 3]
BEHIND = [0, 1, 0, 4, 1, 19, 4, 76, 0, 256, 0, 1024, 256, 4864, 1024, 19456]
FRONT = [50, 32, 200, 128, 32, 0, 128, 0, 12800, 8192, 51200, 32768, 8192, 0, 32768, 0]
NEARX = [0x62, 0x4600, 0x230, 0xC40]
FROW = 0xF888

class Rng:
    def __init__(self): self.s = 0xACE1
    def seed(self, v):
        v &= 0xFFFF
        self.s = v if v else 1
    def rand(self):
        # rt_rand (zx.asm): xorshift16 (7, 9, 8), as the Z80 does it
        h, l = self.s >> 8, self.s & 255
        c = h & 1
        a = ((l >> 1) | (c << 7)) ^ h
        h = a
        c = l & 1                       # (xor h: carry 0; rra of l: its bit 0)
        a = ((h >> 1) | (c << 7)) ^ l
        l = a
        h = a ^ h
        self.s = (h << 8) | l
        return h
    def randn(self, n, const=True):
        # rand(2^k), a constant: the low bits; else the high byte of rand() x n
        if const and n & (n - 1) == 0: return self.rand() & (n - 1)
        return (self.rand() * n) >> 8

class Maze:
    def __init__(self, base, lair_at=255, wins=0):
        self.base = base
        wins = min(wins, HARDER)
        self.pool = 255                     # (none while the rooms are furnished for the labryses)
        self.store = self.tablet = self.shell = self.sword = self.hecate = 255
        g = Rng(); g.seed(base)
        cell = [0] * NR
        dist = [UNSEEN] * NR
        dist[ENTRANCE] = 0
        stack = [ENTRANCE]
        def unseen(r, d):
            if d == 1: return r & 15 != 0 and dist[r - 1] == UNSEEN
            if d == 2: return r & 15 != 15 and dist[r + 1] == UNSEEN
            if d == 3: return r >= N and dist[r - N] == UNSEEN
            return r < NR - N and dist[r + N] == UNSEEN
        def carve(r, d):
            if d == 1: cell[r - 1] |= EAST; return r - 1
            if d == 2: cell[r] |= EAST; return r + 1
            if d == 3: cell[r - N] |= SOUTH; return r - N
            cell[r] |= SOUTH; return r + N
        while stack:
            r = stack[-1]
            n = sum(1 for d in range(1, 5) if unseen(r, d))
            if n == 0: stack.pop(); continue
            k = g.randn(n, const=False)
            for d in range(1, 5):
                if k != 255 and unseen(r, d):
                    if k == 0:
                        m = carve(r, d); dist[m] = 0; stack.append(m); k = 255
                    else: k -= 1
        opened = 0
        while opened < N:
            r = g.randn(NR)
            if g.randn(2) == 0:
                if r & 15 != 15 and cell[r] & EAST == 0: cell[r] |= EAST; opened += 1
            elif r < NR - N and cell[r] & SOUTH == 0: cell[r] |= SOUTH; opened += 1
        self.cell = cell
        self.dist = dist
        self.search(ENTRANCE)
        dist = self.dist
        # harder (labyrinth.zt's, mynos-1f64): 8 a win more crossroads, each
        # a wall between rooms one apart from the entrance (no way made
        # shorter: every distance kept); the rooms taken 37 apart from one
        # at random, each once (at most 128 looked at: it always ends)
        r0, more = (g.randn(NR) if wins else 0), 8 * wins   # (no win: no draw, the labyrinths as ever)
        for i in range(NR):
            if more == 0: break
            r = (r0 + 37 * i) & 127
            for bit, nb, ok in ((EAST, r + 1, r & 15 != 15), (SOUTH, r + N, r < NR - N)):
                if more and ok and cell[r] & bit == 0 and abs(dist[r] - dist[nb]) == 1:
                    cell[r] |= bit; more -= 1
        self.extra = 8 * wins - more
        d4 = max(dist[r] for r in MID)
        self.mid_far = max(MID, key=lambda r: dist[r])   # (the chamber before the chance)
        # (labyrinth.zt's, the owner's 2026-12-19: the left half, at least d4
        # deep (and 4 a win), DEEPEST at most; none: 2 shallower; none at
        # all: the whole labyrinth, from d4 again)
        lo0 = min(d4 + min(4 * wins, 12), DEEPEST); lo, mask = lo0, 8
        while True:
            near = [r for r in range(NR) if r & mask == 0 and lo <= dist[r] <= DEEPEST]
            if near: break
            if lo >= 2: lo -= 2
            else: lo, mask = lo0, 0
        lair = lair_at if lair_at != 255 else near[g.randn(len(near), const=False)]
        self.lair = lair
        self.search(lair)
        # the frescoes: a third of the way in, and anywhere
        f = ENTRANCE
        for _ in range(max(1, self.dist[ENTRANCE] // 3)):
            w = self.way(f)
            f = {1: f - 1, 2: f + 1, 3: f - N, 4: f + N}.get(w, f)
        self.frescoes = [f] + [255] * (FRESCOES - 1)
        for k in range(1, FRESCOES):
            o = g.randn(NR)
            while o in (ENTRANCE, lair) or o in self.frescoes: o = (o + 1) & 127
            self.frescoes[k] = o
        self.gates()
        # Ariadne's dancing floor (labyrinth.zt's, mynos-4zav.68): the middle
        # gate's lever room; its order the seed's permutation (base / 4 % 24);
        # a bull fresco there moved on
        self.dance, self.dance_order = 255, []
        if self.lock[1] != 255:
            self.dance = self.lever[1]
            p, free = (base >> 2) % 24, [0, 1, 2, 3]
            for i in range(4):
                q = p % (4 - i); p //= 4 - i
                self.dance_order.append(free.pop(q))
            for k in range(FRESCOES):
                if self.frescoes[k] == self.dance:
                    self.frescoes[k] = 255
                    o = (self.dance + 1) & 127
                    while o in (ENTRANCE, lair, self.dance) or o in self.frescoes: o = (o + 1) & 127
                    self.frescoes[k] = o
        # Hermes's altar (labyrinth.zt's): anywhere but the entrance, his
        # chamber, a gate's rooms, a fresco's; his idol in the jar farthest
        # (first the false lever: the next such room after the first gate's)
        def plain(a):
            while a in (ENTRANCE, lair) or self.gated(a) or a in self.frescoes: a = (a + 1) & 127
            return a
        # (the false levers, two: after the first gate's lever, after the second's)
        self.traps = []
        self.traps.append(plain((self.lever[0] + 1) & 255 & 127))
        self.traps.append(plain((self.lever[1] + 1) & 255 & 127))
        a = self.altar = plain(g.randn(NR))
        # (his idol in any of the jars, by the seed: the owner's, 2026-12-19,
        # mynos-4zav.73; the farthest from the altar, it was rarely carried)
        self.idol = 255; jars = []
        cand = [0] * NR
        for r in range(NR):
            if r not in (ENTRANCE, lair):
                if self.furnish(r)[1] is not None: cand[r] = 1
                if self.jar and r != a: jars.append(r)
        if jars: self.idol = jars[((base & 255) ^ (base >> 8)) % len(jars)]
        labs = []
        md = [self.apart(r, ENTRANCE) for r in range(NR)]
        if self.dance != 255: md[self.dance] = 0
        for k in range(LABS):
            best = score = 0
            for r in range(NR):
                if cand[r]:
                    s = (8 * md[r] + (self.dist[r] >> 3)) & 255
                    if s >= score: score, best = s, r
            labs.append(best); cand[best] = 0
            md = [min(md[r], self.apart(r, best)) for r in range(NR)]
        self.labs = labs
        scrolls = []
        for k in range(4):
            best = score = 0
            for r in range(NR):
                if r not in (ENTRANCE, lair) and md[r] > 0 and md[r] >= score: score, best = md[r], r
            scrolls.append(best)
            md = [min(md[r], self.apart(r, best)) for r in range(NR)]
        self.scrolls = scrolls
        # the captives (labyrinth.zt's, mynos-4zav.67): the three who may
        # have the crown in dark rooms about midway in, the better off the
        # way in; the ten others as the scrolls
        de, way = self.dist[ENTRANCE], set(self.path)
        caps = []
        for k in range(13):
            best = score = 0; found = False
            if k < 3:
                for r in range(NR):
                    if r not in (ENTRANCE, lair) and md[r] > 0 and self.dist[r] + 4 < de:
                        q = 4 * self.dist[r] // de
                        sc = (4 * md[r] + (32 if q in (1, 2) else 0) + (16 if r not in way else 0)) & 255
                        if sc >= score: score, best, found = sc, r, True
            if not found:
                for r in range(NR):
                    if r not in (ENTRANCE, lair) and md[r] > 0 and md[r] >= score: score, best = md[r], r
            caps.append(best)
            md = [min(md[r], self.apart(r, best)) for r in range(NR)]
        self.captives = caps
        self.crown_k = 255                  # (the game's: the first of the two crown maidens met: CROWNS)
        # the pool (labyrinth.zt's): the room farthest from all chosen, a
        # plain one; the ring's section and cell the seed's
        # then the storeroom, the tablet's room, the shell's (mynos-4zav.71):
        # each the same way, chosen in turn (plain)
        dark = lambda r: self.dist[r] + 4 < self.dist[ENTRANCE]      # (labyrinth.zt's want_dark, dark_room's dark)
        def plain(cross=False, dk=False):
            nonlocal md
            best, pb = 255, 0
            for r in range(NR):
                if r not in (ENTRANCE, lair) and md[r] > 0 and md[r] >= pb and not self.gated(r) and r not in self.frescoes and r != a and r != self.idol \
                   and (not cross or bin(self.doors(r)).count('1') == 3) and (not dk or dark(r)):
                    pb, best = md[r], r
            if best != 255: md = [min(md[r], self.apart(r, best)) for r in range(NR)]
            return best
        # (labyrinth.zt's nearfar: at a toss, 2 to 5 rooms off the way in, as
        # the sword; else far, plain(); seed(base ^ 0x1357) first)
        on = set(); r = ENTRANCE
        while self.dist[r] != 0: on.add(r); r = self.next(r)
        on.add(r)
        def off(c):
            k = 0
            while k < 6 and c not in on: c = self.next(c); k += 1
            return k
        def band(rng, cross=False):
            cands = [c for c in range(NR) if c not in (ENTRANCE, lair) and c != a and c != self.idol and md[c] > 0
                     and not self.gated(c) and c not in self.frescoes and 2 <= off(c) <= 5
                     and (not cross or bin(self.doors(c)).count('1') == 3)]
            return cands[rng.randn(len(cands), const=False)] if cands else 255
        def nearfar(rng, cross=False):
            nonlocal md
            if rng.randn(2) == 1:
                r = band(rng, cross)
                if r != 255:
                    md = [min(md[x], self.apart(x, r)) for x in range(NR)]
                    return r
            return plain(cross)
        gh = Rng(); gh.seed(base ^ 0x1357)
        self.pool = nearfar(gh)
        self.store = nearfar(gh)
        self.tablet = nearfar(gh)
        self.shell = nearfar(gh)
        # (the owner's: the tablet, then the honey, nearer the entrance's
        # corner than the shell; labyrinth.zt's honey_near, the same order)
        self.tablet, self.store, self.shell = sorted([self.tablet, self.store, self.shell], key=lambda x: self.apart(x, ENTRANCE))
        # the sword (labyrinth.zt's band_pick, the owner's): at random among
        # the plain rooms 2 to 5 off the way in; none: as the others. Then
        # Hecate's lamp, its toss on the same draws (seed(base ^ 0x5D0D))
        gs = Rng(); gs.seed(base ^ 0x5D0D)
        self.sword = band(gs)
        if self.sword != 255:
            md = [min(md[r], self.apart(r, self.sword)) for r in range(NR)]
        else: self.sword = plain()
        self.hecate = nearfar(gs, True)           # (a crossroads: Hecate's lamp)
        # (the owner's: deep, in the dark: if not, the dark crossroads
        # farthest from the others, if any)
        if self.hecate == 255 or not dark(self.hecate):
            h = plain(True, True)
            if h != 255: self.hecate = h
        self.honey_k = ((base >> 12) ^ base) & 3
        self.ring_sec, self.ring_x, self.ring_y = 1 + (base >> 5) % 3, 1 + (base >> 7) % 5, 1 + (base >> 1) % 5
        self.foe = (base >> 4) & 3
    # the gates (mynos-4zav.25, labyrinth.zt's): NLOCKS doors on the way in,
    # each north or west (in the back wall of the room before it), a quarter
    # and half of the way along (or the next such door on); each its
    # lever's room reachable with it shut, within 2 rooms across and down,
    # off the way in, the farthest walk that never turns back; the other ways
    # round a gate walled (mynos-4zav.49)
    def next(self, f): return {1: f - 1, 2: f + 1, 3: f - N, 4: f + N}[self.way(f)]
    def beyond(self, k): return self.lock[k] - (1 if self.lockw[k] == 1 else N)
    def reach(self, f, mask):
        md = [255] * NR; md[f] = 0; q = [f]; h = 0
        while h < len(q):
            r = q[h]; h += 1; ds = self.doors(r)
            for k in range(1, 5):
                if ds & (1 << (k - 1)) and (k != 4 or r < NR - N):
                    m = {1: r - 1, 2: r + 1, 3: r - N, 4: r + N}[k]
                    shut = any(mask & (1 << j) and self.lock[j] != 255 and {r, m} == {self.lock[j], self.beyond(j)} for j in range(NLOCKS))
                    if md[m] == 255 and not shut: md[m] = md[r] + 1; q.append(m)
        return md
    def wall(self, r, w):
        self.cell[{1: r - 1, 2: r, 3: r - N, 4: r}[w]] &= ~(EAST if w < 3 else SOUTH)
    def place_lever(self, k, i):
        a = self.lock[k]; far = self.path[i + 1:]
        while True:
            md = self.reach(a, 1 << k)
            if md[self.lair] == 255: break
            r = self.lair
            while True:
                ds = self.doors(r)
                for w in (1, 2, 3, 4):      # (way()'s order)
                    m = {1: r - 1, 2: r + 1, 3: r - N, 4: r + N}[w]
                    if ds & (1 << (w - 1)) and (w != 4 or r < NR - N) and md[m] < md[r] and {r, m} != {a, self.beyond(k)}: break
                if m not in far: self.wall(r, w); break
                r = m
        best, walk = 255, 0
        for r in range(NR):
            if r not in (a, ENTRANCE, self.lair) and md[r] != 255 and r not in self.path \
               and abs((r & 15) - (a & 15)) <= 2 and abs((r >> 4) - (a >> 4)) <= 2 and r not in self.lever[:k] and md[r] > walk \
               and md[r] == self.apart(r, a):       # (a walk that never turns back: within the sign's map, mynos-4zav.65)
                walk, best = md[r], r
        self.lever[k] = best
        return best != 255
    def gates(self):
        self.traps = []; self.lock = [255] * NLOCKS; self.lockw = [0] * NLOCKS; self.lever = [255] * NLOCKS
        self.path = [ENTRANCE]
        while self.path[-1] != self.lair: self.path.append(self.next(self.path[-1]))
        n = len(self.path) - 1; at = 0
        for k in range(NLOCKS):
            i = max((k + 1) * n // (NLOCKS + 2), at)
            while i < n:
                f = self.path[i]; w = self.way(f)
                if w in (1, 3):
                    self.lock[k], self.lockw[k] = f, w
                    if self.place_lever(k, i): at = i + 1; break
                    self.lock[k] = 255; self.lever[k] = 255
                i += 1
            if self.lock[k] == 255: at = n
        self.search(self.lair)              # (the walls made: the distances again)
    def gated(self, r):
        if r in self.traps: return True
        for k in range(NLOCKS):
            if self.lock[k] == 255: continue
            if r in (self.lock[k], self.lock[k] - (1 if self.lockw[k] == 1 else N), self.lever[k]): return True
        return False
    def reserved(self, r):
        u = 0x100 if r in self.traps else 0
        for k in range(NLOCKS):
            if self.lever[k] == r: u |= 0x100                # the floor before the lever: (1, 4)
            if self.lock[k] == r: u |= 0x02 if self.lockw[k] == 3 else 0x10   # before the sign: (2, 1), (1, 2)
        return u
    def apart(self, r, m): return abs((r & 15) - (m & 15)) + abs((r >> 4) - (m >> 4))
    def doors(self, r):
        c = self.cell; d = 0
        if r & 15 and c[r - 1] & EAST: d |= 1
        if c[r] & EAST: d |= 2
        if r >= N and c[r - N] & SOUTH: d |= 4
        if c[r] & SOUTH or r == ENTRANCE: d |= 8
        return d
    def way(self, r):
        c = self.dist; d = c[r]
        if d == 0: return 0
        ds = self.doors(r)
        if ds & 1 and c[r - 1] < d: return 1
        if ds & 2 and c[r + 1] < d: return 2
        if ds & 4 and c[r - N] < d: return 3
        if ds & 8 and r < NR - N and c[r + N] < d: return 4
        return 0
    def search(self, f):
        c = self.dist
        for r in range(NR): c[r] = UNSEEN
        c[f] = 0
        q = [f]; h = 0
        while h < len(q):
            r = q[h]; h += 1
            d = c[r] + 1
            ds = self.doors(r)
            for k in range(1, 5):
                if ds & (1 << (k - 1)) and (k != 4 or r < NR - N):
                    m = {1: r - 1, 2: r + 1, 3: r - N, 4: r + N}[k]
                    if c[m] == UNSEEN: c[m] = d; q.append(m)
    def furnish(self, r):
        """its items [(x, y, z, block)], its first larnax free on top (x, y, z) or None"""
        self.jar = self.alt = None          # (the game's furnish: jar_x, alt_x 255 first, before any room's own)
        if r in (self.lair, ENTRANCE): return [], None
        if r == self.store:                 # (its four jars along the north wall alone, their seals painted above them)
            return [(x, 1, 0, 20) for x in (1, 2, 4, 5)], None
        if r == self.shell:                 # (Daedalus's shell alone)
            return [(2, 2, 0, 33)], None
        if r == self.sword:                 # (a hero's bones alone, the sword under them)
            return [(2, 2, 0, SKELETON)], None
        if r == self.hecate:                # (Hecate's lamp alone)
            return [(2, 2, 0, LAMP)], None
        if r == self.pool:                  # (its water, the middle 3 x 3 but its back and front corners; the altar in the far corner)
            return [(x, y, 0, 0) for y in range(2, 5) for x in range(2, 5) if x != y or x == 3] + [(1, 1, 0, 34)], None
        if r == self.dance:                 # (its tiles and dancers alone)
            return [(2 + 2 * (t & 1), 2 + (t & 2), 0, 23 + t) for t in range(4)], None
        g = Rng(); g.seed(self.base + r * 251)
        used = [(0xCC if r in self.frescoes else 0) | self.reserved(r)]
        # (labyrinth.zt's furnish: nothing hidden behind a column, nothing
        # flat behind a larnax, a jar or a lamp, no spikes or pit by
        # anything solid, nothing flat in the front row)
        def free(m, reach=False):
            # (reach, labyrinth.zt's, the altar's and a jar's: a corner
            # quarter only with a neighbour free, across or else down, kept)
            c = g.randn(16); t = used[0] | m
            for _ in range(16):
                if not t & (1 << c):
                    if reach and c in (0, 3, 12, 15):
                        n = c ^ 1 if not used[0] & (1 << (c ^ 1)) else c ^ 4 if not used[0] & (1 << (c ^ 4)) else None
                        if n is None:
                            c = (c + 1) & 15
                            continue
                        used[0] |= 1 << n
                    used[0] |= 1 << c
                    return c
                c = (c + 1) & 15
            return None
        shade = near = clear = solid = 0
        lever = r in self.traps or any(self.lever[k] == r for k in range(NLOCKS))
        items = []; top = None; self.jar = self.alt = None
        n = g.randn(4)
        if n == 3: n = 1
        keep = 0x3600 if lever else 0x400
        for _ in range(n):
            c = free(keep)
            if c is None: continue
            used[0] |= BEHIND[c]; near |= FRONT[c]; solid |= 1 << c
            x, y = QUART[c & 3], QUART[c >> 2]
            items += [(x, y, 0, COLUMN), (x, y, 1, 11), (x, y, 2, 6)]
        if r == getattr(self, 'altar', 255):
            c = free(shade | near, True)
            if c is not None:
                shade |= BEHIND[c]; near |= FRONT[c]; solid |= 1 << c
                self.alt = (QUART[c & 3], QUART[c >> 2]); items.append(self.alt + (0, ALTAR))
        n = g.randn(5, const=False)
        if n > 1: n -= 1
        for _ in range(n):
            c = free(shade | near, True)
            z = 1 if g.randn(10, const=False) < 3 and top is not None else 0   # (the first, the labrys's, never stacked)
            if c is None: continue
            shade |= BEHIND[c]; near |= FRONT[c]; solid |= 1 << c
            x, y = QUART[c & 3], QUART[c >> 2]
            items.append((x, y, 0, LARNAX))
            if z: items.append((x, y, 1, LARNAX))
            if top is None: top = (x, y, z)
        n = g.randn(4)
        if n > 0: n -= 1
        for _ in range(n):
            c = free(shade | near | FROW); b = SPIKES if g.randn(2) == 0 else PIT
            if c is None: continue
            clear |= BEHIND[c] | FRONT[c]
            items.append((QUART[c & 3], QUART[c >> 2], 0, b))
        if g.randn(4) == 0:
            c = g.randn(4); b = SPIKES if g.randn(2) == 0 else PIT
            if not NEARX[c] & solid:
                clear |= NEARX[c]
                items.append((CROSS_X[c], CROSS_Y[c], 0, b))
        # decorations (labyrinth.zt's): bones, a jar, a lamp
        if g.randn(3, const=False) == 0:
            c = free(shade | FROW, True); b = SKELETON + g.randn(2)
            if c is not None:
                clear |= FRONT[c]
                items.append((QUART[c & 3], QUART[c >> 2], 0, b))
        for b in (PITHOS, LAMP):
            if g.randn(4) == 0:
                c = free(clear | shade, b == PITHOS)
                if c is not None:
                    shade |= BEHIND[c]
                    if b == PITHOS: self.jar = (QUART[c & 3], QUART[c >> 2])
                    items.append((QUART[c & 3], QUART[c >> 2], 0, b))
        return items, top
    def draw(self):
        out = []
        for y in range(NY):
            out.append(''.join('+' + ('  ' if self.doors(y * N + x) & 4 else '--') for x in range(N)) + '+')
            row = ''
            for x in range(N):
                r = y * N + x
                row += (' ' if self.doors(r) & 1 else '|')
                row += 'MM' if r == self.lair else 'LL' if r in self.labs else 'EE' if r == ENTRANCE else 'FF' if r in self.frescoes else '%2d' % (self.dist[r] % 100)
            out.append(row + '|')
        out.append(''.join('+' + ('  ' if self.doors(NR - N + x) & 8 else '--') for x in range(N)) + '+')
        return '\n'.join(out)

def hazard_on(m, r, cx, cy):
    return any((x, y, z) == (cx, cy, 0) and b in (PIT, SPIKES) for x, y, z, b in m.furnish(r)[0])

if __name__ == '__main__':
    if sys.argv[1:] == ['--find']:
        # the tests': his chamber 35, room 34 beside it (west, a door
        # between); the entrance's north door; room 4 with a pit or the
        # spikes at (2, 3), on the thread from its west door
        for s in range(1, 65536):
            m = Maze(s, 35)
            if m.mid_far == 35 and m.doors(35) & 1 and m.doors(ENTRANCE) & 4 and m.doors(4) & 1 and hazard_on(m, 4, 2, 3):
                print(s); print(m.draw()); break
    elif sys.argv[1:] == ['--gates']:
        # the gates: none to be walked round, every lever reached, nothing
        # cut off; the thread (ROAM 18) enough for the way in and the levers'
        n = [0] * 3; spare = []
        for s in range(1, 65536, 7):
            m = Maze(s); g = [k for k in range(NLOCKS) if m.lock[k] != 255]; n[len(g)] += 1
            assert 255 not in m.reach(ENTRANCE, 0)
            rooms = set(m.path)
            for k in g:
                assert m.reach(ENTRANCE, 1 << k)[m.lair] == 255
                assert m.reach(ENTRANCE, sum(1 << j for j in g if j >= k))[m.lever[k]] != 255
                md = m.reach(m.lock[k], 1 << k); r = m.lever[k]
                while r != m.lock[k]:
                    rooms.add(r); ds = m.doors(r)
                    r = next(x for w, x in ((1, r - 1), (2, r + 1), (3, r - N), (4, r + N)) if ds & (1 << (w - 1)) and 0 <= x < 64 and md[x] == md[r] - 1)
            spare.append(len(m.path) + 18 - len(rooms))
        spare.sort(); t = sum(n)
        print('gates: both in %.1f%% of labyrinths, one in %.1f%%, none in %.1f%%; thread spare, the levers fetched by the shortest way: least %d, median %d' % (100 * n[2] / t, 100 * n[1] / t, 100 * n[0] / t, spare[0], spare[t // 2]))
    elif sys.argv[1:] == ['--chance']:
        # the chance's chambers (lair_at 255): rooms walked from the entrance
        # as the middle's farthest, anywhere
        mid = far = 0
        for s in range(1, 65536, 7):
            m = Maze(s); d = m.cell
            m.search(ENTRANCE)
            d4 = max(d[r] & UNSEEN for r in (27, 28, 35, 36))
            assert abs((d[m.lair] & UNSEEN) - d4) <= 2
            mid += m.lair in (27, 28, 35, 36)
        print('chance: within 2 rooms of the middle\'s distance, always; one of the middle four in %d%% of labyrinths' % (100 * mid * 7 // 65536))
    else:
        m = Maze(int(sys.argv[1]), int(sys.argv[2]) if len(sys.argv) > 2 else 255)
        print(m.draw()); print('lair', m.lair, 'labs', m.labs, 'frescoes', m.frescoes, 'scrolls', m.scrolls, 'foe', m.foe, 'altar', m.altar, 'idol', m.idol, 'gates', m.lock, 'levers', m.lever, 'the false', m.traps, 'captives', m.captives, 'the crown with the first met of', m.captives[:2], 'dance', m.dance, m.dance_order, 'pool', m.pool, 'ring', m.ring_sec, (m.ring_x, m.ring_y), 'store', m.store, 'honey jar', m.honey_k, 'tablet', m.tablet, 'shell', m.shell, 'sword', m.sword, 'hecate', m.hecate)
