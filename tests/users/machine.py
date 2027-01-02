"""machine.py: a MyNOS in QEMU with nettools' sshd on, for the tests of the users
(two.py, doors.py; mynos-t6ra): its disk, its keyboard, ssh from here as
anybody; Machine's qemu: more of QEMU's arguments (devices). EXT2=1: the disk
an ext2 one. USERS_PORT: the host's port for ssh; it and the nine after it are
this test's (a second machine's ssh, a page served, an ssh -L).
KEEPDIR: the files kept there."""
from pathlib import Path
import glob, os, re, shutil, signal, subprocess, sys, tarfile, tempfile, time
os.umask(0o022)     # (the disks' files have the modes this gives them: a host's 002 made them 664, mynos-3kc0)
here = os.path.dirname(os.path.abspath(__file__)); root = os.path.dirname(os.path.dirname(here)); os.chdir(root)
os.environ["PATH"] += ":/usr/sbin:/sbin"
D = os.environ.get("KEEPDIR") or tempfile.mkdtemp(); os.makedirs(D, exist_ok=True)
slow = 3 if os.environ.get("ARCH") == "aarch64" else 1
ext2 = bool(os.environ.get("EXT2")); port = int(os.environ.get("USERS_PORT", "47260"))
kind = "ext2" if ext2 else "FAT"; disk_service = "ext2" if ext2 else "fatfs"
failed = 0

def run(*a, **k): return subprocess.run(a, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **k)
def say(what, ok, more=""):
    global failed
    failed += not ok
    print("users: %s: %s: %s" % (kind, what, "ok" if ok else "FAIL " + more[-900:]), flush=True)

def disk(more={}, folders=(), name="disk.img"):
    """more: files of its own (text, or a file to copy: Path), by their path on the disk; folders for them"""
    r = D + "/root"; shutil.rmtree(r, ignore_errors=True)
    for d in ("etc/secrets/ssh", "home/user", "var/log", "local/bin", "local/pkg/services", "local/pkg/nettools"): os.makedirs(r + "/" + d)
    open(r + "/home/user/mine.txt", "w").write("cesare's own\n")
    open(r + "/etc/secrets/probe.key", "w").write("s3cret-system\n")
    # (an account of before the users: who had one still enters, as the first)
    open(r + "/etc/secrets/ssh/passwd", "w").write("old 0ldpass\n")
    open(r + "/etc/services", "w").write("on sshd\n")
    open(r + "/local/pkg/services/nettools.rc", "w").write("manual -n sshd /usr/local/pkg/nettools/nettools.byte sshd -v\n")
    with tarfile.open(sorted(glob.glob("tmp/packages/packages/nettools-*.tar"))[-1]) as t:
        for m in t.getmembers():
            if os.path.basename(m.name) == "nettools.byte":
                open(r + "/local/pkg/nettools/nettools.byte", "wb").write(t.extractfile(m).read())
    shutil.copy(r + "/local/pkg/nettools/nettools.byte", r + "/local/bin/nettools.byte")
    shutil.copy("tests/mounts/fsdirect.byte", r + "/local/bin/fsdirect.byte")
    for f in glob.glob("tests/users/*.byte"): shutil.copy(f, r + "/local/bin/" + os.path.basename(f))
    for f in folders: os.makedirs(r + "/" + f, exist_ok=True)
    for f, text in more.items():
        if isinstance(text, Path): shutil.copy(text, r + "/" + f)
        else: open(r + "/" + f, "w").write(text)
    img = D + "/" + name
    if os.path.exists(img): os.remove(img)
    if ext2: run("tools/ext2-disk.py", "make", img, "64", r, check=True)
    else:
        run("mkfs.fat", "-C", "-F", "16", img, "49152", check=True)
        run("mcopy", "-s", "-i", img, *[r + "/" + d for d in os.listdir(r)], "::", check=True)
    return img

class Machine:
    def __init__(self, img, n, prompt=r"mynos:/", mem=512, settle=slow, qemu=(), **more):
        self.log, self.mon, self.typed = D + "/log%d" % n, D + "/mon%d" % n, 100
        open(self.log, "w").close()
        lib = subprocess.check_output(["tools/ocamlrun-path.sh"], text=True).strip()
        self.q = subprocess.Popen(["tools/run-qemu.sh", lib, "services/registry/registry", "services/fs/memrofs/memrofsd", "system/ramdisk.dsk",
            "--", "-machine", "vmport=off", "-display", "none", "-serial", "null", "-serial", "file:" + self.log, "-monitor", "unix:%s,server,nowait" % self.mon, *qemu],
            env={**os.environ, "POINTER": "mouse", "DISK": img, "MEM": str(mem), "SOUND": "none", "NET": "1", "NETDEV": "user,id=n0,hostfwd=tcp:127.0.0.1:%d-:22" % port, **more},
            stdout=open(D + "/qemu%d" % n, "w"), stderr=subprocess.STDOUT, start_new_session=True)
        self.up = self.wait(prompt, 60)
        time.sleep(settle)
    def said(self): return re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]", "", open(self.log, errors="replace").read().replace("\r", ""))
    def wait(self, what, s):
        end = time.time() + s * slow
        while time.time() < end:
            if re.search(what, self.said(), re.M): return True
            time.sleep(0.2)
        return False
    def keys(self, text): run("tools/type-keys.py", self.mon, text)
    def type(self, line, s=20):
        self.typed += 1; n = self.typed; was = len(self.said())
        self.keys(line + "; echo done-$((%d + 1))\\n" % (n - 1))
        self.wait(r"^done-%d$" % n, s)
        return self.said()[was:]
    def end(self):
        try: os.killpg(self.q.pid, signal.SIGKILL)
        except ProcessLookupError: pass
        self.q.wait()

ask = D + "/ask"; open(ask, "w").write("#!/bin/sh\necho \"$PW\"\n"); os.chmod(ask, 0o755)
OPTS = ["-F", "/dev/null", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR",
        "-o", "ConnectTimeout=20", "-o", "NumberOfPasswordPrompts=1", "-o", "PubkeyAuthentication=no"]
def env(pw): return dict(os.environ, PW=pw, SSH_ASKPASS=ask, SSH_ASKPASS_REQUIRE="force", DISPLAY=":0")
def ssh(user, pw, command, s=40, **k):
    try:
        r = run("ssh", *OPTS, "-p", str(port), user + "@127.0.0.1", command, env=env(pw), stdin=k.pop("stdin", subprocess.DEVNULL), timeout=s * slow, start_new_session=True, **k)
        return r.returncode, r.stdout.decode("utf-8", "replace").replace("\r", "")
    except subprocess.TimeoutExpired as e: return -1, "(no end) " + (e.stdout or b"").decode("utf-8", "replace")


def twice(m, command, first, second, pw):
    """a command that asks for a new password, typed at the console"""
    a, b = (len(re.findall(w, m.said())) for w in (first, second))
    m.keys(command + "\\n"); m.wait(r"(%s[\s\S]*){%d}" % (first, a + 1), 20); time.sleep(0.5 * slow)
    m.keys(pw + "\\n"); m.wait(r"(%s[\s\S]*){%d}" % (second, b + 1), 20); time.sleep(0.5 * slow); m.keys(pw + "\\n")

def answers(user, pw):
    for i in range(20):
        c, t = ssh(user, pw, "echo in-$((40 + 2))")
        if "in-42" in t: return True, t
        time.sleep(2)
    return False, t

def shot(m, name):
    """the screen: width, height, its pixels, 3 bytes each"""
    f = "%s/%s.ppm" % (D, name)
    run("socat", "-", "UNIX-CONNECT:" + m.mon, input=("screendump %s\n" % f).encode()); time.sleep(1)
    b = open(f, "rb").read(); w, h = map(int, b.split(b"\n", 2)[1].split()); return w, h, b.split(b"\n", 3)[3]
def at(a, x, y): i = (y * a[0] + x) * 3; return a[2][i:i + 3].hex()
def differ(a, b): return sum(1 for i in range(a[0] * 3 * 24, min(len(a[2]), len(b[2])), 3 * 53) if a[2][i:i + 3] != b[2][i:i + 3])
GATE = "14283c"
def at_gate(a): return at(a, 5, 700) == GATE and at(a, 1000, 40) == GATE

def finish(m):
    m.end()
    print("users: %s: %s: done, %d failed" % (kind, os.path.basename(sys.argv[0])[:-3], failed), flush=True)
    if not os.environ.get("KEEPDIR"): shutil.rmtree(D)
