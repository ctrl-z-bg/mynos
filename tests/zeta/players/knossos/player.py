"""Knossos played from its memory (mynos-4h2w, the owner's: a playthrough
recorded as an RZX, replayed as a test). The labyrinth read from the
game (cell[]: each room's doors and distance from the lair; gate_of[], the
levers; came[] and spool: the thread), routes of the fewest new rooms (the
thread's length), a gate's lever first when it is shut (never the false
one's); a room crossed on its 7x7 floor (zi_rbuf: a pit, spikes, rubble
jumped only if there is no way round), the game given the frames it
takes to draw a room; the duel by the Minotaur's state (his blow's height,
his wind-up's countdown: the parry raised when it is 2, held till he
staggers, then the blow where he is open); the escape out by each room's
first door (came[]), then to Ariadne."""
import heapq, os

N = 8
ENTRANCE, OUTSIDE = 127, 128                 # (16 x 8 rooms: mynos-4zav.58; 63, 64 in 8 x 8)
N, NR, NLOCKS = 16, 128, 3
FLOOR = {2, 8, 9, 10, 13, 16, 17, 12, 23, 24, 25, 26}   # slab, thread, turns, grass, the dancing floor's tiles
BONES = {18, 19}
HAZARD = {0, 3, 7}                          # a pit, spikes, a fallen stone's rubble (jumped over)
KEY = {(-1, 0): '5', (1, 0): '8', (0, -1): '7', (0, 1): '6'}
DOOR_DIR = {1: (-1, 0), 2: (1, 0), 3: (0, -1), 4: (0, 1)}
DOOR_CELL = {1: (0, 3), 2: (6, 3), 3: (3, 0), 4: (3, 6)}
SCENE = {}                                  # a scene's number: its name (the build's zt_scene_NAME: load_scenes)

def load_scenes(sym):
    """the scenes' numbers from the build's symbols (a close-up added
    numbers those after it anew)"""
    for l in open(sym):
        n, _, v = l.partition(':')
        if n.startswith('zt_scene_'): SCENE[int(v.split()[-1], 16)] = n[9:]

def log(*a):
    print(*a, flush=True)

class Player:
    def __init__(self, e):
        self.e = e
        self.fails = {}             # (room, door): crossings failed (two: the door avoided)

    # ---- what the game knows ----
    def scene(self):
        return SCENE.get(self.e.peek('g_zt_scene'), '?')

    def hero(self):
        s = self.e.peeks(['g_room', 'f_Hero_wx', 'f_Hero_wy', 'f_Hero_wz', 'g_zt_scene', 'g_dying'])
        return s['g_room'], s['f_Hero_wx'], s['f_Hero_wy'], s['f_Hero_wz'], SCENE.get(s['g_zt_scene'], '?'), s['g_dying']

    def maze(self):
        e = self.e
        self.cell = e.peek('g_cell', NR)
        self.dist = e.peek('g_dist', NR)
        self.gate = e.peek('g_gate_of', NR + 1)
        self.pulled = e.peek('g_pulled')
        self.lair = e.peek('g_lair')
        self.came = e.peek('g_came', NR + 1)
        self.spool = e.peek('g_spool')
        self.lever_room = e.peek('g_lever_room', NLOCKS)

    def door_open(self, room, d):
        """as the game has it: a door's passage, a gate shut till its lever is pulled"""
        c, g, pulled = self.cell, self.gate[room], self.pulled
        up = lambda k: k >= 0 and pulled & (1 << k)
        here, beyond = (g & 3) - 1, ((g >> 2) & 3) - 1
        if room == OUTSIDE:
            return d == 3
        if here >= 0 and d == (3 if g & 0x40 else 1):
            return up(here)
        if beyond >= 0 and d == (4 if g & 0x80 else 2):
            return up(beyond)
        if d == 1: return room % N != 0 and c[room - 1] & 64 != 0
        if d == 2: return room % N != N - 1 and c[room] & 64 != 0
        if d == 3: return room >= N and c[room - N] & 128 != 0
        return (room < NR - N and c[room] & 128 != 0) or room == ENTRANCE

    @staticmethod
    def beyond(room, d):
        if room == OUTSIDE: return ENTRANCE
        if room == ENTRANCE and d == 4: return OUTSIDE
        return room + {1: -1, 2: 1, 3: -N, 4: N}[d]

    def route(self, start, goal, thread=True):
        """the doors to take: fewest new rooms first (the thread's length),
        then fewest rooms; thread=False, fewest rooms (the escape)"""
        dist = {start: (0, 0)}
        prev = {}
        q = [(0, 0, start)]
        while q:
            nw, ln, r = heapq.heappop(q)
            if r == goal:
                break
            if (nw, ln) > dist[r]:
                continue
            for d in (1, 2, 3, 4):
                if r == ENTRANCE and d == 4 and goal != OUTSIDE:
                    continue
                if not self.door_open(r, d) or self.fails.get((r, d), 0) >= 2:
                    continue
                n = self.beyond(r, d)
                cost = (nw + (1 if thread and n < NR and self.came[n] == 0 else 0), ln + 1)
                if n not in dist or cost < dist[n]:
                    dist[n] = cost
                    prev[n] = (r, d)
                    heapq.heappush(q, (cost[0], cost[1], n))
        if goal not in dist:
            return None, None
        doors, r = [], goal
        while r != start:
            p, d = prev[r]
            doors.append(d)
            r = p
        return doors[::-1], dist[goal][0]

    # ---- a room's floor ----
    def floor(self):
        rb = self.e.peek('zi_rbuf', 98)
        l0, l1 = rb[:49], rb[49:]
        kind = {}
        for y in range(7):
            for x in range(7):
                a, b = l0[y * 7 + x], l1[y * 7 + x]
                if b != 0: kind[(x, y)] = 'solid'
                elif a in FLOOR: kind[(x, y)] = 'floor'
                elif a in BONES: kind[(x, y)] = 'bones'
                elif a == 7: kind[(x, y)] = 'rubble'       # (a fallen stone's: a block a layer high, jumped onto)
                elif a == 4: kind[(x, y)] = 'rubble'       # (a larnax alone, 12 high: as the rubble, jumped onto, walked off)
                elif a in HAZARD: kind[(x, y)] = 'hazard'
                else: kind[(x, y)] = 'solid'
        return kind

    def cell_path(self, kind, a, b):
        """cells from a to b: walking (bones dearer), a jump over one hazard"""
        dist, prev = {a: 0}, {}
        q = [(0, a)]
        while q:
            dd, c = heapq.heappop(q)
            if c == b: break
            if dd > dist[c]: continue
            for (dx, dy) in KEY:
                n = (c[0] + dx, c[1] + dy)
                steps = []
                if kind.get(n) in ('floor', 'bones'):
                    steps.append((n, 1 if kind[n] == 'floor' else 6, None))
                elif kind.get(n) == 'rubble':
                    # (a fallen stone: walked along from another, else jumped onto)
                    steps.append((n, 1, None) if kind.get(c) == 'rubble' else (n, 6, ('onto', (dx, dy))))
                elif kind.get(n) == 'hazard':
                    n2 = (c[0] + 2 * dx, c[1] + 2 * dy)
                    if kind.get(n2) in ('floor', 'bones'):
                        steps.append((n2, 20, (dx, dy)))    # (a jump only with no way round: 8, a spike's jump was taken to save two steps, and missed)
                for m, w, jump in steps:
                    nd = dd + w
                    if m not in dist or nd < dist[m]:
                        dist[m] = nd; prev[m] = (c, jump); heapq.heappush(q, (nd, m))
        if b not in dist:
            return None
        out, c = [], b
        while c != a:
            p, jump = prev[c]
            out.append((c, jump))
            c = p
        return out[::-1]

    # ---- moving ----
    def go_to(self, tx, ty, room, tol=1, exact=False):
        """walk straight to (tx, ty): x first then y (the path's steps are straight);
        within half his pace (Hermes's gift: 4 units a step, a 2-unit mend not
        made), but exact (a doorway's line-up)"""
        if not exact: tol = max(tol, self.e.peek('g_swift') // 2)
        stuck = 0
        last = None
        for _ in range(400):
            r, x, y, z, sc, dying = self.hero()
            if sc in ('Youth', 'Maiden'):
                self.met()                  # (a captive on the way: their close-up, then on)
                continue
            if r != room or sc not in ('Play', 'Escape') or dying:
                return False
            dx, dy = tx - x, ty - y
            if abs(dx) <= tol and abs(dy) <= tol:
                self.e.run(1, '-')
                return True
            xfirst = abs(dx) > tol and (abs(dy) <= tol or abs(dx) >= abs(dy))
            # (blocked along one: the other a step, if it has a way to go:
            # a few units off the row, his box caught a block beside it)
            if stuck and (abs(dx) > tol and abs(dy) > tol): xfirst = not xfirst
            if xfirst:
                k, d = ('8' if dx > 0 else '5'), abs(dx)
            else:
                k, d = ('6' if dy > 0 else '7'), abs(dy)
            n = max(1, min(18, (3 * d) // 2 - 1))     # (3 units every 4 or 5 frames)
            if d <= 6 and self.e.peek('g_lr'):
                # a dark room's loop some 6 frames: a short press missed, a
                # long one overshoots; held till he moves, one step
                self.press(k, 1, (x, y))
            else: self.e.run(n, k)
            if (x, y) == last:
                stuck += 1
                if stuck > 4:
                    log(f'  stuck at ({x},{y}) going to ({tx},{ty}) in room {r}')
                    return False
            else:
                stuck = 0
            last = (x, y)
        return False

    def press(self, k, n, at):
        """k held till he moves from at (a turn, or a loop that read the
        keys before it was pressed: a dark room's some 6 frames, a lit one's
        4 or 5), then n frames in all at most"""
        for i in range(12):
            self.e.run(1, k)
            if self.hero()[1:3] != at:
                break
        if n > 1: self.e.run(n - 1, k)

    def jump(self, d, room):
        """over a hazard to the floor beyond, or (('onto', d)) onto a fallen
        stone's rubble, a layer high (12): landed, he stops there"""
        onto = d[0] == 'onto'
        if onto: d = d[1]
        k = KEY[d]
        self.e.run(2, 'SPACE+' + k)
        last = None
        for _ in range(60):
            self.e.run(2, k)
            r, x, y, z, sc, dying = self.hero()
            if r != room or dying: return False
            if z == 0:
                return True
            if onto and z == 12 and last == 12:
                return True
            last = z
        return True

    def cross_room(self, room, door):
        """from where he stands to the door, then through it"""
        self.step_down(room)
        r, x, y, z, sc, dying = self.hero()
        kind = self.floor()
        here = ((x + 7) >> 4, (y + 7) >> 4)
        goal = DOOR_CELL[door]
        path = self.cell_path(kind, here, goal)
        if path is None:
            log(f'  no way on the floor of room {room} from {here} to door {door}')
            rb = self.e.peek('zi_rbuf', 98)
            for yy in range(7): log('    ' + ' '.join('%2d/%-2d' % (rb[yy * 7 + xx], rb[49 + yy * 7 + xx]) for xx in range(7)))
            return False
        for c, jump in path:
            if jump:
                # to the cell's edge, then over
                if not self.jump(jump, room):
                    return False
            elif c == goal:
                # the doorway's own cell: lined up across it only, then
                # through at once (below); aimed at along the way, an
                # overshoot mended back out of the room just entered
                # (at 49, within 1: his box, 14 across, through the
                # doorway's 16 at 48 to 50; at 51 its far edge in the wall
                # beside it, lit rooms' timing found it, the crown worn)
                r2, x2, y2, *_ = self.hero()
                if door in (3, 4): self.go_to(49, y2, room, tol=1, exact=True)
                else: self.go_to(x2, 49, room, tol=1, exact=True)
                break
            else:
                if not self.go_to(16 * c[0] + 2, 16 * c[1] + 2, room, tol=1):
                    r2, *_ = self.hero()
                    if r2 != room:
                        self.settle()
                        return True
                    return False
        # through the doorway
        k = KEY[DOOR_DIR[door]]
        for _ in range(60):
            self.e.run(2, k)
            r2, x, y, z, sc, dying = self.hero()
            if r2 != room or sc not in ('Play', 'Escape'):
                self.e.keys = '-'
                self.settle()
                return True
        return False

    def met(self):
        """a captive walked into (mynos-4zav.67), or any close-up: a moment,
        then SPACE back where he stood"""
        bx, by = self.e.peek('g_back_x'), self.e.peek('g_back_y')
        for _ in range(30):
            if self.scene() not in CLOSEUPS: break
            self.e.run(40, '-'); self.e.run(6, 'SPACE'); self.e.run(4, '-')
        self.settle()
        f = self.e.peek('g_cap_freed', 2)
        log(f'  a captive met, room {self.e.peek("g_room")} at ({bx},{by}), back at {self.hero()[1:3]}: spool {self.e.peek("g_spool")}, '
            f'gone home {bin(f[0] | f[1] << 8).count("1")}, crown {self.e.peek("g_has_crown")}')

    def settle(self):
        """a room entered: the game draws it (some 20 frames), then puts him at
        its door (ex, ey): till then his place reads the last room's"""
        for _ in range(40):
            self.e.run(2, '-')
            s = self.e.peeks(['f_Hero_wx', 'f_Hero_wy', 'g_ex', 'g_ey', 'g_zt_scene'])
            if SCENE.get(s['g_zt_scene']) not in ('Play', 'Escape') or (s['f_Hero_wx'], s['f_Hero_wy']) == (s['g_ex'], s['g_ey']):
                return

    def step_down(self, room):
        """on a larnax's top (its labrys taken: z 12): down beside it, onto
        a floor cell round it (walked off: he lands there)"""
        r, x, y, z, sc, dying = self.hero()
        if z == 0: return True
        kind = self.floor()
        c = ((x + 7) >> 4, (y + 7) >> 4)
        # (a side whence the room's middle is reached first: a corner
        # walled in by the larnax and a column was taken, and kept him)
        sides = [d for d in ((1, 0), (0, 1), (-1, 0), (0, -1)) if kind.get((c[0] + d[0], c[1] + d[1])) == 'floor']
        sides.sort(key=lambda d: 0 if self.cell_path(kind, (c[0] + d[0], c[1] + d[1]), (3, 3)) is not None else 1)
        for d in sides:
            k = KEY[d]
            for _ in range(30):
                self.e.run(2, k)
                if self.hero()[3] == 0: break
            self.e.run(6, '-')
            return self.hero()[3] == 0
        return False

    def walk_to_cell(self, room, cell):
        """over the floor (round pits, over them if need be) to a cell's middle"""
        self.step_down(room)
        r, x, y, z, sc, dying = self.hero()
        path = self.cell_path(self.floor(), ((x + 7) >> 4, (y + 7) >> 4), cell)
        if path is None:
            log(f'  no way on the floor of room {room} to {cell}')
            return False
        for c, jump in path:
            if jump:
                if not self.jump(jump, room): return False
            elif not self.go_to(16 * c[0] + 2, 16 * c[1] + 2, room, tol=1):
                return False
        return True

    def pull_lever(self, room):
        if room == self.e.peek('g_dance_room'):
            return self.dance(room)
        if not self.walk_to_cell(room, (1, 4)) or not self.go_to(17, 64, room, tol=2):
            log(f'  the lever of room {room} not reached: he is at {self.hero()}')
            return False
        for _ in range(8):                  # (flat against the wall: x 16, as pull() wants)
            if self.hero()[1] <= 16: break
            r0, x0, y0, *_ = self.hero()
            self.press('5', 4, (x0, y0))
        self.e.run(8, 'SPACE'); self.e.run(4, '-')     # (8: a dark room's loop some 6 frames, a shorter press missed)
        self.maze()
        log(f'  lever pulled in room {room}: pulled {self.pulled}')
        return True

    def dance(self, room):
        """Ariadne's dancing floor (mynos-4zav.68), the middle gate's lever
        room: its tiles in the dancers' order (g_dance_order), each walked
        to round the others (one stepped on out of turn begins it again)"""
        order = self.e.peek('g_dance_order', 4)
        tiles = [(2 + 2 * (t & 1), 2 + (t & 2)) for t in range(4)]
        for t in order:
            kind = self.floor()
            for u in range(4):
                if u != t: kind[tiles[u]] = 'solid'
            r, x, y, *_ = self.hero()
            path = self.cell_path(kind, ((x + 7) >> 4, (y + 7) >> 4), tiles[t])
            if path is None:
                log(f'  no way on the dancing floor of room {room} to {tiles[t]}')
                return False
            for c, jump in path:
                if not self.go_to(16 * c[0] + 2, 16 * c[1] + 2, room, tol=1):
                    return False
        self.e.run(10, '-')
        self.maze()
        log(f'  danced in room {room}: pulled {self.pulled}')
        return self.pulled & 2 != 0

    # ---- the screens ----
    def press_on(self):
        self.e.run(6, 'SPACE'); self.e.run(30, '-')

    def labyrinth(self, max_rooms=80):
        """to the Minotaur's room: the levers the gates in the way need"""
        for _ in range(max_rooms):
            r, x, y, z, sc, dying = self.hero()
            if sc != 'Play':
                return sc
            if dying:
                self.e.run(20, '-'); continue
            self.maze()
            doors, new = self.route(r, self.lair)
            target = self.lair
            if doors is None:
                # a gate in the way: the nearest lever not pulled (never the false one)
                best = None
                for k, lr in enumerate(self.lever_room):
                    if lr == 255 or self.pulled & (1 << k): continue
                    if r == lr:
                        best = (0, [], lr); break
                    d2, n2 = self.route(r, lr)
                    if d2 is not None and (best is None or (n2, len(d2)) < best[0:1] + (len(best[1]),)):
                        best = (n2, d2, lr)
                if best is None:
                    log(f'room {r}: no way to the lair, no lever to reach'); return 'stuck'
                if best[2] == r:
                    log(f'room {r}: its lever')
                    if not self.pull_lever(r): return 'stuck'
                    continue
                doors, target = best[1], best[2]
            log(f'room {r} ({x},{y}) spool {self.spool}: to {target} by doors {doors} ({new if target == self.lair else "?"} new)')
            if not self.cross_room(r, doors[0]):
                r2, *_ = self.hero()
                if self.scene() in CLOSEUPS:
                    # (walked into a gate's sign, a fresco, bones on the way:
                    # its close-up a moment, then on)
                    log(f'  a close-up on the way in room {r}: {self.scene()}')
                    self.met()
                    continue
                if r2 == r:
                    log(f'  could not leave room {r} by door {doors[0]}')
                    self.fails[(r, doors[0])] = self.fails.get((r, doors[0]), 0) + 1
                    if self.fails[(r, doors[0])] < 2: continue
                    try: self.e.cmd(f"png {os.environ.get('STUCK_DIR', '/mynos/rzxt')}/stuck{r}.png")
                    except RuntimeError: pass
                    continue                # (the door avoided now: another way, if any)
        return 'too long'

# ---- the tour: what the labyrinth has to show (the owner's: the maps,
# the close-ups, the levers), within the thread ----
CLOSEUPS = ('Plan', 'Fresco', 'Bones', 'Hermes', 'Youth', 'Maiden', 'Hecate', 'Poseidon')
REVIEW = ('maiden', 'sword', 'tablet', 'store', 'hecate', 'shell', 'pool')   # (the review modes' sights, sought first)

class Tour:
    def __init__(self, p, trap=True, stumble=False, honey=None, pool=False, drown=False):
        self.p, self.e = p, p.e
        self.honey = honey          # the honey's use (mynos-4zav.71, .72): 'hecate' or 'shell'; None, the storeroom not visited
        self.pool = pool            # the pool (mynos-4zav.70): the dive, the ring, Poseidon's altar
        self.drown = drown          # (a death's recording: under water till the air is gone, again, the last life too)
        self.seen = set()           # (kind, room) done
        self.tried = {}             # (kind, room): times set out for (two at most)
        self.going = None           # (kind, room) set out for last
        self.stumble = stumble      # a life lost on spikes once, as a first visit would
        self.trap = trap

    def back_to_play(self):
        """a close-up shown: a moment, then SPACE (or its time) back"""
        for _ in range(30):
            sc = self.p.scene()
            if sc not in CLOSEUPS:
                return sc
            self.e.run(40, '-'); self.e.run(6, 'SPACE'); self.e.run(4, '-')
        return self.p.scene()

    def targets(self):
        """the rooms with something still to see, by kind"""
        e, p = self.e, self.p
        t = []
        lock = e.peek('g_lock_room', NLOCKS)
        for r in lock:
            if r != 255 and ('sign', r) not in self.seen: t.append(('sign', r))
        for r in e.peek('g_fresco_room', 5):
            if r != 255 and ('fresco', r) not in self.seen: t.append(('fresco', r))
        for r in e.peek('g_lab_room', 12):       # (taken: 255)
            if r != 255: t.append(('labrys', r))
        sg, scr = e.peek('g_scrolls_got'), e.peek('g_scroll_room', 4)
        for k, r in enumerate(scr):
            if not sg & (1 << k): t.append(('scroll', r))
        idol, iset = e.peek('g_has_idol'), e.peek('g_idol_set')
        if not idol and e.peek('g_idol_room') != 255: t.append(('jar', e.peek('g_idol_room')))
        if idol and not iset: t.append(('altar', e.peek('g_altar_room')))
        # the reviewer's sights (the owner's, 2026-12-18): the two crown maidens
        # in the dark (the first met, the crown), the sword's bones, the tablet,
        # the storeroom, the honey's use, the pool
        if not e.peek('g_has_crown'):
            freed = e.peek('g_cap_freed')
            for k, r in enumerate(e.peek('g_cap_room', 2)):
                if not freed & (1 << k): t.append(('maiden', r))
        if not e.peek('g_duel_sword') and e.peek('g_sword_room') != 255: t.append(('sword', e.peek('g_sword_room')))
        if self.honey:
            if not e.peek('g_has_tablet'): t.append(('tablet', e.peek('g_tab_room')))
            elif not (e.peek('g_has_honey') or e.peek('g_threaded') or e.peek('g_has_torch')): t.append(('store', e.peek('g_store_room')))
            elif e.peek('g_has_honey'): t.append((self.honey, e.peek('g_hecate_room' if self.honey == 'hecate' else 'g_shell_room')))
        if self.pool and not e.peek('g_ring_set'): t.append(('pool', e.peek('g_pool_room')))
        if self.trap:
            for r in range(NR):                 # (the false levers: 0x40 and 0x80 alone, bits NLOCKS and NLOCKS + 1)
                if p.gate[r] in (0x40, 0x80) and not e.peek('g_pulled') & (3 << NLOCKS): t.append(('trap', r))   # (one shown: a life each)
        return t

    # ---- a room's sights, as he stands in it ----
    def sights(self, r):
        e, p = self.e, self.p
        did = []
        def closeup(kind):
            sc = self.back_to_play(); p.settle()
            did.append(kind); self.seen.add((kind, r))
            return sc
        # a scroll in the room's middle
        if e.peek('g_scr') != 255:
            if p.walk_to_cell(r, (3, 3)): did.append('scroll')
        # a labrys on a larnax: from beside it, a jump onto it
        if e.peek('g_lab') != 255:
            if self.labrys(r): did.append('labrys')
        # the gate's sign (its map), on its wall
        g = p.gate[r]
        if g & 3 and ('sign', r) not in self.seen:
            north = g & 0x40
            cell, spot, key = ((2, 1), (32, 18), '7') if north else ((1, 2), (18, 32), '5')
            self.seen.add(('sign', r))      # (tried once: no loop)
            if p.walk_to_cell(r, cell) and p.go_to(*spot, r, tol=1):
                for _ in range(10):
                    e.run(3, key)
                    if p.scene() == 'Plan': break
                if p.scene() == 'Plan':
                    log(f'  the map on the sign, room {r}'); closeup('sign')
        # a fresco on the north wall
        if r in e.peek('g_fresco_room', 3) and ('fresco', r) not in self.seen:
            self.seen.add(('fresco', r))
            if p.walk_to_cell(r, (4, 1)) and p.go_to(72, 18, r, tol=1):
                for _ in range(10):
                    e.run(3, '7')
                    if p.scene() == 'Fresco': break
                if p.scene() == 'Fresco':
                    log(f'  the fresco, room {r}'); closeup('fresco')
        # Hermes's jar, his altar
        if r == e.peek('g_idol_room') and not e.peek('g_has_idol'):
            if self.beside_and_space(r, 'g_jar_x', 'g_jar_y') and e.peek('g_has_idol'):
                log(f'  the idol found, room {r}'); did.append('jar')
        if r == e.peek('g_altar_room') and e.peek('g_has_idol') and not e.peek('g_idol_set'):
            if self.beside_and_space(r, 'g_alt_x', 'g_alt_y'):
                if p.scene() == 'Hermes':
                    log(f'  the idol set on the altar, room {r}'); closeup('altar')
        # a hero's bones
        if ('bones', r) not in self.seen:
            kind = p.floor()
            bones = [c for c, k in kind.items() if k == 'bones']
            if bones:
                self.seen.add(('bones', r))
                rr, x, y, *_ = p.hero()
                path = p.cell_path(kind, ((x + 7) >> 4, (y + 7) >> 4), bones[0])
                if path:
                    for c, jump in path:
                        if jump: p.jump(jump, r)
                        else: p.go_to(16 * c[0] + 2, 16 * c[1] + 2, r, tol=1)
                        if p.scene() == 'Bones': break
                    if p.scene() == 'Bones':
                        log(f'  the bones, room {r}'); closeup('bones')
        # a maiden in the dark (the first met gives the crown): walked up to
        if r in e.peek('g_cap_room', 3) and ('maiden', r) not in self.seen:
            self.seen.add(('maiden', r))
            p.walk_to_cell(r, (3, 4)); p.go_to(52, 60, r, tol=2)
            for _ in range(10):
                e.run(3, '7')
                if p.scene() in ('Maiden', 'Youth'): break
            if p.scene() in ('Maiden', 'Youth'):
                log(f'  a maiden in the dark, room {r}: crown {e.peek("g_has_crown")}'); closeup('maiden')
        # the scribe's tablet, in the room's middle
        if self.honey and r == e.peek('g_tab_room') and not e.peek('g_has_tablet'):
            self.seen.add(('tablet', r))
            if p.walk_to_cell(r, (3, 3)) and e.peek('g_has_tablet'):
                log(f'  the tablet, room {r}: the seal of jar {e.peek("g_honey_k")}'); did.append('tablet')
        # the storeroom: the jar under the tablet's seal, SPACE
        if self.honey and r == e.peek('g_store_room') and e.peek('g_has_tablet') and not (e.peek('g_has_honey') or e.peek('g_threaded') or e.peek('g_has_torch')):
            self.seen.add(('store', r))
            if self.beside_xy(r, (1, 2, 4, 5)[e.peek('g_honey_k')], 1) and e.peek('g_has_honey'):
                log(f'  the honey, room {r}'); did.append('store')
        # the honey's use: Hecate's lamp (her close-up), or Daedalus's shell
        if self.honey == 'hecate' and r == e.peek('g_hecate_room') and e.peek('g_has_honey'):
            self.seen.add(('hecate', r))
            if self.beside_xy(r, 2, 2) and p.scene() == 'Hecate':
                log(f'  the honey to Hecate, room {r}: her torch'); closeup('hecate')
        if self.honey == 'shell' and r == e.peek('g_shell_room') and e.peek('g_has_honey'):
            self.seen.add(('shell', r))
            if self.beside_xy(r, 2, 2) and e.peek('g_threaded'):
                log(f'  the shell threaded, room {r}: spool {e.peek("g_spool")}'); did.append('shell')
        # the pool: the dive, the ring, back up; the ring on Poseidon's altar
        if self.pool and r == e.peek('g_pool_room') and not e.peek('g_ring_set'):
            self.seen.add(('pool', r))
            if not e.peek('g_has_ring'): self.dive(r)
            if e.peek('g_has_ring') and not e.peek('g_diving') and p.scene() == 'Play':
                if self.beside_xy(r, 1, 1) and p.scene() == 'Poseidon':
                    log(f'  the ring on the altar, room {r}: Poseidon\'s map'); closeup('poseidon')
        # a stumble onto spikes (once): a life lost, back where he came in
        if self.stumble and r != ENTRANCE:
            rb = e.peek('zi_rbuf', 98)
            kind = p.floor()
            spikes = [(x, y) for y in range(7) for x in range(7) if rb[y * 7 + x] == 3 and rb[49 + y * 7 + x] == 0]
            for sx, sy in spikes:
                near = [(sx + dx, sy + dy) for dx, dy in ((-1, 0), (1, 0), (0, -1), (0, 1)) if kind.get((sx + dx, sy + dy)) == 'floor']
                if near and p.walk_to_cell(r, near[0]):
                    log(f'  onto the spikes, room {r}: lives {e.peek("g_lives")}')
                    p.go_to(16 * sx + 2, 16 * sy + 2, r, tol=2)
                    for _ in range(80):
                        e.run(5, '-')
                        if not e.peek('g_dying'): break
                    p.settle(); p.maze()
                    log(f'    lives {e.peek("g_lives")}')
                    self.stumble -= 1       # (True: once; a death's recording: its count)
                    did.append('spikes')
                    if self.p.scene() != 'Play': return did
                    break
        # the false lever: Daedalus's trap, a life
        if self.trap and g in (0x40, 0x80) and not e.peek('g_pulled') & (3 << NLOCKS):
            log(f'  the false lever, room {r}')
            p.pull_lever(r)
            for _ in range(60):
                e.run(10, '-')
                if not e.peek('g_dying'): break
            p.settle(); p.maze()
            did.append('trap')
        return did

    def beside_and_space(self, r, xs, ys):
        """beside a thing on the floor (a jar, the altar), SPACE"""
        e, p = self.e, self.p
        cx, cy = e.peek(xs), e.peek(ys)
        if cx == 255: return False
        # (facing it: SPACE acts on what he faces, the owner's)
        return self.beside_xy(r, cx, cy)

    def beside_xy(self, r, cx, cy):
        """beside the block at (cx, cy) (a jar, a lamp, an altar, the shell):
        walked to a free cell next to it, against it, SPACE"""
        e, p = self.e, self.p
        kind = p.floor()
        for dx, dy in ((0, 1), (1, 0), (-1, 0), (0, -1)):
            c = (cx + dx, cy + dy)
            if kind.get(c) == 'floor' and p.walk_to_cell(r, c):
                e.run(10, KEY[(-dx, -dy)]); e.run(2, '-')
                e.run(4, 'SPACE'); e.run(6, '-')
                return True
        return False

    def dive(self, r):
        """into the pool from its south side; on the drowned hall's floor to
        the ring's section and cell; back to the first section, SPACE held
        up to the surface"""
        e, p = self.e, self.p
        if not p.walk_to_cell(r, (3, 5)): return False
        for _ in range(40):
            e.run(2, '7')
            if e.peek('g_diving'): break
        if not e.peek('g_diving'): return False
        if self.drown:
            # (a death's recording: still under water till the air is gone,
            # cast up, in again, till the last life is the water's)
            while True:
                log(f'  under water, room {r}: lives {e.peek("g_lives")}, air {e.peek("g_air")}')
                for _ in range(400):
                    e.run(10, '-')
                    if not e.peek('g_diving') or p.scene() != 'Play': break
                if p.scene() != 'Play': return True
                p.settle()
                if not p.walk_to_cell(r, (3, 5)): return False
                for _ in range(40):
                    e.run(2, '7')
                    if e.peek('g_diving'): break
                if not e.peek('g_diving'): return False
        rs, rx, ry = e.peek('g_ring_sec'), e.peek('g_ring_x'), e.peek('g_ring_y')
        log(f'  into the pool, room {r}: the ring in section {rs} at ({rx},{ry}), air {e.peek("g_air")}')
        for _ in range(40):                     # (down to the floor)
            e.run(4, '-')
            if p.hero()[3] == 0: break
        if self.swim_to(rs) and e.peek('g_air') > 15:
            p.walk_to_cell(r, (rx, ry))
            for _ in range(6):
                if e.peek('g_has_ring'): break
                e.run(4, '-')
        log(f'    the ring {"taken" if e.peek("g_has_ring") else "not reached"}, air {e.peek("g_air")}')
        self.swim_to(0)
        for _ in range(120):                    # (up: SPACE held)
            e.run(4, 'SPACE')
            if not e.peek('g_diving'): break
        e.run(4, '-')
        p.settle()
        log(f'    out of the water: lives {e.peek("g_lives")}')
        return True

    def swim_to(self, s):
        """the drowned hall's sections (2 x 2): along its floor to the veil
        with section s behind it, through"""
        e, p = self.e, self.p
        r = e.peek('g_room')
        for _ in range(4):
            sec = e.peek('g_sec')
            if sec == s or not e.peek('g_diving'): return sec == s
            dx = (s & 1) - (sec & 1)
            if dx: cells, key = ([(5, 3), (5, 2), (5, 4), (5, 1), (5, 5)] if dx > 0 else [(1, 3), (1, 2), (1, 4), (1, 1), (1, 5)]), ('8' if dx > 0 else '5')
            else:
                dy = (s >> 1) - (sec >> 1)
                cells, key = ([(3, 5), (2, 5), (4, 5), (1, 5), (5, 5)] if dy > 0 else [(3, 1), (2, 1), (4, 1), (1, 1), (5, 1)]), ('6' if dy > 0 else '7')
            kind = p.floor()
            for c in cells:
                if kind.get(c) == 'floor' and p.walk_to_cell(r, c): break
            for _ in range(60):
                e.run(3, key)
                if e.peek('g_sec') != sec: break
            e.run(10, '-')
        return e.peek('g_sec') == s

    def labrys(self, r):
        """beside the larnax, a jump onto it: taken in the air over it"""
        e, p = self.e, self.p
        tx, ty = e.peek('g_top_x'), e.peek('g_top_y')
        axes = e.peek('g_axes')
        kind = p.floor()
        for (dx, dy) in ((-1, 0), (1, 0), (0, -1), (0, 1)):
            c = (tx + dx, ty + dy)
            if kind.get(c) != 'floor' or not p.walk_to_cell(r, c): continue
            d = (-dx, -dy)
            k = KEY[d]
            e.run(2, 'SPACE+' + k)
            up = False
            for _ in range(60):                 # (held till taken or down again: the jump slow to rise, 12 high in some 28 frames)
                e.run(2, k)
                if e.peek('g_axes') != axes: break
                z = p.hero()[3]
                if z > 0: up = True
                elif up: break
            e.run(20, '-')
            if e.peek('g_axes') != axes:
                log(f'  a double axe, room {r}: {e.peek("g_axes")}')
                return True
        log(f'  the double axe in room {r} not reached (its larnax at {tx},{ty})')
        return False

    def summary(self):
        e = self.e
        kinds = {}
        for k, r in self.seen: kinds[k] = kinds.get(k, 0) + 1
        log(f'the tour: seen {kinds}; axes {e.peek("g_axes")}, scrolls {bin(e.peek("g_scrolls_got")).count("1")}, '
            f'idol {"set" if e.peek("g_idol_set") else "found" if e.peek("g_has_idol") else "no"}, levers {e.peek("g_pulled")}, '
            f'lives {e.peek("g_lives")}, spool {e.peek("g_spool")}')

    def run(self):
        """the levers the gates need, the sights within the thread, then the lair"""
        try:
            return self.walk()
        finally:
            self.summary()

    def walk(self):
        e, p = self.e, self.p
        for _ in range(200):
            r, x, y, z, sc, dying = p.hero()
            if sc in CLOSEUPS:
                self.back_to_play(); continue
            if sc != 'Play':
                return sc
            if dying:
                e.run(20, '-'); continue
            p.maze()
            if r != OUTSIDE:
                self.sights(r)
                if p.scene() != 'Play': continue
            p.maze()
            # the levers first (the gates shut the way)
            target = None
            for k, lr in enumerate(p.lever_room):
                if lr != 255 and not p.pulled & (1 << k) and self.tried.get(('lever', lr), 0) < 2:
                    if lr == r:
                        self.tried[('lever', lr)] = self.tried.get(('lever', lr), 0) + 1
                        p.pull_lever(r); target = 'again'; break
                    d, n = p.route(r, lr)
                    if d is not None and (target is None or n < target[1]):
                        target = (lr, n, d)
            if target == 'again':
                continue
            if target is None:
                # the nearest sight whose thread still lets him reach the lair
                best = None
                # (the reviewer's sights first, while the thread allows: the
                # new ones would otherwise come last, past what it can pay)
                # (a review's: its sights in its order, each the nearest of
                # its kind; then only the axes and Hermes's (strength for the
                # duel, speed for the escape): a shorter thread back)
                review = self.honey or self.pool
                tiers = [(k,) for k in (('maiden', 'tablet', 'store', 'shell', 'sword', 'pool') if self.pool else ('maiden', 'sword', 'tablet', 'store', 'hecate'))] + [('labrys', 'jar', 'altar')] if review else [None]
                if self.drown: tiers = [('pool',)]
                for tier in tiers:
                    for kind, tr in self.targets():
                        if tier and kind not in tier: continue
                        if tr == r or self.tried.get((kind, tr), 0) >= 2: continue
                        d, n = p.route(r, tr)
                        if d is None: continue
                        _, back = p.route(tr, p.lair)
                        if back is None: continue
                        # (a review's own sights: thread enough to get there; the
                        # lair reached past its end if need be, as the game lets)
                        cost = n + 1 if review and kind in REVIEW else n + back + 1
                        if cost <= p.spool and (best is None or (n, len(d)) < (best[1], len(best[2]))):
                            best = (tr, n, d, kind)
                    if best: break
                if best:
                    target = best[:3]
                    # (a try counted when set out for, not at each room on
                    # the way: two rooms on, a far sight was given up)
                    if self.going != (best[3], best[0]):
                        self.going = (best[3], best[0])
                        self.tried[self.going] = self.tried.get(self.going, 0) + 1
                    log(f'room {r}: to see {best[3]} in room {best[0]} ({best[1]} new, spool {p.spool})')
                else:
                    d, n = p.route(r, p.lair)
                    if d is None:
                        log(f'room {r}: no way to the lair'); return 'stuck'
                    target = (p.lair, n, d)
                    log(f'room {r}: to the lair ({n} new, spool {p.spool})')
            doors = target[2]
            if not p.cross_room(r, doors[0]):
                r2, *_ = p.hero()
                if p.scene() in CLOSEUPS:
                    # (a captive, bones, a fresco walked into on the way: no failure)
                    log(f'  a close-up on the way in room {r}: {p.scene()}')
                    p.met(); continue
                if r2 == r and p.scene() == 'Play':
                    log(f'  could not leave room {r} by door {doors[0]}')
                    p.fails[(r, doors[0])] = p.fails.get((r, doors[0]), 0) + 1
                    e.run(10, '-')
        return 'too long'

# ---- the duel ----
S_WIND, S_BLOW, S_STUN, S_RUSH, S_CROUCH, S_DOWN = 1, 2, 11, 10, 9, 7
HIGH, MID, LOW = 1, 2, 3
DUEL = ['f_Beast_st', 'f_Beast_blow', 'f_Beast_fi', 'f_Beast_wind', 'f_Beast_t', 'f_Beast_u', 'f_Beast_open',
        'f_Beast_hp', 'f_Fighter_st', 'f_Fighter_u', 'f_Fighter_hp', 'f_Fighter_pa', 'g_side', 'g_zt_scene']

def duel(p, verbose=False):
    e = p.e
    parry = None            # the parry held, till he staggers
    struck = 0
    last_log = None
    for _ in range(6000):
        s = e.peeks(DUEL)
        if SCENE.get(s['g_zt_scene']) != 'Fight':
            return SCENE.get(s['g_zt_scene'], '?')
        st, blow, fi, wind, t = s['f_Beast_st'], s['f_Beast_blow'], s['f_Beast_fi'], s['f_Beast_wind'], s['f_Beast_t']
        gap = s['f_Beast_u'] - s['f_Fighter_u']
        toward, away = ('8', '5') if s['g_side'] == 0 else ('5', '8')
        if s['f_Beast_hp'] == 0 or s['f_Fighter_hp'] == 0:
            e.run(4, '-'); continue
        keys = '-'
        if st == S_STUN:
            parry = None
            opn = s['f_Beast_open']
            # (each a few frames: the duel reads its keys a step at a time)
            if gap > 56:
                keys = toward
            elif struck < 3:
                keys = '-'
            elif struck < 7:
                keys = 'SPACE'
            elif struck < 12:
                keys = {HIGH: 'SPACE+7', LOW: 'SPACE+6'}.get(opn, 'SPACE')
            else:
                keys = '-'
            struck += 1
        else:
            struck = 0
            if st == S_WIND and blow in (HIGH, LOW) and fi + 1 >= wind and t <= 2:
                parry = '7' if blow == HIGH else '6'
            elif st == S_BLOW and blow in (HIGH, LOW):
                parry = parry or ('7' if blow == HIGH else '6')
            elif st == S_RUSH and gap < 80:
                parry = parry or '7'
            elif st not in (S_WIND, S_BLOW, S_RUSH, S_CROUCH):
                parry = None
            keys = parry or '-'
        e.run(1, keys)
        if verbose:
            k = (st, blow, s['f_Beast_hp'], s['f_Fighter_hp'], s['f_Fighter_st'], keys)
            if k != last_log:
                log(e.frame, f"beast st {st} blow {blow} fi {fi} t {t} hp {s['f_Beast_hp']} open {s['f_Beast_open']} gap {gap} | theseus st {s['f_Fighter_st']} hp {s['f_Fighter_hp']} pa {s['f_Fighter_pa']} | keys {keys}")
                last_log = k
    return 'too long'

S_PHIGH, S_PLOW, S_HURT, S_LEAP, S_VAULT, S_LAND, S_PASS, S_BACK, S_READY = 4, 5, 6, 14, 15, 16, 17, 18, 0

def duel_show(p, safe=20):
    """the duel played to be watched (a reviewer's recording): Asterion's
    every move shown and let through at first, the fist, the kick, the
    charge on the chest; a parry raised too soon (it breaks); a blow at
    him unopened (he guards); then the parries and their blows, the leap
    over the charging bull and the blow in his back. Theseus's health
    under safe: parried from then on, no more shown"""
    e = p.e
    seen = {}                # attacks of each kind begun
    mode = None              # this attack's: take, parry, early, leap
    prev = None
    parry = None
    struck = 0
    guarded = False
    leap_t = 0
    leapt = False            # once over the bull
    for _ in range(9000):
        s = e.peeks(DUEL)
        if SCENE.get(s['g_zt_scene']) != 'Fight':
            return SCENE.get(s['g_zt_scene'], '?')
        st, blow, fi, wind, t = s['f_Beast_st'], s['f_Beast_blow'], s['f_Beast_fi'], s['f_Beast_wind'], s['f_Beast_t']
        fst, hp = s['f_Fighter_st'], s['f_Fighter_hp']
        gap = s['f_Beast_u'] - s['f_Fighter_u']
        toward, away = ('8', '5') if s['g_side'] == 0 else ('5', '8')
        if s['f_Beast_hp'] == 0 or hp == 0:
            e.run(4, '-'); continue
        ev = (hp, s['f_Beast_hp'], fst in (S_VAULT,), st == S_BACK)
        if ev != getattr(duel_show, 'ev', None):
            if getattr(duel_show, 'ev', None):
                o = duel_show.ev
                if hp < o[0]: log(e.frame, f'    Theseus struck: {o[0]} -> {hp}')
                if s['f_Beast_hp'] < o[1]: log(e.frame, f'    Asterion struck: {o[1]} -> {s["f_Beast_hp"]}')
                if ev[2] and not o[2]: log(e.frame, '    over the bull'); leapt = True
                if ev[3] and not o[3]: log(e.frame, '    his back turned')
            duel_show.ev = ev
        # a new attack: what to show of it
        if st == S_WIND and prev != S_WIND:
            kind = {HIGH: 'fist', LOW: 'kick'}.get(blow, 'charge')
            n = seen.get(kind, 0); seen[kind] = n + 1
            if kind == 'fist': mode = ['take', 'early'][n] if n < 2 else 'parry'
            elif kind == 'kick': mode = 'take' if n == 0 else 'parry'
            else: mode = 'leap' if not leapt or n % 2 == 0 else 'parry'
            leap_t = 0
            if hp < safe and mode in ('take', 'early'): mode = 'parry'
            log(e.frame, f'  his {kind} ({n + 1}): {mode}; health {hp}, his {s["f_Beast_hp"]}')
            parry = None
        prev = st
        keys = '-'
        if st == S_STUN:
            parry = None
            opn = s['f_Beast_open']
            if gap > 56: keys = toward
            elif struck < 3: keys = '-'
            elif struck < 7: keys = 'SPACE'
            elif struck < 12: keys = {HIGH: 'SPACE+7', LOW: 'SPACE+6'}.get(opn, 'SPACE')
            struck += 1
        elif st == S_BACK and fst == S_READY:
            # his back turned after the leap: up to it, the blow
            keys = toward if gap > 52 else ('SPACE' if struck < 6 else '-')
            struck = struck + 1 if gap <= 52 else 0
        elif st == S_READY and not guarded and fst == S_READY and gap < 64 and hp >= safe and seen.get('fist') and seen.get('kick') and mode == 'parry':
            # a thrust at him unopened: he guards it
            keys = 'SPACE'; guarded = True
            log(e.frame, '  a blow at him unopened')
        else:
            struck = 0
            if mode == 'take':
                keys = '-'
            elif mode == 'early' and st == S_WIND:
                keys = '7'                       # raised as he winds up: held too long
            elif mode == 'early' and st == S_BLOW:
                keys = '7'
            elif mode == 'leap' and st == S_RUSH and fst == S_READY:
                # the spring, the horns to come within it (GRAB)
                if gap <= 88 and leap_t < 3:
                    keys = 'SPACE+' + toward; leap_t += 1
            elif mode == 'leap':
                keys = '-'
            else:
                if st == S_WIND and blow in (HIGH, LOW) and fi + 1 >= wind and t <= 2:
                    parry = '7' if blow == HIGH else '6'
                elif st == S_BLOW and blow in (HIGH, LOW):
                    parry = parry or ('7' if blow == HIGH else '6')
                elif st == S_RUSH and gap < 80:
                    parry = parry or '7'
                elif st not in (S_WIND, S_BLOW, S_RUSH, S_CROUCH):
                    parry = None
                keys = parry or '-'
        e.run(1, keys)
    return 'too long'

# ---- the escape ----
def escape(p):
    e = p.e
    for _ in range(200):
        r, x, y, z, sc, dying = p.hero()
        if sc == 'Shaking':
            p.press_on(); continue
        if sc in CLOSEUPS:
            p.met(); continue           # (a captive walked into on the way out: freed, on)
        if sc != 'Escape':
            return sc
        if dying or e.peek('f_Hero_ko'):
            e.run(10, '-'); continue
        if r == OUTSIDE:
            # up to Ariadne (her box: 45 wide from (5, 69))
            log(f'courtyard ({x},{y}): to Ariadne, {e.peek("g_left")} s left')
            p.go_to(50, 75, r, tol=1)
            p.go_to(40, 75, r, tol=1)
            e.run(10, '-')
            continue
        # the shortest way out over the open doors (the thread winds as
        # the way in did: its doors are open too, and others)
        p.maze()
        doors, _ = p.route(r, OUTSIDE, thread=False)
        door = doors[0] if doors else e.peek(f'g_came+{r}')
        log(f'room {r} ({x},{y}): out by door {door} ({len(doors or [])} rooms to go), {e.peek("g_left")} s left')
        if not p.cross_room(r, door):
            r2, *_ = p.hero()
            if r2 == r:
                e.run(10, '-')       # (a stone, the dark: again)
    return 'too long'
