#!/usr/bin/env python3
"""fatcuts.py fat16|fat32|exfat SEED: random operations on a FAT volume, or an
exFAT one (exfatfs: mynos-9hl9), each write
put down in order (ops.ml, cuts); then the disk as it was after EVERY one of
them, a machine that stops there (mynos-4qc2): no cluster in two files, unless
both names are marked as one file's (a rename between two sectors, fatfs.ml),
none that a file leads to free, no file longer than its clusters; what a
program had been told was written is there; a name given to another file is
there all the time. Then some of those disks, all those with such marks or as
many as fit among them, given to MyNOS again: read, half the files removed,
others made, and fsck.fat finds no cluster in two files and none free in one.
Lines "ext2: fatcuts: ... ok" or "FAIL". ARCH: as tools/run-qemu.sh."""
import concurrent.futures, hashlib, mmap, os, re, shutil, signal, struct, subprocess, sys, tempfile, time
here = os.path.dirname(os.path.abspath(__file__)); root = os.path.dirname(os.path.dirname(here))
os.environ["PATH"] += ":/usr/sbin:/sbin"
FROM, TO = 0xF1, 0xF2                       # (fatfs.ml: the two names of a file being moved)

class Volume:
    def __init__(self, b):
        self.b = b; w = lambda o: struct.unpack_from("<H", b, o)[0]; d = lambda o: struct.unpack_from("<I", b, o)[0]
        self.spc, self.reserved, nfats, roots = b[13], w(14), b[16], w(17)
        self.fatsize = w(22) or d(36); total = w(19) or d(32)
        self.root = self.reserved + nfats * self.fatsize; self.data = self.root + (roots * 32 + 511) // 512
        self.n = (total - self.data) // self.spc; self.wide = self.n >= 65525; self.rootc = d(44) if self.wide else 0
    def chain(self, c, where):
        """its clusters, or what is wrong"""
        out, b, base = [], self.b, self.reserved * 512
        while True:
            if not 2 <= c < self.n + 2: return out, "%s leads to cluster %d" % (where, c)
            out.append(c)
            v = struct.unpack_from("<I", b, base + 4 * c)[0] & 0x0FFFFFFF if self.wide else struct.unpack_from("<H", b, base + 2 * c)[0]
            if v == 0: return out, "%s leads to cluster %d, free" % (where, c)
            if v >= (0x0FFFFFF8 if self.wide else 0xFFF8): return out, None
            if len(out) > self.n: return out, "%s goes round" % where
            c = v
    def walk(self):
        """({path: (chain, size or None)}, what is wrong, the marked)"""
        files, wrong, owner, marked, meta = {}, [], {}, 0, set()
        def folder(sectors, rel):
            nonlocal marked
            meta.update(sectors)
            units = {}
            raw = b"".join(self.b[s * 512:s * 512 + 512] for s in sectors)
            for at in range(0, len(raw), 32):
                e = raw[at:at + 32]
                if e[0] == 0: break
                if e[0] == 0xE5: units = {}; continue
                if e[11] == 15:
                    if e[0] & 0x40: units = {}
                    units[e[0] & 63] = (e[1:11] + e[14:26] + e[28:32], e[13]); continue
                if e[11] & 8: units = {}; continue
                sum_ = 0
                for x in e[:11]: sum_ = ((sum_ & 1) << 7) + (sum_ >> 1) + x & 255
                name = e[:8].decode("latin-1").rstrip(); ext = e[8:11].decode("latin-1").rstrip()
                if e[12] & 8: name = name.lower()
                if e[12] & 16: ext = ext.lower()
                if ext: name += "." + ext
                if units and all(u[1] == sum_ for u in units.values()) and sorted(units) == list(range(1, len(units) + 1)):
                    name = b"".join(units[i][0] for i in sorted(units)).decode("utf-16-le", "replace").split("\0")[0]
                units = {}
                if name in (".", ".."):
                    continue
                path = rel + name; size = struct.unpack_from("<I", e, 28)[0]; isdir = e[11] & 16
                first = struct.unpack_from("<H", e, 26)[0] | (struct.unpack_from("<H", e, 20)[0] << 16 if self.wide else 0)
                mine = (sectors[at // 512], at // 32 % 16)
                mark = (e[13], struct.unpack_from("<I", e, 14)[0], struct.unpack_from("<H", e, 18)[0]) if e[13] in (FROM, TO) else None
                if mark: marked += 1
                chain, bad = self.chain(first, path) if first else ([], None)
                if bad: wrong.append(bad)
                if isdir and not first: wrong.append("the folder %s has no cluster" % path)
                if not isdir and len(chain) * self.spc * 512 < size: wrong.append("%s: %d bytes, %d clusters" % (path, size, len(chain)))
                other = next((owner[c] for c in chain if c in owner), None)
                if other:
                    o, where, omark = other
                    if not (mark and omark and {mark[0], omark[0]} == {FROM, TO} and mark[1:] == where and omark[1:] == mine):
                        wrong.append("%s and %s share clusters" % (path, o))
                else:
                    for c in chain: owner[c] = (path, mine, mark)
                files[path] = (chain, None if isdir else size)
                if isdir and first and not bad and not other: folder([self.data + (c - 2) * self.spc + i for c in chain for i in range(self.spc)], path + "/")
        if self.wide:
            chain, bad = self.chain(self.rootc, "the root")
            if bad: wrong.append(bad)
            folder([self.data + (c - 2) * self.spc + i for c in chain for i in range(self.spc)], "")
        else: folder(list(range(self.root, self.data)), "")
        return files, wrong, marked, meta
    def content(self, chain, size):
        o = self.data * 512; k = self.spc * 512
        return hashlib.md5(b"".join(self.b[o + (c - 2) * k:o + (c - 1) * k] for c in chain)[:size]).hexdigest()

class Exfat:
    """the same of an exFAT volume: also that what a file has is not free in the
    bitmap. Of two names with the same clusters one is marked (exfatfs.ml)"""
    def __init__(self, b):
        self.b = b; d = lambda o: struct.unpack_from("<I", b, o)[0]
        self.fat, self.data, self.n, self.root, self.spc = d(80), d(88), d(92), d(96), 1 << b[109]
    def body(self, first, size, whole, where):
        """the clusters of these bytes (size None: as long as the chain)"""
        want = None if size is None else (size + self.spc * 512 - 1) // (self.spc * 512); out = []; c = first
        while want is None or len(out) < want:
            if not 2 <= c < self.n + 2: return out, "%s leads to cluster %d, %d of %s" % (where, c, len(out), want)
            out.append(c)
            if len(out) > self.n: return out, "%s goes round" % where
            if whole: c += 1; continue
            c = struct.unpack_from("<I", self.b, self.fat * 512 + 4 * c)[0]
            if c == 0xFFFFFFFF and want is None: break
        return out, None
    def sectors(self, chain): return [self.data + (c - 2) * self.spc + i for c in chain for i in range(self.spc)]
    def walk(self):
        files, wrong, owner, marked, meta, bitmap = {}, [], {}, 0, set(), None
        def take(chain, who):
            for c in chain:
                if c in owner: wrong.append("%s and %s share clusters" % (who, owner[c][0])); return False
            for c in chain: owner[c] = (who, None, None)
            return True
        def folder(chain, rel):
            nonlocal marked, bitmap
            sectors = self.sectors(chain); meta.update(sectors)
            raw = b"".join(self.b[s * 512:s * 512 + 512] for s in sectors); at = 0
            while at < len(raw) and raw[at]:
                if raw[at] in (0x81, 0x82):
                    first, size = struct.unpack_from("<IQ", raw, at + 20); c, bad = self.body(first, size, False, "a table")
                    if bad: wrong.append(bad)
                    take(c, "a table")
                    if raw[at] == 0x81: meta.update(self.sectors(c)); bitmap = b"".join(self.b[s * 512:s * 512 + 512] for s in self.sectors(c))
                n = raw[at + 1] + 1; e = raw[at:at + 32 * n]; v = 0
                if raw[at] != 0x85 or len(e) < 32 * n: at += 32; continue
                for i, x in enumerate(e):
                    if i not in (2, 3): v = ((v & 1) << 15 | v >> 1) + x & 0xFFFF
                if v != struct.unpack_from("<H", e, 2)[0]: at += 32; continue        # (no set: as exfatfs has it)
                at += 32 * n
                path = rel + b"".join(e[32 * k + 2:32 * k + 32] for k in range(2, n))[:2 * e[35]].decode("utf-16-le")
                valid, first, size = struct.unpack_from("<Q4xIQ", e, 40); whole = bool(e[33] & 2); isdir = e[4] & 16; mark = e[25] == 0x4D
                marked += mark
                chain, bad = self.body(first, size, whole, path) if first else ([], None)
                if bad: wrong.append(bad)
                if not first and size: wrong.append("%s: %d bytes, no cluster" % (path, size))
                if path in files: wrong.append("%s: twice" % path)
                files[path] = (chain, None if isdir else size)
                if chain and chain[0] in owner:
                    o, body, omark = owner[chain[0]]
                    if body != (first, size, whole) or mark == omark: wrong.append("%s and %s share clusters" % (path, o))
                elif take(chain, path):
                    if chain: owner[first] = (path, (first, size, whole), mark)
                    if isdir and chain and not bad: folder(chain, path + "/")
        chain, bad = self.body(self.root, None, False, "the root")
        if bad: wrong.append(bad)
        take(chain, "the root"); folder(chain, "")
        free = [c for c in owner if not bitmap[(c - 2) >> 3] >> ((c - 2) & 7) & 1] if bitmap else [0]
        if free: wrong.append("%s has cluster %d, free" % (owner.get(free[0], "?")[0], free[0]))
        return files, wrong, marked, meta
    content = Volume.content

def volume(b): return (Exfat if b[3:11] == b"EXFAT   " else Volume)(b)

def mapped(path):                           # (400 MB, of which a few are there)
    with open(path, "rb") as f: return mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)

def parse(log):
    """the writes, and (after how many, what) between them"""
    writes, events, at = [], [], 0
    while True:
        end = log.find(b"\n", at * 512); line = log[at * 512:end].decode(); w = line.split(" ", 3); at = end // 512 + 1
        if w[0] == "WRITE": n = int(w[2]); writes.append((int(w[1]), at, n)); at += n
        elif w[0] in ("BEGIN", "END"): events.append((len(writes), w[0], int(w[1]), None))
        elif w[0] == "TOUCH": events.append((len(writes), "TOUCH", int(w[1]), line.split(" ", 2)[2]))
        elif w[0] in ("SAFE", "GONE", "STAYS"): events.append((len(writes), w[0], w[1:3], w[3]))
        elif line == "THE END": return writes, events
        else: sys.exit("ext2: fatcuts: the writes put down: FAIL, a line %r" % line)

def judge(a):
    """the disks after writes lo to hi: [(k, wrong)], [the marked], how many looked at"""
    image, disk, lo, hi = a
    b = bytearray(open(image, "rb").read()); log = mapped(disk); writes, events = parse(log)
    touched = {}
    for e in events:
        if e[1] == "TOUCH": touched.setdefault(e[2], []).append(e[3])
    promised, stays, seen, out, marks, i, looked = {}, None, False, [], [], 0, 0
    kept = set()                            # (those an operation touches, promised until it began)
    v = volume(b); meta = None
    for k in range(hi):
        if k:
            lba, at, n = writes[k - 1]; b[lba * 512:(lba + n) * 512] = log[at * 512:(at + n) * 512]
        ended = False
        while i < len(events) and events[i][0] <= k:
            _, what, x, p = events[i]
            if what == "BEGIN":
                kept = {p for p in touched.get(x, []) if promised.get(p)}
                for p in touched.get(x, []): promised.pop(p, None)
            elif what == "END": stays = None
            # (a file made less than a second before, and not asked for by an
            # fsync, may not be there yet: then from when it is, mynos-69f2)
            elif what == "STAYS": stays = p; seen = p in kept or type(v) is not Volume   # (exFAT: at once)
            elif what == "SAFE": promised[p] = ("D",) if x[0] == "dir" else (int(x[0]), x[1]); ended = True
            elif what == "GONE": promised[p] = None; ended = True
            i += 1
        if k < lo: continue
        # (a write of data alone changes nothing of this)
        if k > lo and not ended and writes[k - 1][0] >= v.data and writes[k - 1][0] not in meta and not stays: continue
        looked += 1
        files, wrong, marked, meta = v.walk()
        if stays and stays in files: seen = True
        elif stays and seen: wrong.append("%s, given to another file: not there" % stays)
        for p, x in promised.items():
            f = files.get(p)
            if x is None: ok = f is None
            elif x == ("D",): ok = f and f[1] is None
            else: ok = f and f[1] == x[0] and (not (k % 5 == 0 or ended) or v.content(*f) == x[1])
            if not ok: wrong.append("%s: lost, or not what was written" % p)
        if wrong: out.append((k, wrong[:3]))
        if marked: marks.append(k)
    return out, marks, looked

def boot(D, plan, disk, files):
    open(D + "/plan", "w").write(plan + "\n")
    run = lambda *a, **k: subprocess.run(a, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **k)
    arm = os.environ.get("ARCH") == "aarch64"
    files = dict({"init.byte": "tests/ext2/ops.byte", "ocamlrun": "tests/ext2/ocamlrun", "vblkd": "tests/ext2/vblkd", "ata.byte": "services/ata/ata.byte",
                  "fatfs.byte": os.environ.get("FATFS", "services/fatfs/fatfs.byte"),
                  "exfatfs.byte": os.environ.get("EXFATFS", "services/exfat/exfatfs.byte"), "mountd": "services/mount/mountd", "etc/fstab": "tests/ext2/fstab",
                  "tmpfs.byte": "services/tmpfs/tmpfs.byte"}, **files)
    run(root + "/services/fs/memrofs/tool/createDisk", "plan=" + D + "/plan", *["%s=%s" % (k, os.path.join(root, f)) for k, f in files.items()], cwd=D)
    log = D + "/log"; open(log, "w").close()
    q = subprocess.Popen(["tools/run-qemu.sh", subprocess.check_output(["tools/ocamlrun-path.sh"], cwd=root, text=True).strip(),
                          "services/registry/registry", "services/fs/memrofs/memrofsd", D + "/ramdisk.dsk", "--", "-display", "none",
                          "-serial", "null", "-serial", "file:" + log], env=dict(os.environ, DISK=disk, MEM="320"), cwd=root,
                         stdout=open(D + "/qemu", "w"), stderr=subprocess.STDOUT, start_new_session=True)
    end = time.time() + float(os.environ.get("LIMIT", "240"))
    while time.time() < end and q.poll() is None:
        time.sleep(0.3)
        if re.search(r"^ops: ended|PANIC|^process 1 ", open(log, errors="replace").read(), re.M): break
    try: os.killpg(q.pid, signal.SIGTERM)
    except ProcessLookupError: pass
    try: q.wait(10)
    except subprocess.TimeoutExpired: os.killpg(q.pid, signal.SIGKILL); q.wait()
    L = open(log, errors="replace").read().replace("\r", "")
    wrong = re.findall(r"^ops: FAIL.*$|^fatfs: CHECK.*$", L, re.M)
    if not re.search(r"^ops: ended", L, re.M): wrong.append("the boot did not come to its end: " + L[-300:])
    return wrong, L

def main():
    kind, seed = sys.argv[1], sys.argv[2]
    D = os.environ.get("KEEPDIR") or tempfile.mkdtemp(); os.makedirs(D, exist_ok=True)
    def say(what, wrong): print("ext2: fatcuts: %s: %s: %s" % (kind, what, "FAIL " + str(wrong)[:1500] if wrong else "ok"), flush=True)
    img, disk = D + "/work.img", D + "/disk.img"
    size = 34000 if kind == "fat32" else 8192
    if kind == "exfat":
        open(img, "wb").truncate(1024 * size)
        subprocess.run(["mkfs.exfat", "-q", "-c", "%d" % (512 << int(seed) % 4), img], stdout=subprocess.DEVNULL, check=True)
    else: subprocess.run(["mkfs.fat", "-C", "-F", kind[3:], "-s", "1", "-n", "TRY", img, str(size)], stdout=subprocess.DEVNULL, check=True)
    program = "exfatfs.byte" if kind == "exfat" else "fatfs.byte"
    open(disk, "wb").truncate(400 << 20)
    arm = os.environ.get("ARCH") == "aarch64"
    drv = "vblkd vblk0" if arm or os.environ.get("VIRTIO") else "ata ata0"
    wrong, L = boot(D, "cuts %s %s %s %s" % (seed, os.environ.get("OPS", "300"), drv, program), disk, {"img/work": img})
    say("the operations", wrong)
    if wrong: return
    writes, events = parse(mapped(disk))
    n = len(writes) + 1; jobs = int(os.environ.get("JOBS", "4")); step = n // (4 * jobs) + 1
    with concurrent.futures.ProcessPoolExecutor(jobs) as ex:
        r = list(ex.map(judge, [(img, disk, lo, min(n, lo + step)) for lo in range(0, n, step)]))
    bad = [x for a in r for x in a[0]]; marks = [k for a in r for k in a[1]]
    print("ext2: fatcuts: %s: %d writes, %d disks looked at, %d with a file being moved" % (kind, n - 1, sum(a[2] for a in r), len(marks)))
    say("after every write, each cluster in one file, and nothing lost", "%d disks: %s" % (len(bad), bad[:int(os.environ.get("SHOW", "4"))]) if bad else "")
    # the second boot: disks with marks, and others
    many = 4 if kind == "fat32" else 12
    pick = [marks[i * len(marks) // many] for i in range(many)] if len(marks) >= many else marks + [i * n // many for i in range(many - len(marks))]
    log = mapped(disk); b = bytearray(open(img, "rb").read()); parts = {}
    for k in range(n):
        if k: lba, at, c = writes[k - 1]; b[lba * 512:(lba + c) * 512] = log[at * 512:(at + c) * 512]
        if k in pick: parts[k] = bytes(b)
    after = D + "/after.img"
    with open(after, "wb") as f:
        for k in pick: f.write(parts[k])
    wrong, L = boot(D, "after %d %d %s %s" % (len(pick), 2 * size, drv, program), after, {})
    with open(after, "rb") as f:
        for k in pick:
            b = bytearray(f.read(1024 * size)); files, w, marked, _ = volume(b).walk()
            if marked: w.append("%d names still marked" % marked)
            if len([p for p in files if p.startswith("after")]) != 20: w.append("the new files are not there")
            if kind == "exfat":
                if w: wrong.append("cut after %d writes: %s" % (k, w[:3]))
                continue
            one = D + "/one.img"; open(one, "wb").write(b)
            text = subprocess.run(["fsck.fat", "-n", one], stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout.decode("utf-8", "replace")
            if re.search(r"share clusters|Contains a free|Bad start|Start cluster|'\.\.'|\.\. ", text): w.append("fsck.fat: " + text[:500])
            if w: wrong.append("cut after %d writes: %s" % (k, w[:3]))
    say("%d of them used again" % len(pick), wrong)
    if not os.environ.get("KEEPDIR"): shutil.rmtree(D)

if __name__ == "__main__": main()
