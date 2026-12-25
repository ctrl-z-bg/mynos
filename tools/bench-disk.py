#!/usr/bin/env python3
"""bench-disk.py: the system's disk as FAT32 and as ext2, the same work on
both (tests/bench/disk.c), in QEMU with KVM: milliseconds, and the requests
and KB the drive had (QEMU's own count: what a slow card feels, which this
PC's memory hides). The reading after a restart, nothing in memory.
doc/decisions/ext2-system-disk.md.

  tools/bench-disk.py [ROUNDS]        (3; the median) ARCH: as run-qemu.sh
Needs mtools, mkfs.fat, e2fsprogs: here, or in the mynos-test container
(tools/in-container.sh test, without KVM there: slower)."""
import os, re, shutil, signal, socket, statistics, subprocess, sys, tempfile, time
os.chdir(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))); os.environ["PATH"] += ":/usr/sbin:/sbin"
rounds = int(sys.argv[1]) if len(sys.argv) > 1 else 3
D = tempfile.mkdtemp(); MB = 256
def run(*a): subprocess.run(a, check=True, stdout=subprocess.DEVNULL, stdin=subprocess.DEVNULL)

def monitor(path, line):
    s = socket.socket(socket.AF_UNIX); s.connect(path); s.settimeout(5); out = b""
    s.sendall(line.encode() + b"\n")
    try:
        while out.count(b"(qemu)") < 2:
            d = s.recv(65536)
            if not d: break
            out += d
    except socket.timeout: pass
    s.close(); return out.decode("utf-8", "replace")

class Machine:
    def __init__(self, img):
        self.log, self.mon = D + "/log", D + "/mon"; open(self.log, "w").close()
        lib = subprocess.check_output(["tools/ocamlrun-path.sh"], text=True).strip()
        self.q = subprocess.Popen(["tools/run-qemu.sh", lib, "services/registry/registry", "services/fs/memrofs/memrofsd", "system/ramdisk.dsk", "--",
            "-display", "none", "-serial", "null", "-serial", "file:" + self.log, "-monitor", "unix:%s,server,nowait" % self.mon],
            env=dict(os.environ, DISK=img, MEM="512"), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        self.wait("mynos:/", 90); time.sleep(6)                  # (the services started, the disk quiet)
    def said(self): return open(self.log, errors="replace").read()
    def wait(self, what, s):
        end = time.time() + s
        while what not in self.said():
            if time.time() > end or self.q.poll() is not None: sys.exit("bench-disk: no %r: %s" % (what, self.said()[-600:]))
            time.sleep(0.1)
    def counts(self):
        m = [re.search(k + r"=(\d+)", l) for l in monitor(self.mon, "info blockstats").splitlines() if "wr_operations" in l and "rd_bytes=0 " not in l
             for k in ("rd_operations", "rd_bytes", "wr_operations", "wr_bytes")]
        return [int(x[1]) for x in m[:4]]
    def disk(self, what):
        was, n = self.counts(), self.said().count("disk: done")
        run("tools/type-keys.py", self.mon, "./disk %s try\\n" % what)
        end = time.time() + 300
        while self.said().count("disk: done") == n:
            if time.time() > end or "disk: FAIL" in self.said(): sys.exit("bench-disk: " + self.said()[-600:])
            time.sleep(0.1)
        time.sleep(3)                                             # (what is written later, counted too)
        return [b - a for a, b in zip(was, self.counts())]
    def off(self):
        run("tools/type-keys.py", self.mon, "shutdown\\n")
        try: self.q.wait(40)
        except subprocess.TimeoutExpired: os.killpg(self.q.pid, signal.SIGKILL); self.q.wait()

times, drive = {}, {}
for r in range(rounds):
    for kind in ("FAT32", "ext2"):
        img = D + "/disk.img"
        if os.path.exists(img): os.remove(img)
        run("mkfs.fat", "-C", "-F", "32", "-n", "MYNOS", D + "/fat.img", str(MB * 1024)); run("tools/disk-folders.sh", D + "/fat.img")
        run("mcopy", "-i", D + "/fat.img", "tests/bench/disk", "::/home/user/disk")
        if kind == "ext2": run("tools/ext2-disk.py", "make", img, str(MB), D + "/fat.img"); os.remove(D + "/fat.img")
        else: os.rename(D + "/fat.img", img)
        m = Machine(img); drive.setdefault(("write", kind), []).append(m.disk("write")); t = m.said(); m.off()
        m = Machine(img); drive.setdefault(("read", kind), []).append(m.disk("read")); drive.setdefault(("remove", kind), []).append(m.disk("remove")); t += m.said(); m.off()
        for what, ms in re.findall(r"disk: (\S+) (\d+)\r?$", t, re.M): times.setdefault(what, {}).setdefault(kind, []).append(int(ms))
print("%-18s %10s %10s   ms, median of %d" % ("", "FAT32", "ext2", rounds))
for what, k in times.items(): print("%-18s %10d %10d   %s" % (what, statistics.median(k["FAT32"]), statistics.median(k["ext2"]), k))
print("\nthe drive: %-7s %8s %10s %8s %10s" % ("", "reads", "KB", "writes", "KB"))
for (what, kind), l in sorted(drive.items()): a = [statistics.median(x) for x in zip(*l)]; print("%-8s %-9s %8d %10d %8d %10d" % (what, kind, a[0], a[1] / 1024, a[2], a[3] / 1024))
shutil.rmtree(D)
