"""Knossos played through, recorded (tests/zeta/players/knossos/play.sh):
   python3 play.py ROOT SEED OUT.rzx [tour]   (ROOT: the repository; OUT
   inside the container, from its tests/zeta/_t_player). tour: the levers,
   then what the labyrinth has to show within the thread (the maps on the
   gates' signs, the frescoes, the bones, the scrolls, the axes, Hermes's
   idol and altar, the false lever), then the lair; else the shortest way.
   review: the tour, and the duel played to be watched (duel_show: his
   every move let through once, a parry too soon, the leap over the bull);
   the tour's also the reviewer's sights (the owner's, 2026-12-18): the
   maidens in the dark (the crown), the sword's bones, the tablet, the
   storeroom, the honey given to Hecate. review2: the same, the honey
   threading Daedalus's shell instead, and the pool (the dive, the ring,
   Poseidon's altar): two games, the honey's two uses.
   Exit 0 if he escaped."""
import os, sys
from emu import Emu
from player import Player, Tour, duel, duel_show, escape, log, load_scenes

root, seed, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
load_scenes(os.path.join(root, 'tests/zeta/_t_player/knossos.sym'))
mode = sys.argv[4] if len(sys.argv) > 4 else ''
tour = mode in ('tour', 'review', 'review2', 'die-spikes', 'die-drown')
ENDS = ('Lost', 'Drowned', 'Over', 'Collapse')    # (the death endings' screens)
def ending(res):
    """a death's ending reached: its screen and its cue a while, the recording saved"""
    e.run(500, '-')
    sc = p.scene()
    log(e.cmd(f'rec save {out}'), 'scene', sc)
    e.close()
    sys.exit(0 if sc in ENDS or res in ENDS else 1)
env = dict(os.environ, CONTAINER_STDIN='1')
e = Emu([os.path.join(root, 'tools/in-container.sh'), 'dev', 'sh', '-c',
         'cd tests/zeta/_t_player && SERVE=1 MODEL=128 SYM=knossos.sym exec ocamlrun run_zx.byte /mynos knossos.z80 0'],
        env=env, cwd=root)
# the labyrinth's seed (a test's poke, as the scenarios'), then the recording:
# a replay cannot make a poke, so it begins after it
e.run(30)
e.poke('g_maze_seed', seed & 255)
e.poke('g_maze_seed+1', seed >> 8)
e.cmd('rec start')
p = Player(e)
while p.scene() != 'Play':
    p.press_on()
log('the labyrinth from frame', e.frame)
res = Tour(p, stumble={'review': 1, 'die-spikes': 3}.get(mode, 0), honey={'review': 'hecate', 'review2': 'shell'}.get(mode),
           pool=mode in ('review2', 'die-drown'), drown=mode == 'die-drown').run() if tour else p.labyrinth()
log('labyrinth:', res, 'frame', e.frame)
if p.scene() in ENDS: ending(p.scene())
for _ in range(10):
    if p.scene() == 'Fight':
        break
    p.press_on()
if mode == 'die-duel':
    # (a death's recording: Theseus does nothing; each duel lost a life, the
    # last the game)
    for _ in range(3000):
        e.run(20, '-')
        if p.scene() in ENDS: ending(p.scene())
res = duel_show(p, safe=40) if mode in ('review', 'review2') else duel(p)   # (40: a parry costs him now)
log('duel:', res, 'frame', e.frame, 'his health', e.peek('f_Fighter_hp'))
if mode == 'die-collapse':
    # (a death's recording: in the escape he waits; the palace falls)
    for _ in range(3000):
        if p.scene() == 'Shaking': p.press_on()
        e.run(20, '-')
        if p.scene() in ENDS: ending(p.scene())
# (the thread's length from his chamber to the entrance, came[] followed
# back: the escape's clock to be measured against it)
came = e.peek('g_came', 129); r = e.peek('g_lair'); n = 0
while r != 127 and n < 200:
    d = came[r]
    if d == 0: break
    r = {1: r - 1, 2: r + 1, 3: r - 16, 4: r + 16}[d]; n += 1
log('escape: thread', n, 'rooms, from frame', e.frame)
res = escape(p)
log('escape:', res, 'frame', e.frame, 'seconds left', e.peek('g_left'))
e.run(60, '-')
log(e.cmd(f'rec save {out}'), 'scene', p.scene())
won = p.scene() == 'Escaped'
e.close()
sys.exit(0 if won else 1)
