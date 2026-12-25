#!/usr/bin/env python3
"""system.py: the whole system on an ext2 disk of its own, beside a FAT
partition it started from (/boot), as a card for a Raspberry Pi has them
(doc/decisions/ext2-system-disk.md, step 3). Commands typed in its shell; the
power cut while it writes; started again.
Lines "ext2: system: ... ok" or "FAIL". ARCH: as tools/run-qemu.sh."""
import os, re, shutil, signal, struct, subprocess, sys, tempfile, time
here = os.path.dirname(os.path.abspath(__file__)); root = os.path.dirname(os.path.dirname(here)); os.chdir(root)
os.environ["PATH"] += ":/usr/sbin:/sbin"
D = os.environ.get("KEEPDIR") or tempfile.mkdtemp(); os.makedirs(D, exist_ok=True)
slow = 3 if os.environ.get("ARCH") == "aarch64" else 1
FAT, EXT2 = 65536, 200 * 2048                       # (sectors)

def run(*a, **k): return subprocess.run(a, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **k)
def out(*a): return run(*a).stdout.decode("utf-8", "replace")
def say(what, ok, more=""): print("ext2: system: %s: %s" % (what, "ok" if ok else "FAIL " + more[-700:]), flush=True)

def disk():
    r = D + "/root"
    for d in ("etc/secrets", "home/user", "var/log", "local/bin"): os.makedirs(r + "/" + d)
    open(r + "/home/user/hello.txt", "w").write("hello from ext2\n")
    open(r + "/etc/secrets/probe", "w").write("s3cret-probe\n")
    shutil.copy("tests/mounts/fsdirect.byte", r + "/home/user/fsdirect.byte")
    img = D + "/disk.img"
    with open(img, "wb") as f: f.truncate((2048 + FAT + EXT2) * 512)
    # (the MBR by hand: the tests' container has no sfdisk)
    mbr = bytearray(512); mbr[510:512] = b"\x55\xaa"
    for n, (kind, at, size) in enumerate(((0x0C, 2048, FAT), (0x83, 2048 + FAT, EXT2))):
        mbr[446 + 16 * n:462 + 16 * n] = bytes([0, 254, 255, 255, kind, 254, 255, 255]) + struct.pack("<II", at, size)
    with open(img, "r+b") as f: f.write(mbr)
    run("mkfs.fat", "-C", "-F", "16", "-n", "BOOT", D + "/boot.img", str(FAT // 2))
    open(D + "/wifi.env", "w").write("WIFI_SSID=probe\n"); open(D + "/config.txt", "w").write("gpu_mem=64\n")
    run("mcopy", "-i", D + "/boot.img", D + "/wifi.env", D + "/config.txt", "::")
    run("mke2fs", "-q", "-F", "-t", "ext2", "-b", "4096", "-L", "MYNOS", "-E", "root_owner=1000:1000", "-d", r, D + "/e.img", "%dk" % (EXT2 // 2))
    with open(img, "r+b") as f:
        for part, at in (("boot.img", 2048), ("e.img", 2048 + FAT)): f.seek(at * 512); f.write(open(D + "/" + part, "rb").read())
    return img

class Machine:
    def __init__(self, img, n):
        self.log, self.mon, self.typed = D + "/log%d" % n, D + "/mon%d" % n, 100
        open(self.log, "w").close()
        lib = subprocess.check_output(["tools/ocamlrun-path.sh"], text=True).strip()
        self.q = subprocess.Popen(["tools/run-qemu.sh", lib, "services/registry/registry", "services/fs/memrofs/memrofsd", "system/ramdisk.dsk",
            "--", "-machine", "vmport=off", "-display", "none", "-serial", "null", "-serial", "file:" + self.log, "-monitor", "unix:%s,server,nowait" % self.mon],
            env=dict(os.environ, DISK=img, MEM="512"), stdout=open(D + "/qemu%d" % n, "w"), stderr=subprocess.STDOUT, start_new_session=True)
        self.up = self.wait(r"mynos:/", 60)
        time.sleep(slow)
    def said(self): return re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]", "", open(self.log, errors="replace").read().replace("\r", ""))
    def wait(self, what, s):
        end = time.time() + s * slow
        while time.time() < end:
            if re.search(what, self.said(), re.M): return True
            time.sleep(0.2)
        return False
    def type(self, line, s=20):                     # what it said, until the line after it
        self.typed += 1; n = self.typed; was = len(self.said())
        run("tools/type-keys.py", self.mon, line + "; echo done-$((%d + 1))\\n" % (n - 1))
        self.wait(r"^done-%d$" % n, s)
        return self.said()[was:]
    def cut(self):
        try: os.killpg(self.q.pid, signal.SIGKILL)
        except ProcessLookupError: pass
        self.q.wait()

img = disk()
m = Machine(img, 1)
ns = m.type("ns")
say("started, /boot beside it", m.up and all(l in ns for l in ("ext2 on /mnt/disk0", "ext2:home on /home", "fatfs-boot on /boot")), ns)
t = m.type("cat hello.txt /boot/config.txt; ls /boot /etc/secrets")
say("files of both", "hello from ext2" in t and "gpu_mem=64" in t, t)
say("wifi.env from /boot to the secrets", bool(re.search(r"^wifi.env", t, re.M)) and "wifi.env: from /boot to /etc/secrets" in m.said(), t)
t = m.type("./fsdirect.byte ext2 etc/secrets/probe; ./fsdirect.byte ext2 etc mv etc2; cat /etc/secrets/probe")
say("the secrets are secretsd's", "fsdirect: etc/secrets/probe: denied" in t and "etc -> etc2: denied" in t and "s3cret-probe" in t, t)
m.type("echo made here > made.txt; mkdir d; cp hello.txt d/two")
t = m.type("kill $(ps | while read p q r n s; do case $n$s in ext2fs*) echo $p;; esac; done)")
back = m.wait(r"ext2fs: ext2 mounted at /mnt/disk0[\s\S]*ext2fs: ext2 mounted at /mnt/disk0", 30)
t = m.type("cat made.txt")
say("ext2fs ended, started again", back and "made here" in t.split("cat made.txt")[-1], t)
# the power goes while it writes
run("tools/type-keys.py", m.mon, "i=0; while [ $i -lt 5000 ]; do echo $i > f$i; cp fsdirect.byte g; i=$((i+1)); done\\n")
time.sleep(5 * slow)
m.cut()
part = D + "/after.img"
def linux(name):
    with open(img, "rb") as f, open(name, "wb") as g: f.seek((2048 + FAT) * 512); g.write(f.read(EXT2 * 512))
linux(part); dirty = not open(part, "rb").read(1024 + 60)[1024 + 58] & 1       # (the superblock: in use)
m = Machine(img, 2)
t = m.type("cat made.txt d/two f1; echo again > again.txt; cat again.txt")
say("the power cut while it wrote: checked, and it goes on", dirty and "it was not left clean: checked in" in m.said()
    and all(l in t for l in ("made here", "hello from ext2", "again")), t + "\n(in use before: %s)" % dirty)
time.sleep(5 * slow)
m.type("ls > /dev/null"); time.sleep(4 * slow); m.cut()
linux(part); r = run("e2fsck", "-fn", part)
say("e2fsck finds nothing wrong", r.returncode == 0, r.stdout.decode())
t = out("debugfs", "-R", "stat /home/user/made.txt", part)
say("its files are of user 1000", re.search(r"User: +1000 +Group: +1000", t) is not None, t)
# the machine turned off as it should be, just after a file was written, with a
# program that writes until the end (logd did, now and then)
m = Machine(img, 3)
run("tools/type-keys.py", m.mon, "cat made.txt; while true; do echo x > w.txt; done & echo late > late.txt; shutdown\\n")
try: m.q.wait(30 * slow); off = True
except subprocess.TimeoutExpired: off = False
m.cut(); linux(part)
clean = open(part, "rb").read(1024 + 60)[1024 + 58] & 1; t = out("debugfs", "-R", "cat /home/user/late.txt", part)
say("turned off just after a file was written: there, and the disk clean", off and clean and "late" in t, "off: %s, clean: %s, %s" % (off, clean, t))
if not os.environ.get("KEEPDIR"): shutil.rmtree(D)
