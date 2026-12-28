#!/usr/bin/env python3
"""doc/guides/python.md, run as it is on the page (mynos-r0g0.6): MyNOS in QEMU with Python, ipcd and the
desktop, this machine the PC. The page is read here: a block of it cannot grow old unseen.

Before each ``` block of the page, on a line of its own, what to do with it:
  <!-- run: mynos -->                 a shell's: what follows "$ " is typed at MyNOS's console, the rest must come
  <!-- run: python on mynos -->       ">>> " lines, a session of their own (tests/guides/session.py); "on linux"
  <!-- run: ocaml -->                 "# " lines, in MyNOS's toplevel
  <!-- run: file NAME on mynos -->    a file, there from the start; "on linux"
  <!-- run: trust on linux -->        the pairing, both sides at once with "trust on mynos"
  <!-- run: offer on linux -->        a program that goes on, and what it says once it is accepted too
  <!-- run: mynos, busy.py ended -->  as mynos, that program of the PC's killed before
  <!-- run: window -->                window.py with the desktop on, a click in it; done last
  <!-- not run: WHY -->               the only way for a block not to be run
A line that must come: its numbers may be others, "..." is anything; what comes besides is let be. A command with
no lines after it must not fail. KEEPDIR: the screens too (python-trust.ppm, python-window.ppm); SHOW=1: all that came.
Lines "guide: python.md: ... ok" or "FAIL"; "guide: skipped" without Python's archives.
As tests/pymynos/run.py: in the tree, in the test container; ARCH, KVM, USERS_PORT (it and the next)."""
import os, re, shutil, socket, subprocess, sys, time
here = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [here, os.path.join(here, "../pymynos"), os.path.join(here, "../users")]
import common, machine
from machine import D, Machine, port, root, run, shot, slow
from session import missing
failed = 0
def say(what, ok, more=""):
    global failed
    failed += not ok; print("guide: python.md: %s: %s" % (what, "ok" if ok else "FAIL " + str(more)[-1200:]), flush=True)
    if os.environ.get("SHOW") and more: print("  | " + str(more).replace("\n", "\n  | "), flush=True)

page = open("doc/guides/python.md", encoding="utf-8").read()
blocks = re.findall(r"^<!-- (run|not run): (.*?) -->\n```\w*\n(.*?)^```$", page, re.M | re.S)
fences = len(re.findall(r"^```", page, re.M)) // 2
say("every block says whether it is run (%d, %d not)" % (len(blocks), sum(k == "not run" for k, _, _ in blocks)), len(blocks) == fences, "%d blocks, %d marked" % (fences, len(blocks)))
blocks = [(what, text) for kind, what, text in blocks if kind == "run"]
def commands(text):
    """[(command, the lines that must come)]"""
    out = []
    for l in text.splitlines():
        c = re.match(r"\S+[$#] (.*)$|# (.*)$", l)
        if c: out.append((c[1] or c[2], []))
        elif out: out[-1][1].append(l)
    return [(c, "\n".join(w)) for c, w in out]

got = common.prepare()
if got is None: print("guide: skipped: python313's archives could not be had"); sys.exit(0)
pc = D + "/pc"; os.makedirs(pc + "/config")
env = dict(os.environ, PYTHONPATH=root + "/python", MYNOS_CONFIG=pc + "/config", PYTHONUNBUFFERED="1")
run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "pc", "-f", pc + "/config/id_ed25519", check=True)
import glob, tarfile
with tarfile.open(sorted(glob.glob("tmp/packages/packages/nettools-*.tar"))[-1]) as t:
    nettools = next(t.extractfile(m).read() for m in t.getmembers() if os.path.basename(m.name) == "nettools.byte")
files = {"local/bin/nettools.byte": nettools, "home/user/session.py": open(here + "/session.py").read()}
for c in "ipc", "ipcd", "sshd": files["local/bin/" + c] = "#!/usr/local/bin/nettools.byte\n"
sessions = {}
for i, (what, text) in enumerate(blocks):
    if m := re.match(r"file (\S+) on (\w+)$", what):
        if m[2] == "mynos": files["home/user/" + m[1]] = text
        else: open(pc + "/" + m[1], "w").write(text)
    elif what == "python on mynos": files["home/user/session%d" % i] = text
    elif what == "python on linux": open(pc + "/session%d" % i, "w").write(text)
    elif what == "ocaml": files["home/user/ocaml%d" % i] = "\n".join(c for c, _ in commands(text)) + "\n"
# (part 5's model: the fake one of tests/ipc/fakellm.ml, inside MyNOS, llmd pointed at it)
files["etc/secrets/llm.env"] = ("LLM_DEFAULT=fake\nLLM_FAKE_API=anthropic\nLLM_FAKE_MODEL=fake-claude\nLLM_FAKE_KEY=k\n"
                                "LLM_FAKE_URL=http://127.0.0.1:8090/v1\nLLM_FAKE_PRICE_IN=5\nLLM_FAKE_PRICE_OUT=25\n")
files["local/bin/fakellm.byte"] = open("tests/ipc/fakellm.byte", "rb").read()
img = common.disk(*got, "guide.img", files)
m = Machine(img, 1, mem=1024, KVM=common.kvm, VIRTIO="1", ARCH=common.arch,
            NETDEV="user,id=n0,net=10.9.9.0/24,hostfwd=tcp::%d-:22,hostfwd=udp::%d-:7419" % (port, port + 1))
if not m.up: sys.exit("guide: python.md: FAIL MyNOS did not start: " + m.said()[-400:])
if not common.install_library(m): say("pkg install py313-mynos", False)
m.type("cd /home/user")
m.keys("/usr/local/bin/fakellm.byte 8090 0 &\\n"); m.wait("fakellm: listening", 60)
# (the PC's address as MyNOS sees it: not 127.0.0.1, which is MyNOS itself there)
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.connect(("192.0.2.1", 9)); mine = u.getsockname()[0]; u.close()

def shell(what, text):
    for c, want in commands(text):
        if c.endswith("&"):
            was = len(m.said()); m.keys(c + "\\n"); time.sleep(4 * slow); out = m.said()[was:]
            say(c, missing(want, out) is None and "not found" not in out, out)
        else:
            out = m.type(c.replace("\\", "\\\\"), 60); no = missing(want, out)
            say(c, no is None and (want or not re.search(r"exited with code [1-9]", out)), ("the page says %r\n" % no if no else "") + out)

def sessions_of(i, there):
    if there: out = m.type("python3.13 session.py session%d" % i, 90)
    else: out = run(sys.executable, here + "/session.py", "session%d" % i, cwd=pc, env=env, timeout=120 * slow).stdout.decode()
    lines = [l for l in out.splitlines() if l.startswith("session: ")]
    say("%s: the session %d" % ("MyNOS" if there else "Linux", i), bool(lines) and lines[-1].endswith(": ok"), out)

def until(p, f, what, s):
    end = time.time() + s * slow
    while time.time() < end and p.poll() is None:
        if re.search(what, open(f).read()): return True
        time.sleep(0.2)
    return re.search(what, open(f).read()) is not None

def trust(ours, theirs):
    (c, want), (c2, want2) = commands(ours)[0], commands(theirs)[0]
    f = pc + "/trust.txt"; m.type("clear")
    # (QEMU's network takes no broadcast: the address said; the name is the PC's own on the page)
    p = subprocess.Popen(["sh", "-c", c + " --name pc --host %s --ssh-port %d --port %d" % (mine, port, port + 1)], cwd=pc, env=env, stdin=subprocess.PIPE, stdout=open(f, "w"), stderr=subprocess.STDOUT)
    m.wait("pc .* asks to pair", 40); time.sleep(3 * slow); was = len(m.said()); m.keys(c2 + "\\n")
    until(p, f, r"yes/no", 40); end = time.time() + 20 * slow
    while "yes/no" not in m.said()[was:] and time.time() < end: time.sleep(0.2)
    if os.environ.get("KEEPDIR"): shot(m, "python-trust")
    m.keys("yes\\n"); time.sleep(slow)
    try: p.communicate(b"yes\n", timeout=60 * slow)
    except subprocess.TimeoutExpired: p.kill()
    time.sleep(slow); out, out2 = open(f).read().replace("(yes/no)? ", "(yes/no)? yes\n"), m.said()[was:]
    codes = [re.findall(r"^code: (\d{3} \d{3})", t, re.M) for t in (out, out2)]
    say(c + ", " + c2, p.returncode == 0 and codes[0] and codes[0] == codes[1] and missing(re.sub(r"\(/home/you.*", "(...", want), out) is None and missing(want2, out2) is None, out + "\n----\n" + out2)

programs = []
def offer(text):
    (c, want), = commands(text); f = pc + "/offer.txt"
    p = subprocess.Popen(c.split(), cwd=pc, env=env, stdout=open(f, "w"), stderr=subprocess.STDOUT); programs.append(p)
    until(p, f, "ipc import", 40); time.sleep(slow); t = open(f).read()
    say(c, missing(want, t) is None and p.poll() is None, t)

def window(text):
    """the window, and a click in it"""
    (c, _), = commands(text); f = pc + "/window.txt"
    m.keys("gui\\n"); time.sleep(12 * slow); before = shot(m, "python-desktop")
    p = subprocess.Popen(c.split(), cwd=pc, env=env, stdout=open(f, "w"), stderr=subprocess.STDOUT); programs.append(p); time.sleep(8 * slow)
    s = shot(m, "python-window"); w, h, px = s
    def suns(s):
        at = [i // 3 for i in range(0, len(s[2]) - 2, 3) if s[2][i:i + 3] == b"\xff\xb0\x00"]
        return (sum(i % w for i in at) // len(at), sum(i // w for i in at) // len(at), len(at)) if at else (0, 0, 0)
    x, y, n = suns(s); say(c + ": its window, on MyNOS's screen (the sun at %d, %d)" % (x, y), n > 2000 and p.poll() is None, (n, open(f).read()))
    # a click a hundred pixels left of the sun, and sixty above: it goes there
    tx, ty = x - 100, y - 60; todo = ["mouse_move -40 -40"] * 60; a, b = tx, ty
    while a or b: dx, dy = min(8, a), min(8, b); a -= dx; b -= dy; todo.append("mouse_move %d %d" % (dx, dy))
    for c1 in todo + ["mouse_button 1", "mouse_button 0"]: run("socat", "-", "UNIX-CONNECT:" + m.mon, input=(c1 + "\n").encode()); time.sleep(0.02)
    time.sleep(3 * slow); x2, y2, n = suns(shot(m, "python-clicked"))
    say("a click: the sun goes there (%d, %d)" % (x2, y2), abs(x2 - tx) < 6 and abs(y2 - ty) < 6 and p.poll() is None, (tx, ty, n, open(f).read()))

last = None
for i, (what, text) in enumerate(blocks):
    if what in ("mynos", "setup on mynos"): shell(what, text)
    elif re.match(r"mynos, \S+ ended$", what):
        for p in programs:
            if what.split()[1] in p.args: p.kill(); p.wait()
        time.sleep(3 * slow); shell(what, text)
    elif what == "python on mynos": sessions_of(i, True)
    elif what == "python on linux": sessions_of(i, False)
    elif what == "ocaml":
        out = m.type("ocaml < ocaml%d" % i, 60); no = missing("\n".join(w for _, w in commands(text)), re.sub(r"^(# )+", "", out, flags=re.M)); say("ocaml", no is None, "the page says %r\n%s" % (no, out))
    elif what == "trust on linux": trust(text, next(t for w, t in blocks if w == "trust on mynos"))
    elif what == "offer on linux": offer(text)
    elif what == "window": last = text
    elif not re.match(r"file \S+ on (mynos|linux)$|trust on mynos$", what): say("a block to run: " + what, False, "no such kind")
if last: window(last)
for p in programs: p.kill()
m.end(); print("guide: python.md: done, %d failed" % failed, flush=True)
if not os.environ.get("KEEPDIR"): shutil.rmtree(D)
