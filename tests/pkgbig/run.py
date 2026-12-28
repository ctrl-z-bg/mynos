#!/usr/bin/env python3
"""run.py: pkg and archives of any size (mynos-7wqy.44): over 16 MB, what an
OCaml string can be on the i386, of both kinds, MyNOS's and pkgsrc's; and those
that must not go in: damaged, cut short, another's hash, no room for them; one
interrupted, one whose pkg was killed. After each nothing of it is left, and an
older version is still there. All made here, served by a web server of this
program's. Lines "pkgbig: FAT|ext2: ... ok" or "FAIL"; EXT2=1: an ext2 disk;
MEMORY=NAME,...:
only the memory pkg takes to install each (fit: 12 MB), and OLD=FILE, another pkg.byte, does. tests/users/machine.py: the machine."""
import hashlib, http.server, io, gzip, json, os, random, sys, tarfile, threading, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../users"))
import machine
from machine import *

def say(what, ok, more=""):
    machine.failed += not ok
    print("pkgbig: %s: %s: %s" % (kind, what, "ok" if ok else "FAIL " + re.sub(r"(?m)^.*\[=* *\] .*\n", "", more)[-1500:]), flush=True)

arch = {"i386": "i386", "x86_64": "x86_64", "aarch64": "aarch64"}[os.environ.get("ARCH", "i386")]
gen = re.search(r'^let generation = "(.*)"', open("pkg/pkgdb.ml").read(), re.M)[1]
MB = 1 << 20
noise = random.Random(44).randbytes(17 * MB)                  # (it does not compress)
W = D + "/web"; os.makedirs(W, exist_ok=True)
packages = []

def tar(files, fmt=tarfile.USTAR_FORMAT):
    b = io.BytesIO()
    with tarfile.open(fileobj=b, mode="w", format=fmt) as t:
        for name, what in files:
            i = tarfile.TarInfo(name)
            if isinstance(what, tuple): i.type, i.linkname = what; t.addfile(i)
            else: i.size = len(what); i.mode = 0o755; t.addfile(i, io.BytesIO(what))
    return b.getvalue()
def add(name, version, files, spoil=lambda z: z, size=None, hash=None, pkgsrc=False, listed=None, needs=(), room=None):
    """a package: its archive, as [spoil] leaves it, and its entry in the index (that of the spoiled one)"""
    if pkgsrc:
        plist = "@name %s-%s\n@cwd /usr/local\n" % (name, version) + "".join(f + "\n" for f in listed or [f for f, _ in files])
        files = [("+CONTENTS", plist.encode()), ("+COMMENT", b"big\n")] + files
    else:
        files = [("./package.json", json.dumps({"name": name, "version": version, "kind": "native", "generation": gen, "depends": list(needs)}).encode())] + files
    z = spoil(gzip.compress(tar(files, tarfile.PAX_FORMAT if pkgsrc else tarfile.USTAR_FORMAT), 1, mtime=0))
    f = "%s-%s.tar.gz" % (name, version); open(W + "/" + f, "wb").write(z)
    packages[:] = [p for p in packages if p["name"] != name] + [
        {"name": name, "version": version, "description": name, "license": "MIT", "kind": "pkgsrc" if pkgsrc else "native",
         "generation": gen, "min_mynos": gen, "depends": list(needs), "programs": [],
         "archives": {arch: {"url": f, "size": size or len(z), "blake2b-256": hash or hashlib.blake2b(z, digest_size=32).hexdigest(), "compression": "gzip", **({"installed": room[0] * 1024, "links": room[1] * 1024} if room else {})}}}]
def index(): open("%s/index-%s.json" % (W, gen), "w").write(json.dumps({"format": 2, "packages": packages}))

class Web(http.server.BaseHTTPRequestHandler):
    pace = 0                                                   # (seconds between two pieces of 256 KB)
    asked = []
    def do_GET(self):
        f = W + self.path; Web.asked.append(self.path)
        if not os.path.exists(f): self.send_error(404); return
        b = open(f, "rb").read(); n = len(b)
        self.send_response(200); self.send_header("Content-Length", str(n)); self.end_headers()
        if "broken" in f: n //= 2
        try:
            for i in range(0, n, 1 << 18):
                self.wfile.write(b[i:min(n, i + (1 << 18))])
                if "slow" in f: time.sleep(0.5)
        except OSError: pass
        self.close_connection = True
    def log_message(self, *a): pass
web = port + 5
srv = http.server.ThreadingHTTPServer(("127.0.0.1", web), Web); threading.Thread(target=srv.serve_forever, daemon=True).start()

# (17 MB only where that is the point: under KVM an ata disk takes 1.2 MB a second, each word written an exit to the host)
big = [("./data/noise", noise), ("./data/small", b"small\n")]
little = [("./data/noise", noise[:2 * MB]), ("./data/small", b"small\n")]
sha = lambda b: hashlib.blake2b(b).hexdigest()
def flip(z): b = bytearray(z); b[len(b) // 2] ^= 4; return bytes(b)
long = "share/big/" + "a-long-name/" * 9 + "end"
add("big", "1.0", big)
add("bigsrc", "1.0", [("lib/noise", noise), ("lib/libbig.so.1.0", b"library\n"), ("lib/libbig.so.1", (tarfile.SYMTYPE, "libbig.so.1.0")), ("lib/hard", (tarfile.LNKTYPE, "lib/libbig.so.1.0")), (long, b"long\n")], pkgsrc=True)
add("leaf", "1.0", [("./a", b"x")]); add("tree", "1.0", [("./a", b"x")], needs=["leaf"])
add("slow", "1.0", big)
add("broken", "1.0", little)
add("other", "1.0", [("./a", b"x")], hash="0" * 64)
add("wide", "1.0", [("./a", b"x")] + [("./zeros%d" % i, bytes(60 * MB)) for i in range(4)])     # (small to fetch, no room to unpack)
add("unlisted", "1.0", [("lib/first", b"1\n"), ("lib/second", b"2\n")], pkgsrc=True, listed=["lib/first"])       # (stops midway)
add("many", "1.0", [("lib/many0", noise[:4 * MB])] + [("lib/many%d" % i, (tarfile.LNKTYPE, "lib/many0")) for i in range(1, 9)], pkgsrc=True)   # (on FAT nine copies: no room)
add("bent", "1.0", little, spoil=flip)
add("cut", "1.0", [("lib/cut%d" % i, noise[:MB]) for i in range(3)], spoil=lambda z: gzip.compress(gzip.decompress(z)[:5 * MB // 2], 1, mtime=0), pkgsrc=True)
add("huge", "1.0", [("./a", b"x")], size=900 * MB)
# (what the index says they take, in MB, and their links as copies: mynos-k760)
add("wing", "1.0", [("./a", b"x")], room=(40, 0)); add("tail", "1.0", [("./a", b"x")], room=(30, 0)); add("plane", "1.0", [("./a", b"x")], needs=["wing", "tail"], room=(1, 0))
add("pages", "1.0", [("./a", b"x")], room=(1, 70)); add("oar", "1.0", [("./a", b"x")], room=(1, 0)); add("boat", "1.0", [("./a", b"x")], needs=["oar"], room=(2, 0))
if os.environ.get("MEMORY"): add("fit", "1.0", [("./noise", noise[:12 * MB]), ("./zeros", bytes(3 * MB))])
index()

# the disk: 64 MB, what tests/users has on it
r = D + "/root"
for d in ("etc", "home/user", "var/log", "local/bin", "local/pkg"): os.makedirs(r + "/" + d, exist_ok=True)
open(r + "/home/user/url", "w").write("MYNOS_PKG_URL=http://10.0.2.2:%d/\nexport MYNOS_PKG_URL\n" % web)
open(r + "/home/user/mem.sh", "w").write("ocamlrun ${2:-/bin/pkg.byte} install $1 > /dev/null & P=$!\nwhile [ -d /proc/$P ]; do cat /proc/$P/status; sleep 0.1; done\n")
if os.environ.get("OLD"): shutil.copy(os.environ["OLD"], r + "/home/user/old.byte")
# (module Gzip, string to string: the same decompressor)
text = open("doc/STATUS.md", "rb").read()[:200000]; z = gzip.compress(text, 6, mtime=0)
open(r + "/home/user/t.gz", "wb").write(z); open(r + "/home/user/bad.gz", "wb").write(flip(z))
shutil.copy("tests/pkgnative/gz.byte", r + "/home/user/gz.byte")
img = D + "/disk.img"
if os.path.exists(img): os.remove(img)
if ext2: run("tools/ext2-disk.py", "make", img, "64", r, check=True)
else:
    run("mkfs.fat", "-C", "-F", "16", "-n", "MYNOS", img, str(64 * 1024), check=True)
    run("mcopy", "-s", "-i", img, *[r + "/" + d for d in os.listdir(r)], "::", check=True)
def contents(path):
    """a file of the disk, from here"""
    if ext2: run("debugfs", "-R", "dump /%s %s/got" % (path, D), img)
    else: run("mcopy", "-n", "-o", "-i", img, "::/" + path, D + "/got")
    return open(D + "/got", "rb").read() if os.path.exists(D + "/got") else b""

m = Machine(img, 1, mem=512 if os.environ.get("MEMORY") else 256)      # (the pkg before took more than 256 MB for 12)
say("started", m.up, m.said())
m.type(". /home/user/url")
if os.environ.get("MEMORY"):
    for p in os.environ["MEMORY"].split(","):
        for which in ["/bin/pkg.byte"] + ["/home/user/old.byte"] * bool(os.environ.get("OLD")):
            t0 = time.time(); t = m.type("sh /home/user/mem.sh %s %s; pkg list -i; pkg remove %s" % (p, which, p), 200)
            rss = [int(k) for k in re.findall(r"^VmRSS:\s+(\d+)", t, re.M)]
            print("pkgbig: %s: %s install %s: %d KB at most, %d looks, %.0f s; %s" % (kind, which, p, max(rss or [0]), len(rss), time.time() - t0, "installed" if re.search("^%s +1.0 " % p, t, re.M) else "NOT installed"), flush=True)
    m.end(); sys.exit()
left = "ls /usr/local/pkg/.part; ls /usr/local/pkg"
def refused(name, why, s=200):
    t = m.type("pkg install %s; echo status-$?; %s" % (name, left), s)
    say("%s: %s" % (name, why), re.search(why, t) and "status-1" in t and ".archive" not in t and not re.search(r"^%s/?$" % name, t.split("status-")[-1], re.M), t)
    return t
t = m.type("ocamlrun /home/user/gz.byte", 60)
say("module Gzip as it was", "gzip-" + hashlib.md5(text).hexdigest() in t and "bad-refused" in t, t)
t = m.type("pkg install big; echo status-$?; " + left, 200)
say("big: over 16 MB, both the archive and a file in it", "pkg: big 1.0 installed" in t and "status-0" in t and ".archive" not in t, t)
t = m.type("pkg install bigsrc; echo status-$?; ls /usr/local/lib; cat /usr/local/%s /usr/local/lib/libbig.so.1 /usr/local/lib/hard" % long, 200)
say("bigsrc: the same of pkgsrc's, its links", t.count("library\n") == 2 and "pkg: bigsrc 1.0 installed" in t and "status-0" in t and "libbig.so.1.0" in t and "libbig.so.1\n" in t.replace("@", "") + "\n" and re.search("^long", t, re.M), t)
t = m.type("pkg install tree; pkg remove tree; pkg list -i", 60)
say("tree: an index that does not say the room: nothing said of it", re.search(r"^pkg: tree and 1 more: \d+ KB to download, the disk has \d+ MB free$", t, re.M), t)
say("what a removed package had brought goes too (.part is no package)", "leaf 1.0 installed" in t and "leaf removed" in t and not re.search("^leaf +1", t, re.M), t)
refused("other", "hash is not the index's")
refused("broken", "the connection ended after")
refused("huge", "huge: no room for it: at least .*Nothing was installed")
Web.asked.clear(); t = refused("plane", r"plane: no room for it and the 2 packages it needs: about 71 MB, the disk has \d+ MB free. Nothing was installed")
say("plane: refused before anything was fetched, or put there", not [a for a in Web.asked if a.endswith(".gz")] and "wing" not in t.split("status-")[-1], str(Web.asked) + t)
t = m.type("pkg install boat; pkg remove boat", 60)
say("boat: what it takes with what it needs, said before", re.search(r"^pkg: boat and 1 more: \d+ KB to download, about 3 MB on the disk, which has \d+ MB free\n(.*\n)*pkg: boat 1.0: downloading", t, re.M) and "boat 1.0 installed" in t, t)
if ext2: t = m.type("pkg install pages; pkg remove pages", 60); say("pages: links are links, there is room", "pages 1.0 installed" in t, t)
else: refused("pages", "pages: no room for it: about 71 MB")
refused("wide", "no room for it")
refused("bent", "CRC-32|a code|a distance|a stored|not its complement")
refused("cut", "cut short"); t = m.type("ls /usr/local/lib"); say("cut: the files it had put are gone", "cut0" not in t, t)
t = refused("unlisted", "is not in its .CONTENTS: not installed"); t = m.type("ls /usr/local/lib")
say("unlisted: the file it had put is gone", "first" not in t, t)
if ext2:
    t = m.type("pkg install many; echo status-$?; ls /usr/local/lib; pkg remove many", 200); say("many: nine names of a file", "status-0" in t and "many8" in t, t)
else:
    refused("many", "not installed", 200); t = m.type("ls /usr/local/lib; pkg list -i")
    say("many: the disk full midway: what it had put is gone, big still there", not re.search(r"^many\d", t, re.M) and re.search(r"^big +1\.0 ", t, re.M), t)

t = m.type("pkg remove bigsrc; ls /usr/local/lib /usr/local/share", 60)
say("bigsrc removed, its files too", "bigsrc removed" in t and "libbig" not in t, t)

# a newer version, damaged or cut short: the one there stays
def newer(version, why, spoil):
    add("big", version, little, spoil=spoil); index()
    t = m.type("pkg update; pkg install big; echo status-$?; pkg list -i; " + left, 200)
    say("big %s, %s: refused, 1.0 stays" % (version, why), re.search(why, t) and "status-1" in t and re.search(r"^big +1\.0 ", t, re.M) and ".archive" not in t, t)
newer("1.1", "CRC-32|a code|a distance|a stored|not its complement", flip)
newer("1.2", "ends too soon", lambda z: z[:len(z) * 3 // 4])
newer("1.3", "cut short", lambda z: gzip.compress(gzip.decompress(z)[:3 * MB // 2], 1, mtime=0))
newer("1.4", "outside its directory", lambda z: gzip.compress(tar([("./package.json", b"{}"), ("../../../etc/evil", b"x")]), 1, mtime=0))

# Ctrl-C while it comes; then a pkg killed
n = len(m.said()); m.keys("pkg install slow; echo status-$?\\n"); m.wait(r"slow 1\.0: downloading", 20); time.sleep(4 * slow)
m.keys("{ctrl-c}"); time.sleep(3 * slow); t = m.type(left + "; ls /usr/local/pkg/slow")
say("Ctrl-C while it comes: nothing left", ".archive" not in t and "slow/" not in t, m.said()[n:])
m.keys("pkg install slow &\\n"); time.sleep(6 * slow); t = m.type("kill -9 $!; sleep 1; ls /usr/local/pkg/.part")
say("a pkg killed leaves its archive (or this checks nothing)", ".archive" in t, t)
t = refused("other", "hash is not the index's")
say("the next pkg takes it away", ".archive" not in t, t)
# (the power cut: a new start, pkg boot)
m.keys("pkg install slow &\\n"); time.sleep(6 * slow); t = m.type("ls /usr/local/pkg/.part; sync", 30); was = ".archive" in t
time.sleep(5 * slow); m.end()
m = Machine(img, 2, mem=256); time.sleep(5 * slow); t = m.type(left)
say("the power cut while it came: gone at the next start", was and ".archive" not in t and "lock" in t, t)
t = m.type("pkg list -i; ls -l /usr/local/pkg/big/data")
say("big is as it was", re.search(r"^big +1\.0 ", t, re.M) and "17408K" in t, t)
m.type("sync"); time.sleep(4 * slow); m.end()
got = contents("local/pkg/big/data/noise"); say("its file of 17 MB, byte by byte", sha(got) == sha(noise), "%d bytes" % len(got))
print("pkgbig: %s: done, %d failed" % (kind, machine.failed), flush=True)
if not os.environ.get("KEEPDIR"): shutil.rmtree(D)
