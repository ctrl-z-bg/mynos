"""make_tables.py: descent_tables.zt, Descent's tables as descent.py
computes them (the spinner's loop, the Warden's sway with Python's math
and rounding, the waves sorted by row downwards). Run it from this
folder: python3 make_tables.py > ../descent_tables.zt"""
import csv
import math

def fix(v):
    # msxdsl's fix(): 8.8, rounded to the nearest 1/256
    return round(v * 256) / 256

KINDS = ["skimmer", "spinner", "carrier", "tower", "crawler"]
loop_dx = [fix(1.75 * math.cos(math.pi / 2 - k * math.pi / 32)) for k in range(64)]
loop_dy = [fix(1.75 * math.sin(math.pi / 2 - k * math.pi / 32)) for k in range(64)]
sway = [round(40 * math.sin(k * 2 * math.pi / 128)) for k in range(128)]
waves = sorted(csv.DictReader(open("waves.csv")), key=lambda w: -int(w["row"]))
cells = list(csv.DictReader(open("tiles.csv")))

def lst(v):
    return "[" + ", ".join(str(x) for x in v) + "]"

def fl(v):
    return "[" + ", ".join("%.8f" % x for x in v) + "]"

out = ["# descent_tables.zt: made by descent/make_tables.py (do not edit)",
       f"const D_LOOP_DX: rom fix[] = {fl(loop_dx)} bank 10",
       f"const D_LOOP_DY: rom fix[] = {fl(loop_dy)} bank 10",
       f"const D_SWAY: rom i8[] = {lst(sway)} bank 10",
       f"const D_N_WAVES = {len(waves)}",
       f"const D_WV_ROW: rom u16[] = {lst([int(w['row']) for w in waves])} bank 10",
       f"const D_WV_KIND: rom u8[] = {lst([KINDS.index(w['kind']) for w in waves])} bank 10",
       f"const D_WV_X: rom u8[] = {lst([int(w['x']) for w in waves])} bank 10",
       f"const D_WV_COUNT: rom u8[] = {lst([int(w['count']) for w in waves])} bank 10",
       f"const D_WV_GAP: rom u8[] = {lst([int(w['gap']) for w in waves])} bank 10",
       f"const D_WV_P: rom u8[] = {lst([int(w['p']) for w in waves])} bank 10",
       f"const D_N_CELLS = {len(cells)}"]
print("\n".join(out))
