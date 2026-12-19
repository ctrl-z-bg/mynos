# coverage.py: the game's depth (the owner's, 2026-12-19, mynos-4zav.73):
# a model player plays many labyrinths made as the game makes them
# (art/maze.py), and counts how often each thing the labyrinth holds is
# met, or used. Three ways of playing:
#   caller    the owner's: the Minotaur's call followed room by room; off it
#             only for a gate's lever (its sign shows where) and for what he
#             knows of (the ring set: Poseidon's captives and the sword's
#             bones), and only when the thread left still covers the rest of
#             the way in
#   map       the same, and each captive freed tells what lies within 2
#             rooms across and down of their room (the additive map)
#   explorer  the spare thread spent first on the nearest rooms not
#             threaded yet, then the call
#   speed     the speedrunner's: the call and the gates' levers only, nothing
#             else sought (what lies on the way still met)
# The thread: the spool as the game's (the way in, his own room and the
# entrance's counted, and ROAM more), a room's length for each room first
# entered while it lasts; a captive met while it lasts is freed and leaves
# SPOOL_GIFT. Routes off the call are the true shortest (optimistic: a
# player without Daedalus's plan does not know the corridors).
#   python3 art/coverage.py [N]        (in tests/zeta/games/knossos; N 1000)
import collections, os, random, statistics, sys

here = os.path.dirname(os.path.abspath(__file__))
src = open(os.path.join(here, 'maze.py')).read()
IDOLFAR = int(os.environ.get('IDOLFAR', 0))        # (a trial: the idol's jar the farthest within IDOLFAR rooms of the altar)
if IDOLFAR: src = src.replace('if self.jar and r != a and self.apart(r, a) > fj', f'if self.jar and r != a and {IDOLFAR} >= self.apart(r, a) > fj')
IDOLMARK = os.environ.get('IDOLMARK') == '1'       # (a trial: the idol picked up marks its altar)
SCROLLMARK = os.environ.get('SCROLLMARK', '1') == '1'   # (the owner's: the scrolls told of by captives, marked: the game's)
if os.environ.get('HONEYNEAR') == '1':             # (a trial, the owner's: the tablet, then the honey, nearer the entrance's corner than the shell)
    src = src.replace('        self.shell = nearfar(gh)\n', '        self.shell = nearfar(gh)\n        self.tablet, self.store, self.shell = sorted([self.tablet, self.store, self.shell], key=lambda x: self.apart(x, ENTRANCE))\n', 1)
if os.environ.get('HECDARK') == '1':               # (a trial, the owner's: Hecate's lamp deep, in the dark: a dark crossroads)
    src = src.replace('        self.hecate = nearfar(gs, True)', '''        self.hecate = nearfar(gs, True)
        _dk = lambda r: self.dist[r] != 255 and self.dist[r] + 4 < self.dist[ENTRANCE]
        if not _dk(self.hecate):
            _used = {ENTRANCE, lair, self.pool, self.store, self.tablet, self.shell, self.sword, self.altar, self.idol, self.dance} | set(self.frescoes) | set(self.captives) | set(self.labs) | set(self.scrolls)
            _c = [r for r in range(NR) if _dk(r) and r not in _used and not self.gated(r) and bin(self.doors(r)).count('1') == 3]
            if _c: self.hecate = _c[gs.randn(len(_c), const=False)]''', 1)
if os.environ.get('IDOLRAND') == '1':              # (a trial, the owner's: the idol in any jar, at random)
    src = src.replace('self.idol = 255; fj = 0', 'self.idol = 255; fj = 0; _jars = []')
    src = src.replace('if self.jar and r != a and self.apart(r, a) > fj: fj, self.idol = self.apart(r, a), r', 'if self.jar and r != a: _jars.append(r)')
    src = src.replace('        labs = []\n', '        self.idol = _jars[(base * 40503 >> 4) % len(_jars)] if _jars else 255\n        labs = []\n', 1)
g: dict = {'__name__': 'maze'}
exec(compile(src[:src.index('\nif __name__')], 'maze.py', 'exec'), g)
N, NR, E, NLOCKS = int(g['N']), int(g['NR']), int(g['ENTRANCE']), int(g['NLOCKS'])
ROAM, SPOOL_GIFT, RESERVE, NEAR = int(os.environ.get('ROAM', 20)), 3, 2, 2      # (knossos.zt's; the player's margin; a captive's telling)
MAIDENS = 0x0557                                   # (labyrinth.zt's: the maidens among the thirteen, a bit each)
GIFTS = os.environ.get('GIFTS', 'kids')             # now: 3 each; kids: a youth 2, a maiden 3 (the owner's, 2026-12-19); the crown's bearer none

class Game:
    def __init__(self, m, way):
        self.m, self.way = m, way
        self.shut = {k for k in range(NLOCKS) if m.lock[k] != 255}
        self.dl = self.bfs([m.lair], gates=False)          # (the call: walking distance, gates no matter)
        self.spool = self.dl[E] + 1 + ROAM
        self.thread, self.pos, self.walked = set(), E, 0
        self.came, self.last = {}, None             # (the room each was first threaded from: the escape's way back)
        self.met, self.know = collections.Counter(), set()
        self.honey = self.ring = self.crown = self.idol = False
        self.freed = set()
        self.enter(E)

    def nb(self, r, gates=True):
        d = self.m.doors(r); o = []
        for bit, x in ((1, r - 1), (2, r + 1), (4, r - N), (8, r + N)):
            if d & bit and 0 <= x < NR:
                if gates and any({r, x} == {self.m.lock[k], self.m.beyond(k)} for k in self.shut): continue
                o.append(x)
        return o

    def bfs(self, srcs, gates=True):
        D = {s: 0 for s in srcs}; q = collections.deque(srcs)
        while q:
            r = q.popleft()
            for x in self.nb(r, gates):
                if x not in D: D[x] = D[r] + 1; q.append(x)
        return D

    def path(self, a, b):
        """the shortest walk a to b, gates as they are (None: none)"""
        prev = {a: None}; q = collections.deque([a])
        while q:
            r = q.popleft()
            if r == b: break
            for x in self.nb(r):
                if x not in prev: prev[x] = r; q.append(x)
        if b not in prev: return None
        p = [b]
        while p[-1] != a: p.append(prev[p[-1]])
        return p[::-1][1:]

    def new(self, p): return sum(1 for r in p if r not in self.thread)

    def enter(self, r):
        m, s = self.m, self.met
        self.pos = r
        self.walked += 1
        if r not in self.thread and self.spool > 0:
            self.spool -= 1; self.thread.add(r); self.came[r] = self.last
        self.last = r
        if r in m.labs: s['an axe'] += 1; m.labs = [x for x in m.labs if x != r]
        if r in m.scrolls: s['a scroll'] += 1; m.scrolls = [x for x in m.scrolls if x != r]
        if r in m.frescoes: s['a fresco'] += 1; m.frescoes = [x for x in m.frescoes if x != r]
        if r in m.captives and r not in self.freed and self.spool > 0:
            self.freed.add(r); s['a captive freed'] += 1
            k = m.captives.index(r)
            if r in m.captives[:2] and not self.crown: self.crown = True; s['the crown'] = 1
            else: self.spool = min(99, self.spool + self.gift(k))
            if self.way == 'map':
                for t in self.sights():
                    if t[1] != 255 and abs((r & 15) - (t[1] & 15)) <= NEAR and abs((r >> 4) - (t[1] >> 4)) <= NEAR: self.know.add(t)   # (2 across and 2 down, the game's)
        for k in list(self.shut):
            if m.lever[k] == r:
                self.shut.discard(k); s['a lever (or the dance)'] += 1
        if r == m.pool and not self.ring:
            self.ring = True; s['the ring (Poseidon)'] = 1
            if self.way != 'speed': self.know |= {('captive', c) for c in m.captives} | {('sword', m.sword)}
        if r == m.store and not self.honey: self.honey = True; s['the honey'] = 1
        if r == m.shell: s['the shell (found)'] = 1
        if r == m.hecate: s['Hecate (found)'] = 1
        if r == m.pool: s['the pool (found)'] = 1
        if r == m.shell and self.honey and not s['the plan (shell)'] and not s['the torch (Hecate)']: s['the plan (shell)'] = 1
        if r == m.hecate and self.honey and not s['the plan (shell)'] and not s['the torch (Hecate)']: s['the torch (Hecate)'] = 1
        if r == m.tablet: s['the tablet'] = 1
        if r == m.sword: s['the sword'] = 1
        if r == m.idol:
            self.idol = True; s["Hermes's idol"] = 1
            if IDOLMARK and self.way == 'map': self.know.add(('altar', m.altar))
        if r == m.altar and self.idol: s["Hermes's altar (idol set)"] = 1
        self.know.discard(('captive', r))
        self.know = {t for t in self.know if t[1] != r}

    def gift(self, k):
        """captive k's thread (the crown's bearer: the crown, no thread)"""
        if GIFTS == 'kids': return 3 if MAIDENS >> k & 1 else 2
        return SPOOL_GIFT

    def sights(self):
        m = self.m
        return [('pool', m.pool), ('store', m.store), ('tablet', m.tablet), ('shell', m.shell), ('sword', m.sword),
                ('hecate', m.hecate), ('idol', m.idol), ('altar', m.altar)] + \
               ([('scroll', r) for r in m.scrolls] if SCROLLMARK else [])

    def walk(self, p):
        for r in p: self.enter(r)

    def to_lair(self):
        """the thread still needed: new rooms on the shortest way to him"""
        p = self.path(self.pos, self.m.lair)
        return self.new(p) if p is not None else 0

    def affordable(self, t):
        p = self.path(self.pos, t)
        if p is None: return None
        save, self.pos = self.pos, t
        back = self.to_lair(); self.pos = save
        gain = self.gift(self.m.captives.index(t)) if t in self.m.captives and t not in self.freed else 0
        cost = self.new(p) + max(0, back - sum(1 for r in p if r not in self.thread and r in (self.path(t, self.m.lair) or [])))
        return p if self.spool + gain - cost >= RESERVE else None

    def play(self):
        m, steps = self.m, 0
        if self.way == 'explorer':
            while steps < 400:
                steps += 1
                D = self.bfs([self.pos])
                c = [r for r in D if r not in self.thread]
                if not c: break
                t = min(c, key=lambda r: D[r])
                p = self.path(self.pos, t)
                if p is None or self.spool - self.new(p) - self.to_after(t) < RESERVE: break
                self.walk(p)
        while self.pos != m.lair and steps < 2000:
            steps += 1
            # what he knows of, the nearest he can afford
            ks = sorted(self.know, key=lambda t: len(self.path(self.pos, t[1]) or [0] * 999))
            took = False
            for t in ks:
                p = self.affordable(t[1])
                if p: self.walk(p); took = True; break
                self.know.discard(t)
            if took: continue
            nxt = min(self.nb(self.pos, gates=False), key=lambda x: self.dl.get(x, 999))
            if nxt in self.nb(self.pos):
                self.enter(nxt); continue
            # a gate: its lever, then back on the call
            k = next(k for k in self.shut if {self.pos, nxt} == {m.lock[k], m.beyond(k)})
            p = self.path(self.pos, m.lever[k])
            if p is None: break
            self.walk(p)
        return self.pos == m.lair

    def to_after(self, t):
        save, self.pos = self.pos, t
        v = self.to_lair(); self.pos = save
        return v

def m_lair_threaded(G): return G.m.lair in G.thread

def back(G):
    """the escape's thread: rooms from his chamber to the entrance, each by the room it was first threaded from"""
    r, n = G.m.lair, 0
    while r in G.came and G.came[r] is not None and n < 200: r = G.came[r]; n += 1
    return n

def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 1000
    rnd = random.Random(7)
    bases = [rnd.randrange(1, 65536) for _ in range(n)]
    ways = tuple(os.environ.get('WAYS', 'speed caller map explorer').split())
    res = {w: collections.Counter() for w in ways}
    caps = {w: [] for w in ways}; left = {w: [] for w in ways}; there = {w: 0 for w in ways}
    axes = {w: [] for w in ways}; scr = {w: [] for w in ways}; walk = {w: [] for w in ways}; tied = {w: 0 for w in ways}; low = {w: [] for w in ways}; esc = {w: [] for w in ways}; hn = {w: 0 for w in ways}
    for base in bases:
        for w in ways:
            G = Game(g['Maze'](base), w)
            there[w] += G.play()
            for k, v in G.met.items(): res[w][k] += 1 if v else 0
            caps[w].append(G.met['a captive freed']); left[w].append(G.spool)
            axes[w].append(G.met['an axe']); scr[w].append(G.met['a scroll']); walk[w].append(G.walked)
            tied[w] += m_lair_threaded(G); low[w].append(G.spool); esc[w].append(back(G)); hn[w] += G.m.apart(G.m.hecate, E) < G.m.apart(G.m.store, E)
            res[w]['axes (all twelve)'] += G.met['an axe'] == 12
            res[w]['scrolls (any)'] += G.met['a scroll'] > 0
            res[w]['scrolls (all four)'] += G.met['a scroll'] == 4
    keys = ['the pool (found)', 'the ring (Poseidon)', 'the honey', 'the shell (found)', 'the plan (shell)', 'Hecate (found)', 'the torch (Hecate)', 'the tablet', 'the sword',
            "Hermes's idol", "Hermes's altar (idol set)", 'the crown', 'a captive freed', 'a fresco', 'scrolls (any)', 'scrolls (all four)', 'axes (all twelve)']
    print(f'{n} labyrinths: the games in which each was met or used')
    print(f'{"":28s}' + ''.join(f'{w:>10s}' for w in ways))
    for k in keys:
        print(f'{k:28s}' + ''.join(f'{100 * res[w][k] / n:9.0f}%' for w in ways))
    print(f'{"captives freed (median)":28s}' + ''.join(f'{statistics.median(caps[w]):10.0f}' for w in ways))
    print(f'{"thread left at him (med)":28s}' + ''.join(f'{statistics.median(left[w]):10.0f}' for w in ways))
    print(f'{"reached his chamber":28s}' + ''.join(f'{100 * there[w] / n:9.0f}%' for w in ways))
    print(f'{"the thread reached him":28s}' + ''.join(f'{100 * tied[w] / n:9.1f}%' for w in ways))
    print(f'{"thread left: the least":28s}' + ''.join(f'{min(low[w]):10d}' for w in ways))
    print('into the chamber (median):')
    print(f'{"  axes (of 12)":28s}' + ''.join(f'{statistics.median(axes[w]):10.0f}' for w in ways))
    print(f'{"  scrolls":28s}' + ''.join(f'{statistics.median(scr[w]):10.0f}' for w in ways))
    print(f'{"  rooms walked (the time)":28s}' + ''.join(f'{statistics.median(walk[w]):10.0f}' for w in ways))
    print('the escape (his thread back):')
    print(f'{"  rooms (median)":28s}' + ''.join(f'{statistics.median(esc[w]):10.0f}' for w in ways))
    print(f'{"  over 36 (the clock capped)":28s}' + ''.join(f'{100 * sum(1 for x in esc[w] if x > 36) / n:9.0f}%' for w in ways))
    print(f'{"Hecate nearer than the honey":28s}' + ''.join(f'{100 * hn[w] / n:9.0f}%' for w in ways))
    print(f'{"  over 50 (250 s too short)":28s}' + ''.join(f'{100 * sum(1 for x in esc[w] if x > 50) / n:9.0f}%' for w in ways))

if __name__ == '__main__':
    main()
