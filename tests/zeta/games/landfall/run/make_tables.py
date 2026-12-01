"""make_tables.py: run_tables.zt, Run's tables derived from the course
(run.py's _left, _width, _ground with Python's rounding, the marks'
rows, the plain, the obstacles, the arrivals, the tiles' numbers). Run
it from this folder: python3 make_tables.py > ../run_tables.zt"""
import csv

def rows(f):
    return list(csv.DictReader(open(f)))

names = [r["name"] for r in rows("tiles.csv")]
T = {n: i for i, n in enumerate(names)}
GROUNDS = ["flat", "climb", "descent"]
segs = rows("course.csv")
left, width, ground = [int(segs[0]["left"])], [int(segs[0]["width"])], [GROUNDS.index(segs[0]["ground"])]
for s in segs:
    n, sl, sw, g = int(s["rows"]), int(s["left"]), int(s["width"]), GROUNDS.index(s["ground"])
    l0, w0 = left[-1], width[-1]
    for r in range(1, n + 1):
        a = l0 + (sl - l0) * r / n
        b = l0 + w0 + (sl + sw - l0 - w0) * r / n
        left.append(round(a))
        width.append(round(b) - round(a))
        ground.append(g)
LENGTH = len(left)
RELAYS = (712, 1418)
BEACON = 2083
assert LENGTH == BEACON + 75
marks = []
for r in RELAYS:
    marks += [(r, T["relay line"], 0, 0), (r + 1, T["relay beam"], T["relay mast L"], T["relay mast R"])]
marks += [(BEACON, T["beacon line"], 0, 0),
          (BEACON + 1, T["beacon gantry lo"], T["beacon tower L lo"], T["beacon tower R lo"]),
          (BEACON + 2, T["beacon gantry hi"], T["beacon tower L hi"], T["beacon tower R hi"])]
mrows = {m[0] for m in marks}
wg = [w | g << 5 | (128 if t in mrows else 0) for t, (w, g) in enumerate(zip(width, ground))]
plain = [int(v) for r in csv.reader(open("plain.csv")) for v in r if v.strip() != ""]
assert len(plain) == 32 * 96
obs = sorted(rows("obstacles.csv"), key=lambda o: int(o["row"]))
OB = ["boulder", "crater"]
arr = sorted(rows("spawns.csv"), key=lambda a: int(a["row"]))
SP = ["hauler", "drone", "cell"]

def lst(v):
    return "[" + ", ".join(map(str, v)) + "]"

out = ["# run_tables.zt: made by run/make_tables.py from run/*.csv (do not edit)",
       f"const R_LENGTH = {LENGTH}", f"const R_LAST = {LENGTH - 1}",
       f"const R_RELAY0 = {RELAYS[0]}", f"const R_RELAY1 = {RELAYS[1]}", f"const R_BEACON = {BEACON}",
       f"const R_ROAD0 = {T['road flat dust 0']}", f"const R_OBST0 = {T['obst flat boulder tl']}",
       f"const R_G_SPACE = {T['glyph space']}", f"const R_G_0 = {T['glyph 0']}", f"const R_G_A = {T['glyph A']}",
       f"const R_G_ROVER = {T['glyph rover']}", f"const R_BAR0 = {T['glyph night 0']}",
       f"const R_N_TILES = {len(names)}",
       f"const R_LEFT: rom u8[] = {lst(left)} bank 4",
       f"const R_WG: rom u8[] = {lst(wg)} bank 4",
       f"const R_MARK_ROW: rom u16[] = {lst([m[0] for m in marks])} bank 4",
       f"const R_MARK_FILL: rom u8[] = {lst([m[1] for m in marks])} bank 4",
       f"const R_MARK_L: rom u8[] = {lst([m[2] for m in marks])} bank 4",
       f"const R_MARK_R: rom u8[] = {lst([m[3] for m in marks])} bank 4",
       f"const R_PLAIN: rom u8[] = {lst(plain)} bank 4",
       f"const R_OB_ROW: rom u16[] = {lst([int(o['row']) for o in obs] + [60000])} bank 4",
       f"const R_OB_COL: rom u8[] = {lst([int(o['col']) for o in obs] + [0])} bank 4",
       f"const R_OB_KIND: rom u8[] = {lst([4 * OB.index(o['kind']) for o in obs] + [0])} bank 4",
       f"const R_AR_ROW: rom u16[] = {lst([int(a['row']) for a in arr] + [60000])} bank 11",
       f"const R_AR_KIND: rom u8[] = {lst([SP.index(a['kind']) for a in arr] + [0])} bank 11",
       f"const R_AR_OFF: rom u8[] = {lst([int(a['off']) for a in arr] + [0])} bank 11"]
print("\n".join(out))
