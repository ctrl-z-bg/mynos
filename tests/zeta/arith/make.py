#!/usr/bin/env python3
"""tests/zeta/arith: Zeta's arithmetic against SPEC A3, on every machine
(mynos-3rsx.51.4). Writes tests/zeta/games/arith/arith_*.zt, one game a
type (and one of mixed types and casts): python3 tests/zeta/arith/make.py

The expected values are computed here with whole numbers, as the build
computes a const, then wrapped into the result's type (SPEC A3: the left
operand's type; // and % round down; >> of a signed value is arithmetic;
fix * fix the middle 16 bits of the product, rounded down; a cast from fix
to an integer rounds down). Two kinds of case:
  - tables: the operands read from ROM tables in a loop (the generator's
    code for two variables), every pair of the type's values;
  - constants: a variable and a constant (the generator's shortcuts:
    powers of two, constants of two bits, divisions by a constant).
A wrong result logs "fail CASE K" (K the pair's index, or 0) and counts;
the end logs "arith done fails N": the scenario wants N = 0.
"""
import os

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "games", "arith")

INT = {"u8": (0, 255), "i8": (-128, 127), "u16": (0, 65535), "i16": (-32768, 32767)}
BITS = {"u8": 8, "i8": 8, "u16": 16, "i16": 16, "fix": 16, "ufix": 16}
SIGNED = {"u8": False, "i8": True, "u16": False, "i16": True, "fix": True, "ufix": False}


def wrap(v, t):
    """A whole number (a raw 8.8 one for fix, ufix) into type t."""
    n = BITS[t]
    v &= (1 << n) - 1
    if SIGNED[t] and v >= 1 << (n - 1):
        v -= 1 << n
    return v


def lit(v, t):
    """A literal of type t (fix, ufix: v raw)."""
    if t in ("fix", "ufix"):
        s = ("%.8f" % (v / 256)).rstrip("0").rstrip(".")
        if "." not in s:
            s += ".0"
        return "(%s)" % s if v < 0 else s
    return "(%d)" % v if v < 0 else str(v)


VALUES = {
    "u8": [0, 1, 2, 3, 7, 15, 100, 127, 128, 200, 255],
    "i8": [-128, -100, -7, -2, -1, 0, 1, 2, 7, 100, 127],
    "u16": [0, 1, 2, 255, 256, 1000, 32767, 32768, 40000, 65534, 65535],
    "i16": [-32768, -1000, -256, -255, -1, 0, 1, 2, 255, 1000, 32767],
    # raw 8.8
    "fix": [-32768, -25728, -576, -256, -128, -1, 0, 1, 128, 256, 448, 768, 25664, 32767],
    "ufix": [0, 1, 128, 256, 448, 768, 25664, 51328, 65535],
}


def floordiv(a, b):
    return a // b


def binop(op, a, b, t):
    """a op b in type t (a, b already of t; raw for fix)."""
    if op == "+": return wrap(a + b, t)
    if op == "-": return wrap(a - b, t)
    if op == "*":
        if t in ("fix", "ufix"):
            return wrap((a * b) >> 8, t)
        return wrap(a * b, t)
    if op == "&": return wrap(a & b, t)
    if op == "|": return wrap(a | b, t)
    if op == "^": return wrap(a ^ b, t)
    if op == "//": return wrap(floordiv(a, b), t)
    if op == "%": return wrap(a - b * floordiv(a, b), t)
    if op == "<<": return wrap(a << b, t)
    if op == ">>": return wrap(a >> b, t)        # Python's >> is arithmetic on negatives
    raise ValueError(op)


CMPS = ["<", "<=", ">", ">=", "==", "!="]


def cmp(op, a, b):
    return {"<": a < b, "<=": a <= b, ">": a > b, ">=": a >= b, "==": a == b, "!=": a != b}[op]


class Game:
    def __init__(self, name, title):
        self.name, self.title = name, title
        self.decls, self.procs, self.calls = [], [], []
        self.case = 0

    def new_case(self, what):
        self.case += 1
        return self.case, what

    def table(self, name, t, values):
        self.decls.append("const %s: rom %s[] = [%s]" % (name, t, ", ".join(lit(v, t) for v in values)))

    def proc(self, name, body):
        self.procs.append("proc %s():\n%s" % (name, "".join("    " + l + "\n" for l in body)))
        self.calls.append(name)

    def write(self, header):
        path = os.path.join(OUT, self.name + ".zt")
        with open(path, "w") as f:
            f.write(header)
            f.write('game "%s" for msx1, msx2, zx48, zx128\n\n' % self.title)
            f.write("var fails: u16 = 0\n\n")
            f.write("proc fail(c: u16, k: u16):\n    log \"fail {} {}\", c, k\n    fails += 1\n\n")
            for d in self.decls:
                f.write(d + "\n")
            f.write("\n")
            for p in self.procs:
                f.write(p + "\n")
            f.write("main:\n")
            for c in self.calls:
                f.write("    %s()\n" % c)
            f.write("    log \"arith done fails {}\", fails\n    loop:\n        wait frame\n")
        return path


def header(name, what, n):
    return ("# %s.zt: %s (tests/zeta/arith/make.py writes it: do not edit; the\n"
            "# expected values are SPEC A3's, computed by the generator). %d cases.\n"
            "# frames: 400\n# expect log: arith done fails 0\n\n") % (name, what, n)


def int_ops(t):
    ops = ["+", "-", "*", "&", "|", "^", "//", "%"]
    return ops


def one_type(t):
    g = Game("arith_" + t, "Arith " + t)
    vals = VALUES[t]
    pairs = [(a, b) for a in vals for b in vals]
    fx = t in ("fix", "ufix")
    A = "A_" + t.upper(); B = "B_" + t.upper()
    g.table(A, t, [a for a, _ in pairs])
    g.table(B, t, [b for _, b in pairs])
    n = len(pairs)
    ops = ["+", "-", "*"] if fx else int_ops(t)
    # tables: a op b of two values read from ROM
    for op in ops:
        c, _ = g.new_case(op)
        rs = []
        for a, b in pairs:
            if op in ("//", "%") and b == 0:
                rs.append(0)
            else:
                rs.append(binop(op, a, b, t))
        R = "R%d" % c
        g.table(R, t, rs)
        skip = "        if b == 0: continue\n" if op in ("//", "%") else ""
        g.proc("t%d" % c, [
            "for k in 0..%d:" % n,
            "    let a: %s = %s[k]" % (t, A),
            "    let b: %s = %s[k]" % (t, B)] +
            (["    if b == 0: continue"] if op in ("//", "%") else []) + [
            "    let r: %s = a %s b" % (t, op),
            "    if r != %s[k]: fail(%d, k)" % (R, c)])
    # comparisons: a jump (if), its result 1 or 0
    for op in CMPS:
        c, _ = g.new_case(op)
        R = "R%d" % c
        g.table(R, "u8", [1 if cmp(op, a, b) else 0 for a, b in pairs])
        g.proc("t%d" % c, [
            "for k in 0..%d:" % n,
            "    let a: %s = %s[k]" % (t, A),
            "    let b: %s = %s[k]" % (t, B),
            "    let r: u8 = 0",
            "    if a %s b: r = 1" % op,
            "    if r != %s[k]: fail(%d, k)" % (R, c)])
    # shifts by a variable count (integers)
    if not fx:
        bits = BITS[t]
        counts = list(range(bits))
        sp = [(a, s) for a in vals for s in counts]
        g.table("SA_" + t.upper(), t, [a for a, _ in sp])
        g.table("SN_" + t.upper(), "u8", [s for _, s in sp])
        for op in ("<<", ">>"):
            c, _ = g.new_case(op)
            R = "R%d" % c
            g.table(R, t, [binop(op, a, s, t) for a, s in sp])
            g.proc("t%d" % c, [
                "for k in 0..%d:" % len(sp),
                "    let a: %s = SA_%s[k]" % (t, t.upper()),
                "    let s: u8 = SN_%s[k]" % t.upper(),
                "    let r: %s = a %s s" % (t, op),
                "    if r != %s[k]: fail(%d, k)" % (R, c)])
    # a variable and a constant
    g.decls.append("var gv: %s = %s" % (t, lit(0, t)))
    g.decls.append("var gr: %s = %s" % (t, lit(0, t)))
    lefts = [vals[1], vals[len(vals) // 2], vals[-2], vals[-1]] if not SIGNED[t] else [vals[0], vals[2], vals[len(vals) // 2 + 1], vals[-1]]
    if fx:
        kc = {"+": [0, 1, 128, 256, 768], "-": [0, 1, 128, 256, 768],
              "*": [0, 64, 128, 256, 512, 1024, 384, 640, 25600]}
        if t == "fix":
            kc["+"] += [-256]; kc["*"] += [-256, -512]
    else:
        lo, hi = INT[t]
        kc = {"+": [0, 1, 2, 3, 4, 100, hi], "-": [0, 1, 2, 3, 4, 100, hi],
              "&": [0, 1, 15, 128 if hi > 127 else 64, hi], "|": [0, 1, 15, 64, hi], "^": [0, 1, 15, 64, hi],
              "*": [0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 16, 24, 100, 255 if hi >= 255 else 127],
              "//": [1, 2, 3, 4, 7, 8, 10, 16, 100],
              "%": [1, 2, 3, 4, 7, 8, 10, 16, 100],
              "<<": list(range(0, BITS[t] + 2)), ">>": list(range(0, BITS[t] + 2))}
        if SIGNED[t]:
            for o in ("+", "-", "*", "//", "%"):
                kc[o] += [-1, -2, -7] if o != "*" else [-1, -2, -4, -3]
    body = []
    count = 0
    for op, ks in kc.items():
        for k in ks:
            if op in ("<<", ">>") and k >= BITS[t]:
                pass
            for a in lefts:
                if op in ("<<", ">>"):
                    # a shift by a constant: the count a whole number
                    want = wrap(a << k, t) if op == "<<" else wrap(a >> min(k, 63), t)
                    kl = str(k)
                else:
                    want = binop(op, a, k, t)
                    kl = lit(k, t)
                c, _ = g.new_case(op + " const")
                count += 1
                body += ["gv = %s" % lit(a, t), "gr = gv %s %s" % (op, kl), "if gr != %s: fail(%d, 0)" % (lit(want, t), c)]
    # split the constants' cases into procs of 40 (a long proc is fine, a
    # short one easier to read in the listing)
    for i in range(0, len(body), 120):
        g.proc("k%d" % (i // 120), body[i:i + 120])
    return g


def mixed():
    """Mixed types and casts (SPEC A3, with its zt today notes)."""
    g = Game("arith_mix", "Arith mix")
    cases = []      # (left type, right type, result type, op, a, b, want)

    def add(lt, rt, res, op, a, b, want):
        cases.append((lt, rt, res, op, a, b, want))

    u8s, i8s, u16s, i16s = VALUES["u8"], VALUES["i8"], VALUES["u16"], VALUES["i16"]
    # a 16-bit left and an 8-bit right: widened (u8 zero-, i8 sign-extended)
    for a in u16s[::2]:
        for b in u8s[::2]:
            for op in ("+", "-"):
                add("u16", "u8", "u16", op, a, b, binop(op, a, b, "u16"))
        for b in i8s[::2]:
            add("u16", "i8", "u16", "+", a, b, wrap(a + b, "u16"))
    for a in i16s[::2]:
        for b in u8s[::2]:
            for op in ("+", "-"):
                add("i16", "u8", "i16", op, a, b, binop(op, a, b, "i16"))
        for b in i8s[::2]:
            for op in ("+", "-"):
                add("i16", "i8", "i16", op, a, b, binop(op, a, b, "i16"))
    # zt today: an 8-bit left and a 16-bit right: the right's type
    for a in u8s[::2]:
        for b in u16s[::2]:
            add("u8", "u16", "u16", "+", a, b, wrap(a + b, "u16"))
    # fix and integers: the integer a whole number
    for a in VALUES["fix"][::2]:
        for b in u8s[::3]:
            add("fix", "u8", "fix", "+", a, b, wrap(a + 256 * b, "fix"))
        for b in i8s[::3]:
            add("fix", "i8", "fix", "+", a, b, wrap(a + 256 * b, "fix"))
            add("fix", "i8", "fix", "*", a, b, wrap(a * b, "fix"))
        for b in u8s[1::3]:
            if b: add("fix", "u8", "fix", "//", a, b, wrap(a // b, "fix"))
        for b in i8s[::3]:
            if b: add("fix", "i8", "fix", "//", a, b, wrap(a // b, "fix"))
    # ufix + fix: ufix
    for a in VALUES["ufix"][::2]:
        for b in VALUES["fix"][::2]:
            add("ufix", "fix", "ufix", "+", a, b, wrap(a + b, "ufix"))
    by = {}
    for c in cases:
        by.setdefault(c[:4], []).append(c[4:])
    for (lt, rt, res, op), rows in by.items():
        c, _ = g.new_case("%s %s %s" % (lt, op, rt))
        g.table("MA%d" % c, lt, [a for a, _, _ in rows])
        g.table("MB%d" % c, rt, [b for _, b, _ in rows])
        g.table("MR%d" % c, res, [w for _, _, w in rows])
        g.proc("m%d" % c, [
            "for k in 0..%d:" % len(rows),
            "    let a: %s = MA%d[k]" % (lt, c),
            "    let b: %s = MB%d[k]" % (rt, c),
            "    let r: %s = a %s b" % (res, op),
            "    if r != MR%d[k]: fail(%d, k)" % (c, c)])
    # comparisons of mixed types: a type that contains both
    for lt, rt in (("u8", "i8"), ("i8", "u8"), ("u8", "u16"), ("u16", "u8"), ("i8", "i16"), ("u8", "i16")):
        rows = [(a, b) for a in VALUES[lt] for b in VALUES[rt]]
        for op in ("<", ">=", "=="):
            c, _ = g.new_case("%s %s %s" % (lt, op, rt))
            g.table("MA%d" % c, lt, [a for a, _ in rows])
            g.table("MB%d" % c, rt, [b for _, b in rows])
            g.table("MR%d" % c, "u8", [1 if cmp(op, a, b) else 0 for a, b in rows])
            g.proc("m%d" % c, [
                "for k in 0..%d:" % len(rows),
                "    let a: %s = MA%d[k]" % (lt, c),
                "    let b: %s = MB%d[k]" % (rt, c),
                "    let r: u8 = 0",
                "    if a %s b: r = 1" % op,
                "    if r != MR%d[k]: fail(%d, k)" % (c, c)])
    # casts: from fix rounding down, to fix, between the integers
    def cast(frm, to, f):
        rows = [(a, f(a)) for a in VALUES[frm]]
        c, _ = g.new_case("%s(%s)" % (to, frm))
        g.table("CA%d" % c, frm, [a for a, _ in rows])
        g.table("CR%d" % c, to, [w for _, w in rows])
        g.proc("c%d" % c, [
            "for k in 0..%d:" % len(rows),
            "    let a: %s = CA%d[k]" % (frm, c),
            "    let r: %s = %s(a)" % (to, to),
            "    if r != CR%d[k]: fail(%d, k)" % (c, c)])
    cast("fix", "i16", lambda a: wrap(a >> 8, "i16"))
    cast("fix", "i8", lambda a: wrap(a >> 8, "i8"))
    cast("fix", "u8", lambda a: wrap(a >> 8, "u8"))
    cast("ufix", "u8", lambda a: wrap(a >> 8, "u8"))
    cast("ufix", "u16", lambda a: wrap(a >> 8, "u16"))
    cast("i8", "fix", lambda a: wrap(a * 256, "fix"))
    cast("u8", "ufix", lambda a: wrap(a * 256, "ufix"))
    cast("i8", "i16", lambda a: a)
    cast("u8", "i16", lambda a: a)
    cast("i16", "u8", lambda a: wrap(a, "u8"))
    cast("i16", "i8", lambda a: wrap(a, "i8"))
    cast("u16", "u8", lambda a: wrap(a, "u8"))
    cast("i8", "u16", lambda a: wrap(a, "u16"))
    return g


def main():
    os.makedirs(OUT, exist_ok=True)
    for t in ("u8", "i8", "u16", "i16", "fix", "ufix"):
        g = one_type(t)
        g.write(header(g.name, "%s's arithmetic and comparisons" % t, g.case))
    g = mixed()
    g.write(header(g.name, "mixed types, their comparisons, casts", g.case))


if __name__ == "__main__":
    main()
