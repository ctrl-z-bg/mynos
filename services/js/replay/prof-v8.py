#!/usr/bin/env python3
"""prof-v8.py PROFILE PROGRAM [REQUEST]: a profile of prof-v8.cc's read: where
jsd-v8's time went, in the longest request (or REQUEST; all: every one)."""
import bisect, collections, re, subprocess, sys
C = collections.Counter
prof, prog = sys.argv[1], sys.argv[2]
syms = []
for l in subprocess.run(["nm", "-nC", prog], capture_output=True, text=True).stdout.splitlines():
    a = l.split(" ", 2)
    if len(a) == 3 and a[1] in "tTwW": syms.append((int(a[0], 16), a[2]))
at = [a for a, _ in syms]; END = syms[-1][0] + 65536
def native(pc):
    if pc >= END: return None
    i = bisect.bisect_right(at, pc) - 1
    return re.sub(r"\(.*", "", syms[i][1]) or syms[i][1][:80] if i >= 0 else None
events, samples = [], []
for l in open(prof, errors="replace"):
    k = l[0]
    if k == "A": _, q, s, n, name = l.rstrip("\n").split(" ", 4); events.append(("A", int(s, 16), int(n), name))
    elif k == "M": _, q, a, b, n = l.split(); events.append(("M", int(a, 16), int(b, 16), int(n)))
    elif k == "S": v = l.split(); samples.append((int(v[1]), int(v[2]), int(v[3]), [int(x, 16) for x in v[4:]]))
code, starts = {}, []          # (start -> (len, name)), as of the event reached
def put(s, n, name):
    if s not in code: bisect.insort(starts, s)
    code[s] = (n, name)
def find(pc):
    i = bisect.bisect_right(starts, pc) - 1
    if i >= 0:
        n, name = code[starts[i]]
        if pc <= starts[i] + n: return name
per = C(s[1] for s in samples); req = sys.argv[3] if len(sys.argv) > 3 else str(per.most_common(1)[0][0])
STATES = ["JS", "GC", "parser", "bytecode compiler", "compiler", "other", "external", "atomics wait", "idle", "logging"]
self_, incl, nat, state, groups, tiers, N, e = C(), C(), C(), C(), C(), C(), 0, 0
gnat = collections.defaultdict(C); pself = C()
for seq, rq, st, pcs in samples:
    while e < seq:
        v = events[e]; e += 1
        if v[0] == "A": put(v[1], v[2], v[3])
        elif v[1] in code: n, name = code.pop(v[1]); starts.remove(v[1]); put(v[2], n, name)
    if req != "all" and rq != int(req): continue
    N += 1
    top = native(pcs[0]) or find(pcs[0]) or "(generated, no name)"
    fr = []
    for pc in pcs[1:] if len(pcs) > 1 else pcs:
        n = find(pc)
        if n and re.match(r"(JS|Function|Script|Eval|LazyCompile|Module):", n): fr.append(n)
    sname = STATES[st] if 0 <= st < len(STATES) else "none"
    state[sname] += 1; nat[top[:110]] += 1
    names = [re.sub(r"^\w+:[~*^+']*", "", x) for x in fr]
    short = [re.sub(r"https?://\S*/", "", x) for x in names]
    for x in set(short): incl[x] += 1
    ours = bool(short) and re.search(r"(prelude|url|webaudio)\.js", short[0])
    if fr: self_[short[0]] += 1; t = re.match(r"\w+:([~*^+']*)", fr[0]).group(1); tiers[t or "-"] += 1
    g = "collecting" if sname == "GC" else "parsing and compiling" if sname in ("parser", "bytecode compiler", "compiler") else \
        "the replay's own (DOM's stand-in)" if re.match(r"rr_|hash$|give$|clock_of|trace$", top) else \
        "no script" if not fr else "Ariadne's JavaScript" if ours else "the page's JavaScript"
    groups[g] += 1; gnat[g][top[:70]] += 1
p = lambda v: f"{100 * v / N:5.1f}%"
print("request", req, "samples", N, "of", len(samples))
for n, c, k in (("groups", groups, 9), ("V8's state", state, 10), ("tier (~ interpreted, ^ baseline, + maglev, * turbofan)", tiers, 8)):
    print("==", n); [print(p(v), x) for x, v in c.most_common(k)]
for g, _ in groups.most_common(): print("== in", g); [print("  ", p(v), x) for x, v in gnat[g].most_common(12)]
print("== functions, self"); [print(p(v), x[:120]) for x, v in self_.most_common(40)]
print("== functions, with what they call"); [print(p(v), x[:120]) for x, v in incl.most_common(60)]
