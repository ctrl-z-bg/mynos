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
  - actors' fields (arith_actor: a singleton's, its slot a constant;
    arith_actorp: a pool's 3 slots): changed in place, behind casts that
    keep the bits (x = ufix(fix(x) + vx)), copied, compared with 0 and
    with constants of a low byte 0, read as a byte (the generator's own
    paths for a field, which the tables of ROM do not reach).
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
    # a variable and a constant: a game of its own (arith_Tk: one game
    # would not fit a 32 KB cartridge)
    g1 = g
    g = Game("arith_%sk" % t, "Arith %s k" % t)
    g.case = g1.case
    g.decls.append("var gb: u8 = 0")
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
    count = 0
    # a variable and a constant: every value of the type on the left, read
    # from a table in a loop, the constant in the code
    g.table("V_" + t.upper(), t, vals)
    for op, ks in kc.items():
        for k in ks:
            if op in ("<<", ">>"):
                # a shift by a constant: the count a whole number
                wants = [wrap(a << k, t) if op == "<<" else wrap(a >> min(k, 63), t) for a in vals]
                kl = str(k)
            else:
                wants = [binop(op, a, k, t) for a in vals]
                kl = lit(k, t)
            c, _ = g.new_case(op + " const")
            count += 1
            g.table("K%d" % c, t, wants)
            g.proc("k%d" % c, [
                "for k in 0..%d:" % len(vals),
                "    let a: %s = V_%s[k]" % (t, t.upper()),
                "    let r: %s = a %s %s" % (t, op, kl),
                "    if r != K%d[k]: fail(%d, k)" % (c, c)])
    # comparisons with constants (the generator's shortcuts: > K as >= K+1,
    # a 16-bit K with a low byte 0 on the high bytes): the boundaries
    lo, hi = {"fix": (-32768, 32767), "ufix": (0, 65535)}.get(t, INT.get(t, (0, 0)))
    ks = sorted({lo, lo + 1, 0, 1, hi - 1, hi} | ({255, 256, 257, 0x7F00, 0x7FFF, 0x1200, 0x12FF} if BITS[t] == 16 else {127, 128, 100})
                | ({-256, -255, -0x1200, -0x1201} if SIGNED[t] and BITS[t] == 16 else set()) | ({-1, -2, -100} if SIGNED[t] and BITS[t] == 8 else set()))
    ks = [k for k in ks if lo <= k <= hi]
    for op in CMPS:
        for k in ks:
            c, _ = g.new_case(op + " const")
            g.table("W%d" % c, "u8", [1 if cmp(op, a, k) else 2 for a in vals])
            g.proc("q%d" % c, [
                "for k in 0..%d:" % len(vals),
                "    let a: %s = V_%s[k]" % (t, t.upper()),
                "    gb = 0",
                "    if a %s %s: gb = 1" % (op, lit(k, t)),
                "    if not (a %s %s): gb += 2" % (op, lit(k, t)),
                "    if gb != W%d[k]: fail(%d, k)" % (c, c)])
    # u8(a >> n) & m of a 16-bit a (the generator narrows it to the low
    # byte when m is below 2^(8 - n)): the masks at the edge and past it
    if BITS[t] == 16 and not fx:
        for n_ in range(1, 8):
            for m in sorted({1, 3, (1 << (8 - n_)) - 1, 1 << (8 - n_), 255}):
                c, _ = g.new_case("u8(a >> %d) & %d" % (n_, m))
                g.table("N%d" % c, "u8", [(wrap(a >> n_, t) & 0xFF) & m for a in vals])
                g.proc("n%d" % c, [
                    "for k in 0..%d:" % len(vals),
                    "    let a: %s = V_%s[k]" % (t, t.upper()),
                    "    let r: u8 = u8(a >> %d) & %d" % (n_, m),
                    "    if r != N%d[k]: fail(%d, k)" % (c, c)])
    return g1, g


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
    consts = []        # the same casts of constants: folded by the build

    def cast(frm, to, f):
        rows = [(a, f(a)) for a in VALUES[frm]]
        for a, w in rows:
            consts.append("%s\x00%s\x00%s\x00%s" % (frm, lit(a, frm), to, lit(w, to)))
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
    body = []
    for x in consts:
        frm, a, to, want = x.split("\x00")
        c, _ = g.new_case("const cast")
        g.decls.append("const CK%d: %s = %s" % (c, frm, a))
        body += ["let r%d: %s = %s(CK%d)" % (c, to, to, c), "if r%d != %s: fail(%d, 0)" % (c, want, c)]
    for i in range(0, len(body), 120):
        g.proc("cc%d" % (i // 120), body[i:i + 120])
    return g


TWIN = {"u8": "i8", "i8": "u8", "u16": "i16", "i16": "u16", "fix": "ufix", "ufix": "fix"}


def actors(pool):
    """The arithmetic on actors' fields (the generator's own paths for a
    field: changed in place, read on one plane, a singleton's at its
    address): run by a singleton S (its slot a constant: arith_actor) or by
    each slot of a pool P of 3 (its slot in a register or in RAM:
    arith_actorp; one game would not fit 32 KB)."""
    g = Game("arith_actorp" if pool else "arith_actor", "Arith actor" + (" pool" if pool else ""))
    g.decls.append("var gb: u8 = 0")
    types = ["u8", "i8", "u16", "i16", "fix", "ufix"]
    body = []          # (proc name, lines) of an actor's methods
    for t in types:
        tw = TWIN[t]
        vals = VALUES[t][::2] if len(VALUES[t]) > 9 else VALUES[t]
        pairs = [(a, b) for a in vals for b in vals]
        n = len(pairs)
        T = t.upper()
        g.table("FA_" + T, t, [a for a, _ in pairs])
        g.table("FB_" + T, tw, [wrap(b, tw) for _, b in pairs])   # the same bits, the twin's type
        g.table("FV_" + T, t, vals)
        a, b, c = "a_" + t, "b_" + t, "c_" + t
        load = ["for k in 0..%d:" % n, "    %s = FA_%s[k]" % (a, T), "    %s = FB_%s[k]" % (b, T),
                "    %s = %s(%s)" % (c, t, b)]

        def case(what, line, want, k_n=n, pre=None):
            cn, _ = g.new_case(what)
            g.table("FR%d" % cn, t, want)
            body.append(("f%d" % cn, (pre or load) + ["    " + line, "    if %s != FR%d[k]: fail(%d, k)" % (a, cn, cn)]))
        # in place behind casts that keep the bits (x = ufix(fix(x) + vx))
        case("%s = %s(%s(%s) + %s)" % (a, t, tw, a, b), "%s = %s(%s(%s) + %s)" % (a, t, tw, a, b),
             [wrap(x + y, t) for x, y in pairs])
        case("%s = %s(%s(%s) - %s)" % (a, t, tw, a, b), "%s = %s(%s(%s) - %s)" % (a, t, tw, a, b),
             [wrap(x - y, t) for x, y in pairs])
        case("+= field", "%s += %s" % (a, c), [wrap(x + y, t) for x, y in pairs])
        case("-= field", "%s -= %s" % (a, c), [wrap(x - y, t) for x, y in pairs])
        for k in ([1, 256, 768] if t in ("fix", "ufix") else [1, 3, 200 if BITS[t] == 16 else 100]):
            case("+ const", "%s = %s + %s" % (a, a, lit(k, t)), [wrap(x + k, t) for x, _ in pairs])
            case("- const", "%s = %s - %s" % (a, a, lit(k, t)), [wrap(x - k, t) for x, _ in pairs])
        case("copy", "%s = %s" % (a, c), [wrap(y, t) for _, y in pairs])
        # a local and a field (the field read into DE)
        case("local + field", "let h: %s = FA_%s[k]\n        %s = h + %s" % (t, T, a, c), [wrap(x + y, t) for x, y in pairs])
        case("local - field", "let h: %s = FA_%s[k]\n        %s = h - %s" % (t, T, a, c), [wrap(x - y, t) for x, y in pairs])
        # comparisons of a field: with 0, with constants of a low byte 0
        one = ["for k in 0..%d:" % len(vals), "    %s = FV_%s[k]" % (a, T)]
        ops = ["==", "!="] + (["<", ">="] if SIGNED[t] else [">", "<="])
        ks = [0]
        if BITS[t] == 16:
            lo, hi = (-32768, 32767) if SIGNED[t] else (0, 65535)
            ks += [k for k in (256, 0x1200, 0x7F00, -256, -0x1200, 0xC000) if lo <= k <= hi]
        for k in ks:
            for op in (ops if k == 0 else ["<", ">="]):
                cn, _ = g.new_case("%s %s" % (op, k))
                g.table("FW%d" % cn, "u8", [1 if cmp(op, x, k) else 2 for x in vals])
                body.append(("f%d" % cn, one + [
                    "    gb = 0",
                    "    if %s %s %s: gb = 1" % (a, op, lit(k, t)),
                    "    if not (%s %s %s): gb += 2" % (a, op, lit(k, t)),
                    "    if gb != FW%d[k]: fail(%d, k)" % (cn, cn)]))
        # a wide field as a byte: a fix's whole part, an integer's low byte
        if BITS[t] == 16:
            for to in ("u8", "i8"):
                cn, _ = g.new_case("%s(%s)" % (to, a))
                g.table("FC%d" % cn, to, [wrap(x >> 8 if t in ("fix", "ufix") else x, to) for x in vals])
                body.append(("f%d" % cn, one + [
                    "    let r: %s = %s(%s)" % (to, to, a),
                    "    if r != FC%d[k]: fail(%d, k)" % (cn, cn)]))
    fields = "".join("    a_%s: %s\n    b_%s: %s\n    c_%s: %s\n" % (t, t, t, TWIN[t], t, t) for t in types)
    procs = "".join("    proc %s():\n%s" % (name, "".join("        " + l.replace("\n", "\n    ") + "\n" for l in lines))
                    for name, lines in body)
    calls = "".join("        %s()\n" % name for name, _ in body)
    if pool:
        g.decls.append("\nactor P max 3:\n%s\n%s    update:\n%s" % (fields, procs, calls))
        g.procs.append("proc run():\n    spawn P()\n    spawn P()\n    spawn P()\n    update all P\n")
    else:
        g.decls.append("\nactor S:\n%s\n%s    update:\n%s" % (fields, procs, calls))
        g.procs.append("proc run():\n    spawn S()\n    update all S\n")
    g.calls.append("run")
    return g


def main():
    os.makedirs(OUT, exist_ok=True)
    for t in ("u8", "i8", "u16", "i16", "fix", "ufix"):
        g, gk = one_type(t)
        g.write(header(g.name, "%s's arithmetic, comparisons, shifts of two variables" % t, g.case))
        gk.write(header(gk.name, "%s's arithmetic and comparisons with constants" % t, gk.case - g.case))
    g = mixed()
    g.write(header(g.name, "mixed types, their comparisons, casts", g.case))
    for pool in (False, True):
        g = actors(pool)
        g.write(header(g.name, "the arithmetic on %s fields" % ("a pool's (3 slots)" if pool else "a singleton's"), g.case))


if __name__ == "__main__":
    main()
