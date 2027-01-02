#!/usr/bin/env python3
"""shaky.py ext2|fat16|fat32 AT|bad COUNT [SEED]: random operations on a disk that
refuses COUNT of its writes from the AT-th on (QEMU's blkdebug), 0: all of
them, for ever; bad: one sector, among the free ones, that is never written
(mynos-tvzi, mynos-mii0). The program must be told, and what is on the disk
at the end be what MyNOS says is there: e2fsck or fsck.fat finds nothing, each
file its bytes. For ever: what is on the disk is what a cut leaves (ext2:
ext2fs's own check puts it right; FAT: nothing in two files).
Lines "ext2: shaky: ... ok" or "FAIL". ARCH: as tools/run-qemu.sh."""
import hashlib, os, re, shutil, signal, subprocess, sys, tempfile, time
import fatcuts
here = os.path.dirname(os.path.abspath(__file__)); root = os.path.dirname(os.path.dirname(here))
os.environ["PATH"] += ":/usr/sbin:/sbin"
kind, bad, at, count = sys.argv[1], sys.argv[2] == "bad", int(sys.argv[2].replace("bad", "1")), int(sys.argv[3]); seed = sys.argv[4] if len(sys.argv) > 4 else "1"
D = os.environ.get("KEEPDIR") or tempfile.mkdtemp(); os.makedirs(D, exist_ok=True)
what = "shaky: %s, a sector never written:" % kind if bad else "shaky: %s, %s writes refused from the %d-th:" % (kind, count or "all", at)

def run(*a, **k): return subprocess.run(a, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **k)
def out(*a): r = run(*a); return r.returncode, r.stdout.decode("utf-8", "replace")
def say(ok, more=""): print("ext2: %s %s" % (what, "ok" if ok else "FAIL " + more), flush=True)

img = D + "/disk.img"
if kind == "ext2": run("mke2fs", "-q", "-F", "-t", "ext2", "-b", "1024", img, "40M")
else: run("mkfs.fat", "-C", "-F", kind[3:], "-n", "TRY", img, "40000" if kind == "fat16" else "66000")
last = at + (count or 1)
if bad:                                     # (a free one that a file's data soon take)
    b = open(img, "rb").read(512)
    if kind == "ext2": sector = 2 * (int(re.search(r"^  Free blocks: (\d+)-", out("dumpe2fs", img)[1], re.M)[1]) + 60)
    else:
        n = lambda i, k: int.from_bytes(b[i:i + k], "little")
        sector = n(14, 2) + b[16] * (n(22, 2) or n(36, 4)) + n(17, 2) // 16 + 60 * b[13]
    open(D + "/rules", "w").write('[inject-error]\nevent = "write_aio"\nerrno = "5"\nonce = "off"\nsector = "%d"\n' % sector)
else: # (QEMU's rules by states, one for each write)
  with open(D + "/rules", "w") as f:
    for s in range(1, last + 1): f.write('[set-state]\nevent = "write_aio"\nstate = "%d"\nnew_state = "%d"\n' % (s, s + 1))
    for s in range(at, last): f.write('[inject-error]\nevent = "write_aio"\nstate = "%d"\nerrno = "5"\nonce = "on"\n' % s)
    if not count: f.write('[inject-error]\nevent = "write_aio"\nstate = "%d"\nerrno = "5"\nonce = "off"\n' % (last + 1))
arm = os.environ.get("ARCH") == "aarch64"
drv, dev = ("vblkd", "vblk0") if arm or os.environ.get("VIRTIO") else ("ata", "ata0")
open(D + "/plan", "w").write("shaky %s %s %s %s %s\n" % ("ext2fs.byte" if kind == "ext2" else "fatfs.byte", seed, os.environ.get("OPS", "300"), drv, dev))
files = {"init.byte": "tests/ext2/ops.byte", "ocamlrun": "tests/ext2/ocamlrun", "vblkd": "tests/ext2/vblkd", "ata.byte": "services/ata/ata.byte",
         "ext2fs.byte": "services/ext2/ext2fs.byte", "fatfs.byte": os.environ.get("FATFS", "services/fatfs/fatfs.byte"),
         "mountd": "services/mount/mountd", "etc/fstab": "tests/ext2/fstab", "tmpfs.byte": "services/tmpfs/tmpfs.byte"}
run(root + "/services/fs/memrofs/tool/createDisk", "plan=" + D + "/plan", *["%s=%s/%s" % (k, root, v) for k, v in files.items()], cwd=D)
log = D + "/log"; open(log, "w").close()
env = dict(os.environ, DISK=img, BLKDEBUG=D + "/rules", MEM="256")
q = subprocess.Popen(["tools/run-qemu.sh", subprocess.check_output(["tools/ocamlrun-path.sh"], cwd=root, text=True).strip(),
                      "services/registry/registry", "services/fs/memrofs/memrofsd", D + "/ramdisk.dsk", "--", "-display", "none",
                      "-serial", "null", "-serial", "file:" + log], env=env, cwd=root, stdout=open(D + "/qemu", "w"), stderr=subprocess.STDOUT, start_new_session=True)
end = time.time() + float(os.environ.get("LIMIT", "240"))
while time.time() < end and q.poll() is None:
    time.sleep(0.3)
    L = open(log, errors="replace").read()
    if re.search(r"^ops: ended|PANIC|^process 1 ", L, re.M): break
# (its whole group: run-qemu.sh, where it waits for QEMU, does not end before it)
try: os.killpg(q.pid, signal.SIGTERM)
except ProcessLookupError: pass
try: q.wait(10)
except subprocess.TimeoutExpired: os.killpg(q.pid, signal.SIGKILL); q.wait()
L = open(log, errors="replace").read().replace("\r", "")
wrong = re.findall(r"^ops: FAIL.*$", L, re.M)
if not re.search(r"^ops: ended", L, re.M): wrong.append("the boot did not come to its end")
# (the program is not always told: a write that was taken in part goes on, and
# the rest finds other clusters)
if drv == "ata" and not re.search(r"^ata: write: error", L, re.M): wrong.append("no write was refused")
if "fatfs: CHECK" in L: wrong.append("a directory that fatfs keeps is not the disk's")          # (FATFS_CHECK, ops.ml)
if "ext2fs: CHECK" in L: wrong.append("an index that ext2fs keeps is not its directory")                    # (EXT2FS_CHECK, ops.ml)
model = {m[1]: ("D",) for m in re.finditer(r"^model: D (.*)$", L, re.M)}
model.update({m[1]: ("L", m[2]) for m in re.finditer(r"^model: L (.*) (\S+)$", L, re.M)})
model.update({m[1]: ("F", int(m[2]), m[3]) for m in re.finditer(r"^model: F (.*) (\d+) ([0-9a-f]{32})$", L, re.M)})
if kind == "ext2":
    if not count:
        code, text = out(here + "/checkimg", img)
        if ": repaired: " not in text: wrong.append("our check: " + text[:300])
        code, text = out("e2fsck", "-fn", img)
    else:                                   # (blocks the disk refused stay marked, nobody's)
        code, text = out("e2fsck", "-fn", img)
        rest = [l for l in text.split("\n") if re.search(r"differences|wrong|Inode|Entry|illegal|Unattached", l) and not re.match(r"(Block bitmap differences: +-|Free blocks count wrong)", l)]
        if not rest: code = 0
    if code: wrong.append("e2fsck: " + text[:900])
else:
    code, text = out("fsck.fat", "-n", img)
    if count:
        if code: wrong.append("fsck.fat: " + text[:900])
    else: wrong += fatcuts.Volume(open(img, "rb").read()).walk()[1][:4]    # (a file being moved has two names, marked: mynos-4qc2)
if count:
    there = {}; T = D + "/out"; os.makedirs(T)
    if kind == "ext2": run("debugfs", "-R", "rdump / " + T, img)
    else: run("mcopy", "-s", "-n", "-i", img, "::*", T)
    for d, dirs, names in os.walk(T):
        for x in dirs + names:
            p = os.path.join(d, x); r = os.path.relpath(p, T)
            if os.path.islink(p): there[r] = ("L", os.readlink(p))
            elif os.path.isdir(p): there[r] = ("D",)
            else:
                os.chmod(p, 0o600); b = open(p, "rb").read(); there[r] = ("F", len(b), hashlib.md5(b).hexdigest())
    there.pop("lost+found", None)
    differ = [p for p in sorted(set(model) | set(there)) if model.get(p) != there.get(p)]
    if differ: wrong.append("%d of %d differ: %s" % (len(differ), len(model), "; ".join("%s: %s, not %s" % (p[:40], there.get(p), model.get(p)) for p in differ[:3])))
    if len(model) < 10: wrong.append("only %d things" % len(model))
if os.environ.get("SAY"): print("   ", len(re.findall(r"ata: write: error 04$", L, re.M)), "refused by the driver;", "; ".join(re.findall(r"^ops: \d.*$", L, re.M)), "|", "; ".join(re.findall(r"^(?:ext2fs|fatfs)[^\n]*(?:does not take|takes what|not taken|nothing more)[^\n]*$", L, re.M))[:260])
say(not wrong, "\n".join(wrong)[:1500])
if not os.environ.get("KEEPDIR"): shutil.rmtree(D)
