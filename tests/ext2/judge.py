#!/usr/bin/env python3
"""judge.py write LOG DISK        after the writer's test: e2fsck finds nothing
                                 to say, and Linux's tools find on the disk
                                 what MyNOS's model of it had
judge.py cuts IMAGE DISK [N]     the disk as it was after N of the writes that
                                 MyNOS put down on DISK (from IMAGE): each
                                 repaired by e2fsck without losing what a
                                 program had been told was written; and by
                                 ext2fs's own check (checkimg), after which
                                 e2fsck finds nothing, also when the repair
                                 was cut itself
Lines "ext2: ... ok" or "FAIL"."""
import concurrent.futures, hashlib, os, random, re, shutil, subprocess, sys, tempfile
os.environ["PATH"] += ":/usr/sbin:/sbin"

def run(*a):
    p = subprocess.run(a, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return p.returncode, p.stdout.decode("utf-8", "replace")

def found(image, folder):
    """what is on an image: {path: ("F", size, md5) or ("D",)}"""
    os.makedirs(folder)
    run("debugfs", "-R", "rdump / " + folder, image)
    out = {}
    for d, dirs, files in os.walk(folder):
        for x in dirs + files:
            path = os.path.join(d, x)
            if os.path.islink(path): out[os.path.relpath(path, folder)] = ("L", os.readlink(path))
            elif os.path.isdir(path): out[os.path.relpath(path, folder)] = ("D",)
            else:
                os.chmod(path, 0o600)       # (rdump gives it its own)
                data = open(path, "rb").read()
                out[os.path.relpath(path, folder)] = ("F", len(data), hashlib.md5(data).hexdigest())
    out.pop("lost+found", None)
    return out

def serious_in(text):
    """what e2fsck repairs and must never find after us. (A block in use that
    its bitmap says free, "+": it is repaired too, but a disk used so gives
    the block to another file)"""
    return re.findall(r"(?i)multiply-claimed|illegal|deleted/unused|invalid|corrupt|bad |bitmap differences:.*\+", text)

def say(what, ok, more=""):
    print("ext2: %s %s" % (what, "ok" if ok else "FAIL " + more))
    return ok

if sys.argv[1] == "write":
    log, disk = sys.argv[2:4]
    model = {}
    for line in open(log, errors="replace"):
        line = line.rstrip("\r\n")
        m = re.match(r"model: D (.*)$", line)
        if m: model[m[1]] = ("D",)
        m = re.match(r"model: L (.*) (\S+)$", line)
        if m: model[m[1]] = ("L", m[2])
        m = re.match(r"model: F (.*) (\d+) ([0-9a-f]{32})$", line)
        if m: model[m[1]] = ("F", int(m[2]), m[3])
    code, text = run("e2fsck", "-fn", disk)
    say("written, e2fsck finds nothing wrong:", code == 0 and "not cleanly" not in text, "\n" + text[:1500])
    with tempfile.TemporaryDirectory() as t:
        there = found(disk, t + "/x")
    differ = [p for p in sorted(set(model) | set(there)) if model.get(p) != there.get(p)]
    say("written, %d things read back by Linux's tools as they should be:" % len(model), len(model) > 20 and not differ,
        "%d differ: %s" % (len(differ), "; ".join("%s: %s, not %s" % (p, there.get(p), model.get(p)) for p in differ[:4])))
    sys.exit()

if sys.argv[1] == "left":               # a disk left with a file open and without a name
    code, text = run("e2fsck", "-fy", sys.argv[2])
    code2, _ = run("e2fsck", "-fn", sys.argv[2])
    say("posix: only blocks and counts to repair:", code <= 1 and code2 == 0 and not serious_in(text), "\n" + text[:1500])
    sys.exit()

image, disk = sys.argv[2:4]
CHECK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "checkimg")
if os.environ.get("KEEP_CUTS"): shutil.copy(image, os.environ["KEEP_CUTS"] + ".image"); run("cp", "--sparse=always", disk, os.environ["KEEP_CUTS"] + ".disk")
points = int(sys.argv[4]) if len(sys.argv) > 4 else 200
base = open(image, "rb").read()
log = open(disk, "rb").read()
writes, events, at = [], [], 0          # events: (after how many writes, kind, ...)
while True:
    end = log.index(b"\n", at * 512)
    line = log[at * 512:end].decode()
    w = line.split(" ", 3)
    at = end // 512 + 1                 # (a long path: more than a sector)
    if w[0] == "WRITE":
        n = int(w[2])
        writes.append((int(w[1]), log[at * 512:(at + n) * 512]))
        at += n
    elif w[0] in ("BEGIN", "END"): events.append((len(writes), w[0], int(w[1])))
    elif w[0] == "TOUCH": events.append((len(writes), "TOUCH", int(w[1]), line.split(" ", 2)[2]))
    elif w[0] in ("SAFE", "GONE"): events.append((len(writes), w[0], w[1], w[2], w[3]))
    elif line == "THE END": break
    else: sys.exit("ext2: the writes put down: FAIL, a line %r at sector %d" % (line, at - 1))
touched = {}
for e in events:
    if e[1] == "TOUCH": touched.setdefault(e[2], []).append(e[3])

def promised(k, torn):
    """what must be there after k writes (torn: and a part of the next, whose
    operation has begun then)"""
    p = {}
    for e in events:
        if e[0] > k: break
        if e[1] == "BEGIN" and (e[0] < k or torn or k == len(writes)):
            for x in touched.get(e[2], []): p.pop(x, None)
        elif e[1] == "SAFE": p[e[4]] = ("D",) if e[2] == "dir" else ("L", e[3]) if e[2] == "link" else ("F", int(e[2]), e[3])
        elif e[1] == "GONE": p[e[4]] = None
    return p

def ours(k, torn, b, t):
    """the same disk repaired by ext2fs's own check: what is wrong, or None"""
    if b[1024 + 58] & 1: return None        # (left clean: not looked at)
    name = t + "/ours"
    for cut in (None, random.Random(k + 1).randrange(12)):
        open(name, "wb").write(b)
        said = ""
        if cut is not None: said = run(CHECK, "-cut", str(cut), name)[1]
        said += run(CHECK, name)[1]
        if ": repaired: " not in said.splitlines()[-1]: return said
        code, text = run("e2fsck", "-fn", name)
        if code or "not cleanly" in text: return said + text
        there = found(name, t + "/o%s" % cut)
        wrong = [(p, there.get(p), v) for p, v in promised(k, torn).items() if there.get(p) != v]
        if wrong: return said + "lost: %s" % wrong[:3]
    return None

def one(k):
    # (half of the cuts are inside a write of several sectors, which go in
    # order: some of them are there)
    torn = writes[k][1] if k < len(writes) and k % 2 else b""
    with tempfile.TemporaryDirectory() as t:
        b = bytearray(base)
        for lba, data in writes[:k]: b[lba * 512:lba * 512 + len(data)] = data
        n = random.Random(k).randrange(len(torn) // 512) * 512 if torn else 0
        if n: b[writes[k][0] * 512:writes[k][0] * 512 + n] = torn[:n]
        name = t + "/image"
        open(name, "wb").write(b)
        code, text = run("e2fsck", "-fy", name)
        code2, _ = run("e2fsck", "-fn", name)
        there = found(name, t + "/x")
        wrong = [(p, there.get(p), v) for p, v in promised(k, n > 0).items() if there.get(p) != v]
        # (an inode without a name yet, or any more, goes to lost+found or is
        # cleared: what a cut in the middle of a creation or a removal leaves)
        serious = serious_in(text)
        return k, code, code2, wrong, len(promised(k, n > 0)), sorted(set(serious)), text, ours(k, n > 0, b, t)

rnd = random.Random(1)
ks = sorted(rnd.sample(range(len(writes) + 1), min(points, len(writes) + 1)))
results = list(concurrent.futures.ThreadPoolExecutor(max(2, min(8, os.cpu_count() or 2))).map(one, ks))
beyond = [r for r in results if r[1] > 1 or r[2] != 0]
lost = [r for r in results if r[3]]
serious = [r for r in results if r[5]]
clean = sum(r[1] == 0 for r in results)
print("ext2: cuts: %d places of %d writes; %d disks with nothing to repair, up to %d files and folders promised at once" %
      (len(ks), len(writes), clean, max(r[4] for r in results)))
say("cuts: every disk repaired by e2fsck:", not beyond, "after %s writes:\n%s" % (beyond[0][0], beyond[0][6][:1500]) if beyond else "")
say("cuts: nothing lost of what was written:", not lost, "%d disks; after %s writes: %s" % (len(lost), lost[0][0], lost[0][3][:3]) if lost else "")
say("cuts: only blocks and counts to repair:", not serious,
    "%d disks; after %d writes: %s\n%s" % (len(serious), serious[0][0], serious[0][5], serious[0][6][:1200]) if serious else "")
bad = [r for r in results if r[7]]
say("cuts: every disk repaired by ext2fs's own check, nothing lost:", not bad,
    "%d disks; after %d writes: %s" % (len(bad), bad[0][0], bad[0][7][:1500]) if bad else "")
