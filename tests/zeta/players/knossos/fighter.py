"""The duel played as a person would (the owner's, 2026-12-19: autonomous
players for the game's balance, mynos-4zav.73): on the Duel Trial
(dueltrial.zt: Knossos's fight, set on its screen as the labyrinth would
have; again when it ends), on the native emulator.
   python3 fighter.py RUN_ZX DIR AXES SCROLLS FOE REACT SIGMA FIGHTS SEED
   AXES      the double axes found (his health 48 + 4 a axe, 96 at most)
   SCROLLS   the scrolls held, a bit each (Knossos's scroll_bits: 1 the
             fist's parry, 2 where he is open after it, 4 the kick's
             parry, 8 where after it)
   FOE       the Minotaur (Knossos's foe, 0 to 3: bit 0, open high after a
             parried fist; bit 1, open low after a parried kick)
   REACT     frames before a person reacts to what he sees (10: 0.2 s)
   SIGMA     the spread of his timing, frames (a parry aimed at the middle
             of the window it must fall in)
A person: a blow seen as his wind-up begins, its landing known from
experience (here: the emulator's state saved, run on to the blow, put
back), the shield raised aimed at the middle of the window a parry stops
it in (a share of his wind-up: PARRY_NO, PARRY_YES 16ths with its
scroll; the charge's TIMELY steps), off by a normal spread, and
never sooner than REACT after the wind-up began. Parried, the blow back
REACT later where he is open: known with the strike scroll; without it
guessed, then remembered (each blow's) from what struck home. One JSON
line: fights won, Theseus's health left (each fight's), the blows."""
import json, os, random, sys
from emu import Emu

run_zx, here = sys.argv[1], sys.argv[2]
axes, scrolls, foe, react = (int(a) for a in sys.argv[3:7])
sigma = float(sys.argv[7])
fights, seed = int(sys.argv[8]), int(sys.argv[9])
rng = random.Random(seed)
STATE = f'fighter-{os.getpid()}.z80'   # (the look ahead's saved state)

S_READY, S_WIND, S_BLOW, S_RECOVER, S_PHIGH, S_PLOW, S_HURT, S_DOWN, S_WIN = 0, 1, 2, 3, 4, 5, 6, 7, 8
S_CROUCH, S_RUSH, S_STUN = 9, 10, 11
HIGH, MID, LOW = 1, 2, 3
TIMELY = 16                                   # (the charge's parry window; fight.zt's)
PARRY_NO, PARRY_YES = 6, 9                    # (a fist's or kick's window, 16ths of his wind-up: its parry scroll not held, held)
FULL = 96
KEYS_PARRY = {HIGH: '7', LOW: '6', MID: '7'}
KEYS_STRIKE = {HIGH: 'SPACE+7', LOW: 'SPACE+6', MID: 'SPACE'}
W = ['f_Beast_st', 'f_Beast_blow', 'f_Beast_hp', 'f_Beast_open', 'f_Beast_u', 'f_Fighter_u', 'f_Fighter_hp', 'f_Fighter_st', 'g_side']

def begin(e, hp0):
    """the trial's screen: SPACE, the fight set as it shows; on till the fighters stand"""
    e.run(4, 'SPACE')
    e.run(4, '-')
    for _ in range(400):
        e.run(4, '-')
        s = e.peeks(W)
        if s['f_Fighter_hp'] == hp0 and s['f_Beast_hp'] == FULL: return
    raise RuntimeError('the fight did not begin')

def main():
    env = dict(os.environ, SERVE='1', MODEL='128', SYM='dueltrial.sym')
    e = Emu([run_zx, os.environ.get('MYNOS_ROOT', here), 'dueltrial.z80', '0'], env=env, cwd=here)
    e.run(20)                       # (its screen shown)
    a = min(12, axes)               # (the trial's: 12 axes at most, his health 96)
    hp0 = 48 + 4 * a
    e.poke('g_t_axes', a)           # (the trial's settings, as its keys set them)
    e.poke('g_t_bits', scrolls)
    e.poke('g_t_foe', foe & 3)
    begin(e, hp0)
    known = {}                      # blow: the height he is open at after its parry (learned)
    if scrolls & 2: known[HIGH] = HIGH if foe & 1 else LOW
    if scrolls & 8: known[LOW] = LOW if foe & 2 else HIGH
    known[MID] = MID
    results, stats = [], {'parried': 0, 'early': 0, 'late': 0, 'struck': 0, 'missed': 0}
    for _ in range(fights):
        results.append(fight(e, hp0, scrolls, known, stats))
    e.close()
    if os.path.exists(STATE): os.remove(STATE)
    won = sum(1 for w, _ in results if w)
    print(json.dumps({'axes': axes, 'scrolls': scrolls, 'foe': foe, 'react': react, 'sigma': sigma, 'fights': fights,
                      'won': won, 'hp_left': [h for _, h in results], 'stats': stats}))

def impact(e):
    """frames from now till his blow lands, no shield raised (the state put back)"""
    e.cmd(f'save {STATE}')
    hp = e.peek('f_Fighter_hp')
    n = None
    for k in range(1, 201):
        e.run(1, '-')
        s = e.peeks(['f_Fighter_hp', 'f_Beast_st'])
        if s['f_Fighter_hp'] < hp:
            n = k; break
        if s['f_Beast_st'] not in (S_WIND, S_BLOW, S_CROUCH, S_RUSH):
            break
    e.cmd(f'load {STATE}')
    return n

def fight(e, hp0, scrolls, known, stats):
    """one fight: (won, his health left)"""
    plan = None                     # (frame to raise the shield, its keys) for the blow coming
    seen = None                     # (the blow's state, its height) acted on
    strike_at = None                # (frame to strike, keys)
    now = 0                         # (the fight's frames played: the emulator's count runs on in a look ahead)
    for _ in range(20000):
        s = e.peeks(W)
        if s['f_Beast_hp'] == 0 or s['f_Fighter_hp'] == 0:
            won = s['f_Beast_hp'] == 0
            left = s['f_Fighter_hp']
            for _ in range(600):    # (its end: the trial's screen again, logged won or lost)
                e.run(4, '-')
                if any(w in e.log() for w in ('won', 'lost')): break
            e.run(8, '-')
            begin(e, hp0)           # (the next fight, the same set)
            return won, left
        st, blow = s['f_Beast_st'], s['f_Beast_blow']
        toward = '8' if s['g_side'] == 0 else '5'
        keys = '-'
        if st in (S_WIND, S_CROUCH) and seen != (st, blow):
            # a blow seen: its landing, the shield's moment
            seen = (st, blow)
            n = impact(e)
            if n is not None:
                h = blow if blow in (HIGH, LOW) else MID
                bit = 1 if h == HIGH else 4 if h == LOW else 0
                window = TIMELY if h == MID else (n * (PARRY_YES if scrolls & bit else PARRY_NO)) >> 4
                aim = n - window / 2 + rng.gauss(0, sigma)
                raise_at = now + max(react, int(round(aim)))
                plan = (raise_at, now + n + 4, KEYS_PARRY[h], h)
        if st == S_STUN and strike_at is None:
            stats['parried'] += 1
            plan = None
            h = known.get(blow, rng.choice((HIGH, LOW)))
            # (when, the height, the blow parried, his health then)
            strike_at = (now + react + max(0, int(rng.gauss(0, sigma / 2))), h, blow, s['f_Beast_hp'])
        if st != S_STUN and strike_at is not None:
            # the stagger over: did the blow strike home? (his health less)
            if s['f_Beast_hp'] < strike_at[3]:
                known.setdefault(strike_at[2], strike_at[1]); stats['struck'] += 1
            elif strike_at[2] not in known:
                known[strike_at[2]] = LOW if strike_at[1] == HIGH else HIGH   # (guarded: the other, next time)
                stats['missed'] += 1
            strike_at = None
        if plan and now >= plan[0] and now <= plan[1]:
            keys = plan[2]
        if plan and now > plan[1]:
            plan = None
        if strike_at and now >= strike_at[0]:
            # the blow back as the player gives it: SPACE pressed, then held
            # with the height (the duel's bot's rhythm: SPACE, then SPACE
            # and the stick)
            gap = s['f_Beast_u'] - s['f_Fighter_u']
            ph = now - strike_at[0]
            if gap > 56: keys = toward
            elif ph < 4: keys = 'SPACE'
            elif ph < 9: keys = KEYS_STRIKE[strike_at[1]]
            else: keys = '-'
        if st not in (S_WIND, S_BLOW, S_CROUCH, S_RUSH):
            seen = None if st != S_STUN else seen
        e.run(1, keys)
        now += 1
    return False, e.peek('f_Fighter_hp')

if __name__ == '__main__':
    main()
