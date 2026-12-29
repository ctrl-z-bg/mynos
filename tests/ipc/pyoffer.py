#!/usr/bin/env python3
"""pyoffer.py: services of Linux's offered to a MyNOS in QEMU (mynos-r0g0.2, doc/decisions/ipc-link.md,
section 8): mynos.serve(..., to=["pi400"]) here, tests/ipc/ask.byte there. Who says yes, who calls, what
may not be held or filled, a link that freezes, one that comes back, a new start of MyNOS.
EXT2, KEEPDIR, USERS_PORT, ARCH: as tests/ipc/link.py. Lines "pyoffer: ... ok" or "FAIL"."""
import os, sys, threading
here = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [os.path.join(here, "../users"), os.path.join(here, "../../python")]
import machine
from machine import *
def say(what, ok, more=""):
    machine.failed += not ok; print("pyoffer: %s: %s" % (what, "ok" if ok else "FAIL " + str(more)[-900:]), flush=True)
os.environ["MYNOS_CONFIG"] = D + "/config"; os.makedirs(D + "/config")
import mynos
from mynos import _link as L, _ssh
from mynos._errors import *
line = {}
for n, f in ("pc", "config/id_ed25519"), ("host", "host"):
    run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", n, "-f", D + "/" + f, check=True); line[n] = " ".join(open(D + "/" + f + ".pub").read().split()[:2])
rc = "/usr/local/pkg/nettools/nettools.byte"
files = {"etc/secrets/ssh/ssh_host_ed25519_key": Path(D + "/host"), "etc/ipc/name": "pi400\n", "etc/ipc/peers": "pc %s\n" % line["pc"], "etc/services": "on sshd\non ipcd\n", "etc/ipc/exports": "time read-only\n",
         "etc/secrets/ssh/authorized_keys": line["pc"] + "\n", "etc/users": "user 1000 /home/user admin,shared\nale 1001 /home/ale shared\nnext 1002\n",
         "local/bin/ipc": "#!/usr/local/bin/nettools.byte\n", "local/bin/ask.byte": Path("tests/ipc/ask.byte"),
         "local/pkg/services/nettools.rc": "manual -n sshd %s sshd -v\nmanual -n ipcd %s ipcd -v\n" % (rc, rc)}
open(D + "/config/machines", "w").write("pi400 %s 127.0.0.1 %d\n" % (line["host"], port))
img = disk(files, ["etc/ipc", "home/ale"]); m = Machine(img, 1); m.wait("ipcd: this machine: pi400", 60); time.sleep(2 * slow)

class Err:                                          # (what the library says to a person)
    def __init__(self): self.t = ""
    def write(self, t): self.t += t
    def flush(self): pass
err = sys.stderr = Err()
def told(what, s=30):
    end = time.time() + s * slow
    while not re.search(what, err.t) and time.time() < end: time.sleep(0.1)
    return re.search(what, err.t) is not None
hold = threading.Event()
class Visione:
    "What a PC sees."
    calls = []
    def dimmi(self, text: str) -> str:
        "The text, and who asked."
        c = mynos.caller(); self.calls.append(text); return "%s for %s %s %s" % (text, c.machine, c.user, c.program)
    def aspetta(self, text: str) -> str: self.calls.append(text); hold.wait(); return "at last " + text
    def rompi(self) -> str: raise ValueError("a mistake of mine")
    def grande(self) -> str: return "x" * (17 << 20)
def ask(rest, s=30): return m.type("ask.byte pc/visione visione/1 " + rest, s)

# (workers: as many as the calls below that wait at once; a channel holds one until its client closes it)
v = mynos.serve("visione", Visione(), to=["pi400"], workers=L.CHANNELS)
say("offered, and nobody said yes: it waits, and says what to type there", told("waits for a yes. There: ipc import pc visione"), err.t)
t = m.type("ipc peers; ask.byte pc/visione visione/1 0 x"); say("there, no name; ipc peers says what is offered", "ask: no such name" in t and re.search("^pc .*offers: visione", t, re.M), t)
t = m.type("ipc import pc visione; cat /etc/ipc/imports"); say("one yes: the name, and a line that keeps it", "pc/visione (offered by" in t and re.search("^pc visione offered$", t, re.M) and told("pi400 has it, as pc/visione"), t + err.t)
t = ask("0 ciao"); say("called from there, and who calls is known here", "ask: ok ciao for pi400 user ask" in t, t)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 20); twice(m, "user password ale", "New password:", "Again:", "alepass1"); time.sleep(3 * slow)
t = ask("2"); say("a mistake in the service is an error there", "ask: error a mistake of mine" in t, t)
t = ask("3", 60); say("an answer over 16 MB: an error, not a silence", "ask: error" in t and "16777216 at most" in t, t); t = ask("0 dopo"); say("and the service goes on", "ask: ok dopo" in t, t)

# ---- what may not be held, or filled
link = v._served[0].listener._transport.link()
m.keys("ask.byte pc/visione visione/1 1 molti 257\\n"); time.sleep(8 * slow); k = len(link._served); hold.set(); m.wait("^ask: 257: ", 60); time.sleep(slow); hold.clear()
r = re.findall(r"^ask: 257: (\d+) ok, (\d+) busy, (\d+) closed", m.said(), re.M); r = [int(x) for x in r[0]] if r else []
say("257 calls at once: so many are served, the others told or closed, none left waiting", k == r[0] == L.CHANNELS and r[1] >= 32 and sum(r) == 257 if r else False, (k, r)); print("pyoffer: (served %d, busy %d, closed %d)" % tuple(r or [0, 0, 0]), flush=True)
t = ask("0 ancora"); say("and when they end there is room again", "ask: ok ancora" in t and not link._served, (t, len(link._served)))
m.keys("ask.byte pc/visione visione/1 1 solo &\\n"); end = time.time() + 20 * slow
while not link._served and time.time() < end: time.sleep(0.1)
n = next(iter(link._served), None); link.write(L.frame(L.MESSAGE, n, b"\0\x08uno!") + L.frame(L.MESSAGE, n, b"\0\x08due!")); time.sleep(2 * slow)
t = m.said(); say("an answer that nobody asked for: the channel is closed, the first was given", "ask: ok uno!" in t and "due!" not in t and ("nobody asked for" in t or n not in link._served), t[-500:])
hold.set(); time.sleep(slow); hold.clear()

# ---- names that may not be, and links that may not offer
class Raw:
    def __init__(self): self.said = []
    def has(self, n): return True
    def accept(self, c): pass
    def offered(self, link, *a): self.said.append(a)
def raw(names, **k):
    r = _ssh.SSHTransport("pi400", **k); r._offers = o = Raw(); l = r.link(); l.ready(); l.write(L.frame(L.OFFER, 0, names)); end = time.time() + 15 * slow
    while len(o.said) < len(names.split()) and time.time() < end: time.sleep(0.1)
    if l.down is None: l.close()
    return o.said
r = raw(b"a/b x@y ok-1 " + b"n" * 70); say("a name with a / or an @, or too long: no", {x[0]: x[1] for x in r} == {"a/b": "no", "x@y": "no", "ok-1": "waits", "n" * 70: "no"}, r)
open(D + "/config/machines", "w").write(""); r = raw(b"visione", user="user", host="127.0.0.1", port=port, key=D + "/config/id_ed25519", options=["-o", "UserKnownHostsFile=" + D + "/kh", "-o", "StrictHostKeyChecking=accept-new", "-o", "IdentitiesOnly=yes"])
say("a link that proved no key offers nothing", r and r[0][1] == "no" and "nobody's" in r[0][2], r); t = ask("0 vivo"); say("and takes nothing from who did", "ask: ok vivo" in t, t)
open(D + "/config/machines", "w").write("pi400 %s 127.0.0.1 %d\n" % (line["host"], port))

# ---- the power goes: ssh frozen, not closed
L.DEAD, dead = 1e6, L.DEAD                      # (a machine with no power does not see that the link has fallen)
m.keys("ask.byte pc/visione visione/1 1 fermo &\\n"); time.sleep(3 * slow); ssh = link._shut.__self__._p.pid; os.kill(ssh, signal.SIGSTOP); a = time.time()
ok = m.wait(r"ask: error lost: pc: the connection ended", 80); took = time.time() - a; say("a PC that lost its power: who waits is told, in time", ok and took < 75 + 30 * (slow - 1), (took, m.said()[-600:])); print("pyoffer: (told after %.0f s)" % took, flush=True)
a = time.time(); t = ask("0 dove"); say("then at once: not connected, and never by ssh", "ask: error lost: pc is not connected" in t and time.time() - a < 10 * slow, t)
err.t = ""; hold.set(); L.DEAD = dead; os.kill(ssh, signal.SIGCONT); ok = told("pi400 has it, as pc/visione", 60); t = ask("0 torna"); say("back: offered again, with nobody's help", ok and "ask: ok torna for pi400" in t, err.t + t); hold.clear()

# ---- two programs of one machine
err.t = ""; w = mynos.serve("visione", Visione(), to=["pi400"]); ok = told("does not take it: another program of pc offers it now")
v.wait(); time.sleep(3 * slow); n = len(Visione.calls); t = ask("0 due"); say("two that offer one name: the last has it, the first gives up", ok and not v._served[0].thread.is_alive() and "ask: ok due" in t and err.t.count("another program") == 1, err.t + t)
time.sleep(5 * slow); say("and does not take it back", err.t.count("another program") == 1, err.t)

# ---- MyNOS starts again: the line in imports is enough
m.type("sync"); time.sleep(3 * slow); m.end(); err.t = ""; m = Machine(img, 2); m.wait("ipcd: this machine: pi400", 60)
ok = told("pi400 has it, as pc/visione", 60); t = ask("0 nuovo"); say("MyNOS started again: there by itself", ok and "ask: ok nuovo for pi400" in t, err.t + t)
err.t = ""; t = m.type("ipc unimport pc visione; cat /etc/ipc/imports; ipc imports; echo fine"); ok = told("waits for a yes"); t2 = ask("0 x")
say("taken back: no name, no line, and it waits again", ok and "offered" not in t.split("imports")[-1] and "ask: no such name" in t2, t + t2 + err.t)
w.close(); time.sleep(2 * slow); t = m.type("ipc peers"); say("closed here: no longer offered", "offers:" not in t, t)
m.end(); print("pyoffer: done, %d failed" % machine.failed, flush=True)
if not os.environ.get("KEEPDIR"): shutil.rmtree(D)
