# survey.py: the generator's tuning (the owner's, 2026-12-18): many
# labyrinths made as the game makes them (art/maze.py), and for each sight
# how far off the way in (from the entrance to his chamber) it lies, in
# rooms walked: on the way, within 2, within 5, the round trip's median,
# and how often the round trip fits in the thread's spare (ROAM rooms:
# labyrinth.zt's spool, the way plus ROAM). The ones many (captives, axes,
# scrolls, frescoes) counted one by one.
#   python3 art/survey.py [N]          (in tests/zeta/games/knossos; N 500)
import collections, os, random, statistics, sys

here = os.path.dirname(os.path.abspath(__file__))
src = open(os.path.join(here, 'maze.py')).read()
g: dict = {'__name__': 'maze'}
exec(compile(src[:src.index('\nif __name__')], 'maze.py', 'exec'), g)
N, NR, E = int(g['N']), int(g['NR']), int(g['ENTRANCE'])
ROAM = 27                                   # (knossos.zt's: the spool's spare)

def survey(n, seed=7):
    rnd = random.Random(seed)
    off = collections.defaultdict(list)
    for _ in range(n):
        m = g['Maze'](rnd.randrange(1, 65536))
        def nb(r):
            d = m.doors(r); o = []
            if d & 1: o.append(r - 1)
            if d & 2: o.append(r + 1)
            if d & 4: o.append(r - N)
            if d & 8 and r < NR - N: o.append(r + N)
            return o
        def bfs(srcs):
            D = {s: 0 for s in srcs}; q = collections.deque(srcs)
            while q:
                r = q.popleft()
                for x in nb(r):
                    if x not in D: D[x] = D[r] + 1; q.append(x)
            return D
        De, Dl = bfs([E]), bfs([m.lair])
        way = [r for r in De if De[r] + Dl.get(r, 999) == De[m.lair]]
        Dw = bfs(way)
        def put(name, rooms):
            for r in rooms:
                if r is not None and r != 255 and r in Dw: off[name].append(Dw[r])
        put('the pool (the ring)', [m.pool])
        put('the storeroom (the honey)', [m.store])
        put("the scribe's tablet", [m.tablet])
        put("Daedalus's shell", [m.shell])
        put("the sword's bones", [m.sword])
        put("Hecate's lamp", [m.hecate])
        put("Hermes's idol (its jar)", [m.idol])
        put("Hermes's altar", [m.altar])
        put('the dancing floor', [m.dance])
        put('the crown maidens (two)', m.captives[:2])
        put('a captive (thirteen)', m.captives)
        put('an axe (twelve)', m.labs)
        put('a scroll', m.scrolls)
        put('a fresco', m.frescoes)
    return off

def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 500
    off = survey(n)
    print(f'{n} labyrinths; rooms off the way in (one way), the round trip in rooms, its fit in the spare ({ROAM})')
    print(f'{"":30s} {"on way":>7s} {"<=2":>6s} {"<=5":>6s} {"trip med":>9s} {"fits":>6s}')
    for name, v in off.items():
        k = len(v)
        pc = lambda c: f'{100 * sum(1 for x in v if c(x)) / k:5.0f}%'
        print(f'{name:30s} {pc(lambda x: x == 0):>7s} {pc(lambda x: x <= 2):>6s} {pc(lambda x: x <= 5):>6s} '
              f'{2 * statistics.median(v):9.0f} {pc(lambda x: 2 * x <= ROAM):>6s}')

if __name__ == '__main__':
    main()
