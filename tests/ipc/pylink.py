#!/usr/bin/env python3
"""pylink.py: MyNOS's services from Linux with the library's transport (mynos-r0g0.2,
python/mynos/_ssh.py), through the host's own ssh, to a MyNOS in QEMU; no Python there.
EXT2, KEEPDIR, USERS_PORT, ARCH, NETTOOLS: as tests/ipc/link.py.
Lines "pylink: ... ok" or "FAIL"."""
import base64, os, sys, threading
here = os.path.dirname(os.path.abspath(__file__)); sys.path[:0] = [os.path.join(here, "../users"), os.path.join(here, "../../python")]
import machine
from machine import *
def say(what, ok, more=""):
    machine.failed += not ok; print("pylink: %s: %s" % (what, "ok" if ok else "FAIL " + str(more)[-900:]), flush=True)
os.environ["MYNOS_CONFIG"] = D + "/config"; os.makedirs(D + "/config")
from mynos import _ssh, _wire as W
from mynos._errors import *
from mynos._errors import Closed
line = {}
for n, f in ("pc", "config/id_ed25519"), ("other", "other"), ("host", "host"), ("locked", "locked"):
    run("ssh-keygen", "-q", "-t", "ed25519", "-N", "a phrase" if n == "locked" else "", "-C", n, "-f", D + "/" + f, check=True); line[n] = " ".join(open(D + "/" + f + ".pub").read().split()[:2])
rc = "/usr/local/pkg/nettools/nettools.byte"
files = {"etc/secrets/ssh/ssh_host_ed25519_key": Path(D + "/host"), "etc/ipc/name": "pi400\n", "etc/ipc/peers": "pc %s\nlocked %s\n" % (line["pc"], line["locked"]), "etc/services": "on sshd\non ipcd\n",
         "etc/ipc/exports": "deed full\ntime read-only\napprovals read-only\nclipboard full pc locked\nllm full elsewhere\n", "etc/secrets/ssh/authorized_keys": line["other"] + "\n",
         "local/pkg/deed/deed.byte": Path("tests/ipc/deed.byte"), "local/pkg/services/deed.rc": "start /usr/local/pkg/deed/deed.byte\n",
         "local/pkg/services/nettools.rc": "manual -n sshd %s sshd -v\nmanual -n ipcd %s ipcd -v\n" % (rc, rc)}
if os.environ.get("NETTOOLS"): files["local/pkg/nettools/nettools.byte"] = files["local/bin/nettools.byte"] = Path(os.environ["NETTOOLS"])
open(D + "/config/machines", "w").write("# this test's\npi400 %s 127.0.0.1 %d\nimpostor %s 127.0.0.1 %d\n" % (line["host"], port, line["other"], port))
m = Machine(disk(files, ["etc/ipc", "local/pkg/deed"]), 1); m.wait("ipcd: this machine: pi400", 60); time.sleep(2 * slow)

string = lambda t: W.encode(("string",), t)
DESCRIBE, DO, HOW_MANY = string("describe"), string("deed/1") + b"\0", string("deed/1") + b"\2"
def ask(t, service, message=DESCRIBE, s=30):
    c = t.connect(service)
    try: c.send(message); return c.recv(s * slow)
    finally: c.close()
def error(f, *a, **k):
    try: return "nothing: %r" % (f(*a, **k),)
    except Error as e: return e

t0 = time.time(); t = _ssh.SSHTransport("pi400"); names = [n for n, _ in t.services()]; first = time.time() - t0
say("the first need opens the connection; what is exported", names == ["deed", "time", "approvals", "clipboard", "llm"], names)
say("a service describes itself", b"time/1" in ask(t, "time"))
end = time.time() + 20 * slow
while t.link().known is None and time.time() < end: time.sleep(0.1)
say("its key proved with ssh-keygen: known there as pc", t.link().known == "pc" and b"clipboard/1" in ask(t, "clipboard"), t.link().known)
r = ask(t, "llm"); say("one exported to others only: an error said by the bridge", r[:1] == b"\2" and b"not_allowed" in r, r)
e = error(ask, t, "users"); say("one not exported: NotFound", isinstance(e, NotFound) and "not_found: users is not exported" in str(e), repr(e))
c = t.connect("approvals"); c.send(DESCRIBE); c.recv(30); a = time.time(); e = error(c.recv, 0.5); say("a wait with an end: Expired", isinstance(e, Expired) and time.time() - a < 5, repr(e))
c.send(DESCRIBE); say("a service of sessions goes on, on the same channel", b"approvals/1" in c.recv(30)); c.close()
say("a channel closed here takes nothing more", isinstance(error(c.send, b"x"), Closed))
n = int(ask(t, "deed", HOW_MANY)[2:]); e = [error(ask, t, "deed", DO) for _ in range(50)]; k = int(ask(t, "deed", HOW_MANY)[2:]) - n
say("what is done without an answer is done once, and said to be in doubt", k == 50 and all(isinstance(x, Closed) for x in e), (k, repr(e[0])))
got = []
def many(i):
    for _ in range(25): got.append(b"time/1" in ask(t, "time"))
a = time.time(); ts = [threading.Thread(target=many, args=(i,)) for i in range(8)]
for x in ts: x.start()
for x in ts: x.join()
both = time.time() - a; say("eight threads, 200 calls on one connection", len(got) == 200 and all(got), len(got))
a = time.time()
for _ in range(50): ask(t, "time")
print("pylink: (the first call %.2f s; then %.1f ms each, one after the other; eight at once %.1f ms)" % (first, (time.time() - a) * 20, both * 5), flush=True)

w = t.connect("approvals"); w.send(DESCRIBE); w.recv(30); w.send(b""); w.recv(30); w.send(DESCRIBE); w.recv(30)
got = []; th = threading.Thread(target=lambda: got.append(error(w.recv))); th.start(); time.sleep(0.5); old = t.link(); old._shut.__self__._p.kill(); th.join(20)
say("the link falls: who waits is told, Lost", got and isinstance(got[0], Lost), repr(got)); say("and the next call makes another", b"time/1" in ask(t, "time") and t.link() is not old)
# ---- the same by the library's own door, mynos.connect ----
import mynos, inspect
with_ = mynos.connect("pi400"); clock = with_.service("time"); st = clock.status()
say("mynos.connect: a service's requests are methods, with their words", type(st).__name__ and st is not None and "status" in dir(clock) and inspect.getdoc(clock.status), repr(st))
clip = with_.service("clipboard"); clip.set_item(("text", "da Linux, perché no")) if "set_item" in dir(clip) else None
say("what is written from here is there", "da Linux, perch" in repr(clip.get_item()), dir(clip))
e = error(with_.service, "users"); say("one not exported: NotFound", isinstance(e, NotFound), repr(e))
e = error(with_.service, "llm"); say("one for others: Denied", isinstance(e, Denied), repr(e))
appr = with_.service("approvals"); e = error(appr.answer, 1, "yes", ""); say("read-only: what changes something, Denied; what does not, answered", isinstance(e, Denied) and "read_only" in str(e) and appr.pending() == [], repr(e))
try: appr.answer(1); e = None
except TypeError as x: e = x
say("a parameter forgotten: said here, nothing sent", "missing" in str(e), repr(e))
say("the names there", {"time", "clipboard"} <= {n for n, _ in with_.services()}, with_.services())
def way(i):
    for _ in range(20): out.append(clock.status() is not None)
out = []; ts = [threading.Thread(target=way, args=(i,)) for i in range(6)]
for x in ts: x.start()
for x in ts: x.join()
say("six threads on one service", len(out) == 120 and all(out), len(out)); a = time.time()
for _ in range(50): clock.status()
print("pylink: (%.1f ms a call by the library)" % ((time.time() - a) * 20), flush=True)
t.close(); say("closed: no more", isinstance(error(t.connect, "time"), Lost))

u = _ssh.SSHTransport("127.0.0.1", port=port, user="user", key=D + "/other", options=["-o", "UserKnownHostsFile=" + D + "/known", "-o", "StrictHostKeyChecking=accept-new", "-o", "IdentitiesOnly=yes"])
r = ask(u, "clipboard"); say("a person's own login, with no pairing: what is exported to all", b"time/1" in ask(u, "time") and b"not_allowed" in r, r); u.close()
e = error(lambda: _ssh.SSHTransport("nowhere")); say("a machine never paired: NotFound, and how to", isinstance(e, NotFound) and "trust nowhere" in str(e), repr(e))
e = error(lambda: _ssh.SSHTransport("impostor").connect("time")); say("another key at its address: Denied", isinstance(e, Denied) and "known by" in str(e), repr(e))
e = error(lambda: _ssh.SSHTransport("pi400", key=D + "/other").connect("time")); say("a key that is not trusted there: Denied, and how to", isinstance(e, Denied) and "trust pi400" in str(e), repr(e))
e = error(lambda: _ssh.SSHTransport("pi400", port=1).connect("time")); say("nobody there: Lost", isinstance(e, Lost), repr(e))
# (a key with a passphrase, in an agent: ssh and ssh-keygen ask the agent, the library never sees it)
agent = run("ssh-agent", "-s").stdout.decode(); os.environ["SSH_AUTH_SOCK"] = re.search(r"SSH_AUTH_SOCK=([^;]+)", agent)[1]; pid = int(re.search(r"SSH_AGENT_PID=(\d+)", agent)[1])
open(D + "/phrase", "w").write("#!/bin/sh\necho 'a phrase'\n"); os.chmod(D + "/phrase", 0o755)
run("ssh-add", D + "/locked", env=dict(os.environ, SSH_ASKPASS=D + "/phrase", SSH_ASKPASS_REQUIRE="force"))
v = _ssh.SSHTransport("pi400", key=D + "/locked"); r = ask(v, "clipboard"); say("a key with a passphrase, in an agent", b"clipboard/1" in r and v.link().known == "locked", (r, v.link().known)); v.close(); os.kill(pid, signal.SIGTERM)
m.end()

# ---- pairing: a MyNOS that knows nobody, this side with a key of its own; the code compared, as a person does ----
os.environ["MYNOS_CONFIG"] = D + "/new"; os.makedirs(D + "/new"); run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "new", "-f", D + "/new/id_ed25519", check=True)
del files["etc/ipc/peers"]; files["local/bin/ipc"] = "#!/usr/local/bin/nettools.byte\n"
m = Machine(disk(files, ["etc/ipc", "local/pkg/deed"], "new.img"), 2, NETDEV="user,id=n0,net=10.9.9.0/24,hostfwd=tcp::%d-:22,hostfwd=udp::%d-:7419" % (port, port + 1))
m.wait("ipcd: this machine: pi400", 60); time.sleep(2 * slow)
# (an address of this machine's that is not 127.0.0.1: MyNOS answers to the one it hears, and that is itself)
import socket
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.connect(("192.0.2.1", 9)); mine = u.getsockname()[0]; u.close()
def pair(answer, there):
    p = subprocess.Popen([sys.executable, "-m", "mynos", "trust", "pi400", "--name", "newpc", "--host", mine, "--ssh-port", str(port), "--port", str(port + 1)], cwd=root + "/python",
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    m.wait("newpc .* asks to pair: here, ipc trust newpc", 40); time.sleep(3 * slow); was = len(m.said()); m.keys("ipc trust newpc\\n")
    end = time.time() + 30 * slow
    while not re.search(r"\(yes/no\)\?", m.said()[was:]) and time.time() < end: time.sleep(0.2)
    m.keys(there + "\\n"); time.sleep(2 * slow); out = p.communicate(answer + "\n", timeout=70 * slow)[0]
    return p.returncode, out, m.said()[was:]
c, out, t = pair("no", "no"); codes = re.findall(r"code: (\d{3} \d{3})", out), re.findall(r"code: (\d{3} \d{3})", t)
if os.environ.get("OLD"):                           # (NETTOOLS: one of before) the whole keys, no digits
    fp = {n: run("ssh-keygen", "-lf", D + "/" + f + ".pub").stdout.decode().split()[1] for n, f in (("pc", "new/id_ed25519"), ("host", "host"))}
    say("with one of before: the two whole keys, no digits here", c == 1 and not codes[0] and "older version" in out and all(x in out for x in fp.values()) and fp["pc"] in t, (out, t)); codes = [["x"], ["x"]]
say("paired by nobody's yes: the same code on both, and nothing written", c == 1 and codes[0] and codes[0] == codes[1] and not os.path.exists(D + "/new/machines") and isinstance(error(lambda: _ssh.SSHTransport("pi400")), NotFound), (c, out, t))
c, out, t = pair("yes", "yes"); say("yes on both: each has the other's key", c == 0 and "pi400 trusted" in out and "newpc trusted" in t, (c, out, t))
t = _ssh.SSHTransport("pi400"); r = error(ask, t, "time"); end = time.time() + 20 * slow
while t._link and t.link().known is None and time.time() < end: time.sleep(0.1)
say("and its services are there, by that name", "time/1" in str(r) and t.link().known == "newpc", (r, t._link and t.link().known)); t.close()
from mynos import _pair
e = error(_pair.remember, _ssh.Machine("pi400", _ssh.public(line["other"].split()[1]))); say("another key for a name that is there: refused", "another key" in str(e), repr(e))
m.end(); print("pylink: done, %d failed" % machine.failed, flush=True)
if not os.environ.get("KEEPDIR"): shutil.rmtree(D)
