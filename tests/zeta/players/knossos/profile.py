"""Knossos played by a profile (the owner's, 2026-12-19: autonomous players
for the game's balance, mynos-4zav.73), on the native emulator (a build
of tests/zeta/run_zx.ml with ocamlopt: the same frames, 26 times faster):
   python3 profile.py RUN_ZX DIR SEED PROFILE      (DIR: knossos.z80, .sym)
   speed    the speedrunner: the Minotaur's call, the gates' levers, nothing
            else sought (what lies on the way still met)
   explore  the explorer: what his map shows him (the game's own marks,
            mark_r: the sights a freed captive told of; the ring set:
            Poseidon's captives and the sword's bones), sought while the
            thread allows; any captive met freed; the honey to the shell or
            to Hecate, whichever first
Then the duel, the escape. One line of JSON: what was met and used, the
duel's and the escape's ends, the game's time."""
import json, os, sys
from emu import Emu
from player import Player, Tour, duel, escape, log, load_scenes, CLOSEUPS, NR

run_zx, here, seed, profile = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
load_scenes(os.path.join(here, 'knossos.sym'))
CLOSEUPS = tuple(CLOSEUPS) + ('Daedalus',)

class MapTour(Tour):
    """the explorer: his map's marks his targets"""
    def __init__(self, p):
        super().__init__(p, trap=False, honey='any', pool=True)

    def targets(self):
        e = self.e
        t = []
        marks = e.peek('g_mark_r', NR)
        rooms = {k: e.peek('g_' + k) for k in ('pool_room', 'store_room', 'tab_room', 'shell_room', 'sword_room',
                                              'hecate_room', 'idol_room', 'altar_room')}
        scr = e.peek('g_scroll_room', 4); sg = e.peek('g_scrolls_got')
        honey, threaded, torch = e.peek('g_has_honey'), e.peek('g_threaded'), e.peek('g_has_torch')
        used_honey = threaded or torch
        for r in range(NR):
            if marks[r] != 1: continue
            if r == rooms['pool_room'] and not e.peek('g_ring_set') and ('pool', r) not in self.seen: t.append(('pool', r))
            if r == rooms['tab_room'] and not e.peek('g_has_tablet'): t.append(('tablet', r))
            if r == rooms['store_room'] and not (honey or used_honey): t.append(('store', r))
            if r == rooms['shell_room'] and honey: t.append(('shell', r))
            if r == rooms['hecate_room'] and honey: t.append(('hecate', r))
            if r == rooms['sword_room'] and not e.peek('g_duel_sword'): t.append(('sword', r))
            if r == rooms['idol_room'] and not e.peek('g_has_idol'): t.append(('jar', r))
            if r == rooms['altar_room'] and e.peek('g_has_idol') and not e.peek('g_idol_set'): t.append(('altar', r))
            for k, sr in enumerate(scr):
                if r == sr and not sg & (1 << k): t.append(('scroll', r))
        if e.peek('g_ring_set'):
            freed = e.peek('g_cap_freed') | (e.peek('g_cap_freed+1') << 8)
            for k, r in enumerate(e.peek('g_cap_room', 13)):
                if not freed & (1 << k) and e.peek('g_spool') > 0: t.append(('captive', r))
            if not e.peek('g_duel_sword'): t.append(('sword', rooms['sword_room']))
        return t

    def sights(self, r):
        e, p = self.e, self.p
        # (the honey: to whichever of the shell and Hecate comes first)
        self.honey = 'shell' if r == e.peek('g_shell_room') else 'hecate' if r == e.peek('g_hecate_room') else 'any'
        # (the pool: one dive, with a life to spare; failed, not again)
        self.pool = ('pool', r) not in self.seen and e.peek('g_lives') >= 2
        did = super().sights(r)
        # any captive here, freed while the thread lasts (Tour: the crown's three)
        caps = e.peek('g_cap_room', 13)
        freed = e.peek('g_cap_freed') | (e.peek('g_cap_freed+1') << 8)
        for k, cr in enumerate(caps):
            if cr == r and not freed & (1 << k) and ('captive', r) not in self.seen and p.scene() == 'Play':
                self.seen.add(('captive', r))
                # (from whichever side of the middle is floor: a pit or
                # spikes may lie on one, the cross's)
                kind = p.floor()
                for cell, spot, key in (((3, 4), (52, 60), '7'), ((3, 2), (52, 36), '6'), ((2, 3), (36, 50), '8'), ((4, 3), (64, 50), '5')):
                    if kind.get(cell) != 'floor': continue
                    if not p.walk_to_cell(r, cell): continue
                    p.go_to(*spot, r, tol=2)
                    for _ in range(10):
                        e.run(3, key)
                        if p.scene() in ('Maiden', 'Youth'): break
                    break
                if p.scene() in ('Maiden', 'Youth'):
                    log(f'  a captive freed, room {r}'); self.back_to_play(); p.settle(); did.append('captive')
        return did

def main():
    env = dict(os.environ, SERVE='1', MODEL='128', SYM='knossos.sym')
    e = Emu([run_zx, os.environ.get('MYNOS_ROOT', here), 'knossos.z80', '0'], env=env, cwd=here)
    e.run(30)
    e.poke('g_maze_seed', seed & 255)
    e.poke('g_maze_seed+1', seed >> 8)
    rec = os.environ.get('REC')             # (an RZX of the game: REC=file; the owner's to watch)
    if rec: e.cmd('rec start')
    p = Player(e)
    while p.scene() != 'Play':
        p.press_on()
    for _ in range(100):                    # (Play begun: till he stands in the courtyard, placed)
        r, x, y, *_ = p.hero()
        if (x, y) != (0, 0): break
        e.run(4, '-')
    res = MapTour(p).run() if profile == 'explore' else p.labyrinth()
    out = {'seed': seed, 'profile': profile, 'labyrinth': res}
    pk = lambda a: e.peek(a)
    out['thread_reached'] = pk(f'g_came+{pk("g_lair")}') != 0
    out['spool_left'] = pk('g_spool')
    for _ in range(10):
        if p.scene() == 'Fight': break
        p.press_on()
    out['met'] = {k: pk('g_' + v) for k, v in (('tablet', 'has_tablet'), ('torch', 'has_torch'), ('plan', 'threaded'),
                  ('ring', 'ring_set'), ('idol', 'has_idol'), ('hermes', 'idol_set'), ('crown', 'has_crown'),
                  ('sword', 'duel_sword'), ('axes', 'axes'), ('scrolls', 'scrolls_got'), ('lives', 'lives'))}
    out['met']['captives'] = bin(pk('g_cap_freed') | (pk('g_cap_freed+1') << 8)).count('1')
    out['met']['honey'] = int(bool(pk('g_has_honey') or pk('g_threaded') or pk('g_has_torch')))
    out['duel'] = duel(p) if p.scene() == 'Fight' else p.scene()
    out['hp'] = pk('f_Fighter_hp')
    out['escape'] = escape(p) if p.scene() in ('Escape', 'Shaking') else p.scene()
    if out['escape'] == 'Escaped': e.run(100, '-')   # (the last screen's figures: worked out after its picture)
    out['time'] = [pk('g_t_m'), pk('g_t_s')]
    out['frames'] = e.frame
    if rec:
        e.run(200, '-')
        e.cmd(f'rec save {rec}')
    e.close()
    print(json.dumps(out))

if __name__ == '__main__':
    main()
