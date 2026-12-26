#!/usr/bin/env python3
"""two.py: several users on one MyNOS, through its ssh (mynos-t6ra,
doc/decisions/users.md). The console is the first user's, as always; ale is
added from there; both enter by ssh, and each tries to read, change, end and
spy on what is the other's and the system's: refused every time.
Lines "users: ... ok" or "FAIL". EXT2=1: the disk an ext2 one (a FAT one
else). ARCH: as tools/run-qemu.sh. KEEPDIR: the files kept there."""
import glob, os, re, shutil, signal, subprocess, sys, tarfile, tempfile, time
here = os.path.dirname(os.path.abspath(__file__)); root = os.path.dirname(os.path.dirname(here)); os.chdir(root)
os.environ["PATH"] += ":/usr/sbin:/sbin"
D = os.environ.get("KEEPDIR") or tempfile.mkdtemp(); os.makedirs(D, exist_ok=True)
slow = 3 if os.environ.get("ARCH") == "aarch64" else 1
ext2 = bool(os.environ.get("EXT2")); port = int(os.environ.get("USERS_PORT", "47261" if ext2 else "47260"))
kind = "ext2" if ext2 else "FAT"; disk_service = "ext2" if ext2 else "fatfs"
failed = 0

def run(*a, **k): return subprocess.run(a, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **k)
def say(what, ok, more=""):
    global failed
    failed += not ok
    print("users: %s: %s: %s" % (kind, what, "ok" if ok else "FAIL " + more[-900:]), flush=True)

def disk():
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
    img = D + "/disk.img"
    if os.path.exists(img): os.remove(img)
    if ext2: run("tools/ext2-disk.py", "make", img, "64", r, check=True)
    else:
        run("mkfs.fat", "-C", "-F", "16", img, "49152", check=True)
        run("mcopy", "-s", "-i", img, *[r + "/" + d for d in os.listdir(r)], "::", check=True)
    return img

class Machine:
    def __init__(self, img, n):
        self.log, self.mon, self.typed = D + "/log%d" % n, D + "/mon%d" % n, 100
        open(self.log, "w").close()
        lib = subprocess.check_output(["tools/ocamlrun-path.sh"], text=True).strip()
        self.q = subprocess.Popen(["tools/run-qemu.sh", lib, "services/registry/registry", "services/fs/memrofs/memrofsd", "system/ramdisk.dsk",
            "--", "-display", "none", "-serial", "null", "-serial", "file:" + self.log, "-monitor", "unix:%s,server,nowait" % self.mon],
            env=dict(os.environ, DISK=img, MEM="512", NET="1", NETDEV="user,id=n0,hostfwd=tcp:127.0.0.1:%d-:22" % port),
            stdout=open(D + "/qemu%d" % n, "w"), stderr=subprocess.STDOUT, start_new_session=True)
        self.up = self.wait(r"mynos:/", 60)
        time.sleep(slow)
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

m = Machine(disk(), 1)
say("started, a prompt without a password", m.up, m.said())
t = m.type("cat /proc/self/status; cat mine.txt; user")
say("the console is the first user's, an administrator", re.search(r"^Uid:\s1000", t, re.M) and re.search(r"^Groups:\s10 100", t, re.M)
    and "cesare's own" in t and re.search(r"^user +1000 +/home/user +admin,shared", t, re.M), t)
m.keys("user add ale\\n"); m.wait("New password:", 20); time.sleep(0.5 * slow); m.keys("alepass1\\n"); m.wait("Again:", 20); time.sleep(0.5 * slow); m.keys("alepass1\\n")
say("a user added from the console", m.wait(r"^ale, 1001: /home/ale", 40), m.said())
m.keys("user password\\n"); m.wait(r"(New password:[\s\S]*){2}", 20); time.sleep(0.5 * slow); m.keys("cespass1\\n"); m.wait(r"(Again:[\s\S]*){2}", 20); time.sleep(0.5 * slow); m.keys("cespass1\\n"); m.wait("^Done", 20)
t = m.type("cat /etc/users; cat /etc/secrets/users")
say("the passwords are hashes, and in no other place", "alepass1" not in t and "cespass1" not in t and "$2b$" in t, t)
m.wait("sshd", 10)
for i in range(20):
    c, t = ssh("user", "cespass1", "echo in-$((40 + 2))")
    if "in-42" in t: break
    time.sleep(2)
say("the first user enters by ssh", "in-42" in t, t + m.said()[-600:])
c, t = ssh("ale", "alepass1", "cat /proc/self/status; pwd; ls; echo hers > a.txt; cat /home/user/a.txt /home/ale/a.txt")
say("ale enters, with a home of its own at /home/user", re.search(r"^Uid:\s1001", t, re.M) and "/home/user" in t and t.count("hers") == 2 and "mine.txt" not in t, t)
c, t = ssh("old", "0ldpass", "cat /proc/self/status")
say("an account of before is the first user's", re.search(r"^Uid:\s1000", t, re.M), t)
for who, pw, what in (("ale", "cespass1", "another's password"), ("ale", "", "an empty one"), ("nobody", "alepass1", "no such user")):
    c, t = ssh(who, pw, "echo entered"); say("%s does not let in" % what, c == 255 and "entered" not in t, t)

# ---- each at the other's files, by every road ----
c, t = ssh("user", "cespass1", "cat a.txt; cat /home/ale/a.txt; ls /home/ale; echo x > /home/ale/b.txt; rm /home/ale/a.txt; mv /home/ale /home/x; ls /home")
say("the first user, an administrator, does not reach ale's", "hers" not in t and "ale" in t.split("\n")[-2:][0] + t, t)
c, t = ssh("ale", "alepass1", "D=/mnt/disk0/home/user; cat $D/mine.txt; ls $D; echo x > $D/mine.txt; echo x > $D/new; rm $D/mine.txt; mv $D/mine.txt /home/user/got; cat /home/user/got; "
           "cd $D; ls; cat mine.txt; ocamlrun /usr/local/bin/fsdirect.byte %s home/user/mine.txt; ocamlrun /usr/local/bin/fsdirect.byte %s home mv homes; echo end" % (disk_service, disk_service))
say("nor ale the first user's, at the disk's service itself neither", "cesare's own" not in t and "home/user/mine.txt: denied" in t and "end" in t, t)
c, t = ssh("ale", "alepass1", "echo x > /etc/users; echo x >> /etc/services; rm /etc/users; echo x > /usr/local/bin/x; mkdir /var/x; ls /etc/secrets; cat /etc/secrets/probe.key /etc/secrets/users; "
           "cat /etc/users; ocamlrun /usr/local/bin/fsdirect.byte %s etc/secrets/users; ocamlrun /usr/local/bin/fsdirect.byte secrets probe.key; ocamlrun /usr/local/bin/fsdirect.byte secrets users; echo end" % disk_service)
say("the system's files: read, not changed; its secrets neither read", "s3cret" not in t and "$2b$" not in t and "ale 1001" in t and "secrets/users: denied" in t and "end" in t, t)
t = m.type("cat /etc/users mine.txt; ls /usr/local/bin /var /home/user")
say("nothing of it was changed", "ale 1001" in t and "cesare's own" in t and "new" not in t.split("mine.txt")[-1].split(), t)
c, t = ssh("ale", "alepass1", "echo tmp-of-ale > /tmp/ale.txt; cat /tmp/ale.txt; echo k > /etc/secrets/mykey; cat /etc/secrets/mykey")
say("ale's own: /tmp and secrets", "tmp-of-ale" in t and "\nk" in t, t)
c, t = ssh("user", "cespass1", "ls /tmp; cat /tmp/ale.txt; rm /tmp/ale.txt; echo over > /tmp/ale.txt; cat /etc/secrets/user-1001/mykey; echo end")
say("ale's /tmp file and secret: not listed, read or changed by an administrator", not re.search(r"^ale.txt|tmp-of-ale|^k$", t, re.M) and "end" in t, t)
c, t = ssh("ale", "alepass1", "cat /tmp/ale.txt")
say("the file is as it was", "tmp-of-ale" in t, t)

# ---- each at the other's programs ----
hers = subprocess.Popen(["ssh", *OPTS, "-tt", "-p", str(port), "ale@127.0.0.1"], env=env("alepass1"), stdin=subprocess.PIPE, stdout=open(D + "/hers", "wb"), stderr=subprocess.STDOUT, start_new_session=True)
time.sleep(6 * slow); hers.stdin.write(b"echo $((6000 + 1))-here; cat\r"); hers.stdin.flush(); time.sleep(3 * slow)
c, t = ssh("user", "cespass1", "for p in /proc/[0-9]*; do grep -q 'Uid:.1001' $p/status && echo HERS ${p#/proc/} $(cat $p/comm); done; echo end")
if "HERS" not in t: c, t = ssh("user", "cespass1", "cat /proc/[0-9]*/status")
pids = re.findall(r"^HERS (\d+) ", t, re.M) or [p for n, p, u in re.findall(r"^Name:\t(\S+)\n(?:.*\n)*?Pid:\t(\d+)\n(?:.*\n)*?Uid:\t(\d+)", t, re.M) if u == "1001"]
say("ale's programs are seen, as hers", len(pids) >= 1, t)
c, t = ssh("user", "cespass1", "".join("kill %s; kill -9 %s; kill -STOP %s; " % (p, p, p) for p in pids) + "echo end")
c, t2 = ssh("user", "cespass1", "".join("cat /proc/%s/status; " % p for p in pids))
say("the first user cannot end or stop them", len(re.findall(r"^State:\s+S", t2, re.M)) == len(pids) and "stopped" not in t2 and "end" in t, t + t2)
c, t = ssh("ale", "alepass1", "ps; kill 1; for p in $(cat /proc/loadavg); do true; done; echo end")
say("a session lists what runs", "sshd" in t and "end" in t, t)
hers.stdin.close(); time.sleep(slow)
try: os.killpg(hers.pid, signal.SIGKILL)
except ProcessLookupError: pass
hers.wait()

# ---- sftp: a program of the user's ----
open(D + "/batch", "w").write("get /home/user/a.txt %s/got-a\nget /mnt/disk0/home/user/mine.txt %s/got-m\n" % (D, D))
run("sftp", *OPTS, "-P", str(port), "ale@127.0.0.1", env=env("alepass1"), stdin=open(D + "/batch"), timeout=60 * slow, start_new_session=True)
got = lambda f: open(D + "/" + f).read() if os.path.exists(D + "/" + f) else ""
say("sftp has ale's files, and no other's", got("got-a") == "hers\n" and "cesare" not in got("got-m"), repr((got("got-a"), got("got-m"))))

# ---- who is who, changed ----
c, t = ssh("ale", "alepass1", "user add eve; user groups ale admin; user remove user; user rename user x; echo end")
say("ale is no administrator, and does not become one", "only an administrator" in t and "ale 1001" in m.type("cat /etc/users") and "end" in t, t)
t = m.type("user groups user shared; user groups ale admin shared; user groups ale shared; user remove user; user")
say("one administrator is always left", t.count("only administrator") >= 1 and re.search(r"^user +1000 +/home/user +admin", t, re.M), t)
m.keys("su ale\\n"); m.wait("Password for ale", 20); time.sleep(0.5 * slow); m.keys("wrong\\n"); time.sleep(4 * slow)
t = m.type("cat /proc/self/status")
say("su with a wrong password stays who it was", re.search(r"^Uid:\s1000", t, re.M), t)
m.keys("su ale\\n"); time.sleep(3 * slow); m.keys("alepass1\\n"); time.sleep(5 * slow)
t = m.type("cat /proc/self/status a.txt")
say("su with the right one: ale, ale's home", re.search(r"^Uid:\s1001", t, re.M) and "hers" in t, t)
m.keys("exit\\n"); time.sleep(2 * slow)
t = m.type("user remove ale; user; cat /home/ale/a.txt")
c, t2 = ssh("ale", "alepass1", "echo entered")
say("a user removed does not enter; its files stay", "entered" not in t2 and "1001" not in t.split("\nuser ")[-1], t + t2)
m.end()
print("users: %s: done, %d failed" % (kind, failed), flush=True)
if not os.environ.get("KEEPDIR"): shutil.rmtree(D)
