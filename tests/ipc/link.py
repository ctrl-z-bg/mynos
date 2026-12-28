#!/usr/bin/env python3
"""link.py: the bridge's protocol, mynos-ipc/1, from outside (mynos-r0g0.2,
doc/decisions/ipc-link.md): frames made here by hand, through the host's own ssh to a
MyNOS in QEMU, with none of MyNOS's code. As a side of before (no abilities) and as one of now; the
two proofs; what is refused, and how; another version. EXT2, KEEPDIR, USERS_PORT, ARCH: as
tests/users/machine.py. OLD=1: the ipcd is one of before abilities (NETTOOLS=its file).
Lines "ipclink: ... ok" or "FAIL"."""
import base64, hashlib, os, queue, struct, sys, threading
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../users"))
import machine
from machine import *
old = bool(os.environ.get("OLD"))
def say(what, ok, more=""):
    machine.failed += not ok; print("ipclink: %s: %s" % (what, "ok" if ok else "FAIL " + str(more)[-900:]), flush=True)

# ---- Ed25519, to sign with a key's own bytes (RFC 8032's; slow, and only for a test) ----
P, L = 2**255 - 19, 2**252 + 27742317777372353535851937790883648493
DD = -121665 * pow(121666, P - 2, P) % P
def add(a, b):
    A, B, C, E = (a[1] - a[0]) * (b[1] - b[0]) % P, (a[1] + a[0]) * (b[1] + b[0]) % P, 2 * a[3] * b[3] * DD % P, 2 * a[2] * b[2] % P
    e, f, g, h = B - A, E - C, E + C, B + A; return e * f % P, g * h % P, f * g % P, e * h % P
def mul(n, p):
    q = (0, 1, 1, 0)
    while n: q, p, n = add(q, p) if n & 1 else q, add(p, p), n >> 1
    return q
GY = 4 * pow(5, P - 2, P) % P; x2 = (GY * GY - 1) * pow(DD * GY * GY + 1, P - 2, P) % P; GX = pow(x2, (P + 3) // 8, P)
if (GX * GX - x2) % P: GX = GX * pow(2, (P - 1) // 4, P) % P
if GX & 1: GX = P - GX
G = (GX, GY, 1, GX * GY % P)
def enc(p): z = pow(p[2], P - 2, P); return ((p[1] * z % P) | ((p[0] * z % P) & 1) << 255).to_bytes(32, "little")
def sign(seed, m):
    h = hashlib.sha512(seed).digest(); a = int.from_bytes(h[:32], "little") & (1 << 254) - 8 | 1 << 254; pub = enc(mul(a, G))
    H = lambda *b: int.from_bytes(hashlib.sha512(b"".join(b)).digest(), "little")
    r = H(h[32:], m) % L; R = enc(mul(r, G)); return R + ((r + H(R, pub, m) * a) % L).to_bytes(32, "little")

# ---- keys: pc is trusted, other is a user's key that is in no peers ----
def words(b):
    out = []
    while b: n = struct.unpack(">I", b[:4])[0]; out.append(b[4:4 + n]); b = b[4 + n:]
    return out
class Key:
    def __init__(self, n):
        self.file = D + "/" + n; run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", n, "-f", self.file, check=True)
        self.line = " ".join(open(self.file + ".pub").read().split()[:2]); self.pub = words(base64.b64decode(self.line.split()[1]))[1]
        b = base64.b64decode("".join(open(self.file).read().split("\n")[1:-2])); self.seed = b[b.rindex(self.pub) - 32:b.rindex(self.pub)]
    def ssh(self, m, namespace="mynos-ipc-who"):
        t = subprocess.run(["ssh-keygen", "-Y", "sign", "-n", namespace, "-f", self.file], input=m, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True).stdout.decode()
        b = base64.b64decode("".join(t.split("\n")[1:-2])); return words(words(b[10:])[4])[1]
pc, other, me = Key("pc"), Key("other"), Key("host")

# ---- frames ----
HELLO, OPEN, MSG, CLOSE, REFUSED, LIST, LISTED, CHALLENGE, PROOF, FROM, USER, CAN, PROOF_SSH, KNOWN = range(14)
class Link:
    def __init__(self, user="ipc", key=pc, hello=b"mynos-ipc/1", can=b""):
        self.p = subprocess.Popen(["ssh", "-F", "/dev/null", "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile=" + D + "/known", "-o", "LogLevel=ERROR", "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes",
                                   "-i", key.file, "-l", user, "-p", str(port), "-W", "127.0.0.1:7419", "127.0.0.1"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=open(D + "/ssh.err", "ab"))
        self.q = queue.Queue(); self.seen = []; threading.Thread(target=self.read, daemon=True).start()
        self.send(HELLO, 0, hello)
        if can: self.send(CAN, 0, can)
    def read(self):
        f = self.p.stdout
        while True:
            h = f.read(4)
            if len(h) < 4: self.q.put(None); return
            b = f.read(struct.unpack(">I", h)[0]); self.q.put((b[0], struct.unpack(">I", b[1:5])[0], b[5:]))
    def send(self, kind, chan, payload=b""):
        try: self.p.stdin.write(struct.pack(">IBI", 5 + len(payload), kind, chan) + payload); self.p.stdin.flush()
        except OSError: pass
    def get(self, kind=None, s=30):
        """the next frame of a kind (or any), None at the link's end, "nothing" in time"""
        end = time.time() + s * slow
        while True:
            try: f = self.q.get(timeout=max(0.01, end - time.time()))
            except queue.Empty: return "nothing"
            self.seen.append(f)
            if f is None or kind is None or f[0] == kind: return f
    def nonce(self): c = self.get(CHALLENGE); return b"mynos-ipc-who/1" + c[2]
    def end(self): self.p.kill(); self.p.wait()
n1 = b"" if old else b"\0\0\0\1"
def s_(t): t = t.encode(); return bytes([len(t) * 2]) + t                  # (the wire's strings: under 64 bytes, zigzag)
def text(f): return f[2].decode("utf-8", "replace") if isinstance(f, tuple) else str(f)

rc = "/usr/local/pkg/nettools/nettools.byte"
files = {"etc/secrets/ssh/ssh_host_ed25519_key": Path(me.file), "etc/ipc/name": "pi400\n", "etc/ipc/peers": "pc %s\n" % pc.line, "etc/services": "on sshd\non ipcd\n",
         "etc/users": "user 1000 /home/user admin,shared\nale 1001 /home/ale shared\nnext 1002\n",
         "local/pkg/deed/deed.byte": Path("tests/ipc/deed.byte"), "local/pkg/services/deed.rc": "start /usr/local/pkg/deed/deed.byte\n", "etc/ipc/exports": "deed full\ntime read-only\napprovals read-only\ntmpfs read-only\nclipboard full pc\nllm full elsewhere\n", "home/user/.ssh/authorized_keys": other.line + "\n", "etc/secrets/ssh/authorized_keys": other.line + "\n",
         "local/pkg/services/nettools.rc": "manual -n sshd %s sshd -v\nmanual -n ipcd %s ipcd -v\n" % (rc, rc)}
# (a user's helper is the one in local/bin)
if os.environ.get("NETTOOLS"): files["local/pkg/nettools/nettools.byte"] = files["local/bin/nettools.byte"] = Path(os.environ["NETTOOLS"])
open(D + "/known", "w").write("[127.0.0.1]:%d %s\n" % (port, me.line))
m = Machine(disk(files, ["etc/ipc", "home/user/.ssh", "home/ale", "local/pkg/deed"]), 1)
m.wait("ipcd: this machine: pi400", 60); time.sleep(2 * slow)

l = Link(can=b"known something-of-the-future"); a, b, c = l.get(), l.get(), l.get() if not old else None
frames = [a, b] + ([c] if c else [])
say("hello first, then what it can, then the challenge, with the host's key", a == (HELLO, 0, b"mynos-ipc/1") and frames[-1][0] == CHALLENGE and frames[-1][2][32:] == me.pub and len(frames[-1][2]) == 64
    and (old or b[0] == CAN and {b"sshsig", b"known"} <= set(b[2].split())), frames)
who = b"mynos-ipc-who/1" + frames[-1][2]
l.send(PROOF, 0, pc.pub + sign(pc.seed, who)); k = l.get(KNOWN, 3 if old else 20)
say("the key's own signature; the name it has here is said" + (" (not by an old one)" if old else ""), k == ("nothing" if old else (KNOWN, 0, b"pc")), k)
l.send(99, 7, b"of the future"); l.send(LIST, 5); f = l.get(LISTED)
say("a kind it does not know is ignored; the list of what is exported", f[1] == 5 and all(s_(x) in f[2] for x in ("time", "tmpfs", "clipboard", "read-only", "full")), f)
l.send(OPEN, 1, b"time"); l.send(FROM, 1, b"42 link.py and more"); l.send(USER, 1, b"user first more"); l.send(MSG, 1, s_("describe")); f = l.get(MSG)
say("a service describes itself", f[1] == 1 and f[2][:1] == b"\0" and b"time/1" in f[2], f)
l.send(OPEN, 2, b"clipboard"); l.send(MSG, 2, s_("describe")); f = l.get(MSG); say("one exported to this machine only", f[1] == 2 and b"clipboard/1" in f[2], f)
l.send(OPEN, 3, b"llm"); l.send(MSG, 3, s_("describe")); f = l.get(MSG); say("one exported to another only: an error, not_allowed", f[1] == 3 and f[2][:1] == b"\2" and b"not_allowed: " in f[2], f)
l.send(OPEN, 4, b"users"); f = l.get(REFUSED); say("one not exported: refused, not_found", f[1] == 4 and f[2].startswith(b"not_found: "), f)
l.send(OPEN, 6, b"tmpfs"); l.send(MSG, 6, s_("fs/1") + b"\0" + s_("x") + b"\2"); f = l.get(MSG); say("read-only: an open for writing, read_only", f[1] == 6 and f[2][:1] == b"\2" and b"read_only: " in f[2], f)
say("a service of one answer for each channel closes it, and says it took one message", {(CLOSE, 1, n1), (CLOSE, 2, n1)} <= set(l.seen), l.seen)
# (two at once: the second is taken or not, as the service is quick to close; the number says which, and it has no answer)
l.send(OPEN, 7, b"clipboard"); l.send(MSG, 7, s_("describe")); l.send(MSG, 7, s_("describe")); f = l.get(CLOSE)
say("a second request has no answer, and the close says if it was taken" + (" (an old one does not say)" if old else ""),
    f[1] == 7 and (f[2] == b"" if old else f[2] in (n1, b"\0\0\0\2")) and len([x for x in l.seen if x[:2] == (MSG, 7)]) == 1, l.seen)
for i in 8, 9: l.send(OPEN, i, b"approvals"); l.send(MSG, i, s_("describe")); l.get(MSG)
l.send(CLOSE, 9); l.send(CLOSE, 77); l.send(MSG, 9, s_("describe")); l.send(MSG, 8, s_("describe")); f = l.get(MSG)
say("one of sessions goes on, request after request; a channel closed is silent", f[1] == 8 and b"approvals/1" in f[2] and not [x for x in l.seen if x[:2] == (CLOSE, 8)], l.seen)
l.end()

if not old:
    l = Link(can=b"known"); l.send(OPEN, 1, b"clipboard"); l.send(MSG, 1, s_("describe")); n = l.nonce(); time.sleep(slow); l.send(PROOF_SSH, 0, pc.pub + pc.ssh(n)); f = l.get(MSG)
    say("ssh-keygen's signature; a request sent before the proof waits for it", (KNOWN, 0, b"pc") in l.seen and b"clipboard/1" in f[2], l.seen); l.end()
    l = Link(can=b"known"); l.send(PROOF_SSH, 0, pc.pub + pc.ssh(l.nonce(), "file")); k = l.get(KNOWN)
    l.send(OPEN, 1, b"clipboard"); l.send(MSG, 1, s_("describe")); f = l.get(MSG)
    say("a signature made for another purpose proves nothing", k == (KNOWN, 0, b"") and b"not_allowed: " in f[2], (k, f)); l.end()
    l = Link(can=b"known"); n = l.nonce(); l.send(PROOF, 0, pc.pub + sign(pc.seed, n[:-32] + other.pub)); k = l.get(KNOWN); say("nor one given to another machine", k == (KNOWN, 0, b""), k); l.end()
    l = Link(user="user", key=other, can=b"known"); l.send(PROOF, 0, other.pub + sign(other.seed, l.nonce())); k = l.get(KNOWN)
    l.send(OPEN, 1, b"time"); l.send(MSG, 1, s_("describe")); f = l.get(MSG); say("a user's own login: a link that is nobody's, with what is exported to all", k == (KNOWN, 0, b"") and b"time/1" in f[2], (k, f)); l.end()
    l = Link(can=b"known"); l.nonce(); l.send(OPEN, 1, b"clipboard"); t0 = time.time(); l.send(MSG, 1, s_("describe")); f = l.get(MSG)
    say("no proof: refused when its time is over", b"not_allowed: " in f[2] and time.time() - t0 > 2 and (KNOWN, 0, b"") in l.seen, (time.time() - t0, l.seen)); l.end()
    l = Link(hello=b"mynos-ipc/9"); f = l.get(REFUSED); say("another version: told why, then the end", f == (REFUSED, 0, b"this side speaks mynos-ipc/1") and l.get() is None, l.seen); l.end()
    # a service that is busy holds who asks it, not the link (a send waits until it is taken)
    l = Link(can=b"known"); l.nonce(); l.send(OPEN, 1, b"deed"); l.send(MSG, 1, s_("deed/1") + b"\4"); time.sleep(slow)
    for i in 2, 3: l.send(OPEN, i, b"deed"); l.send(MSG, i, s_("deed/1") + b"\0")
    t0 = time.time(); l.send(OPEN, 4, b"time"); l.send(MSG, 4, s_("describe")); f = l.get(MSG); took = time.time() - t0
    say("a service that is busy does not hold the others", f[1] == 4 and took < 4 * slow, (took, f)); l.end(); time.sleep(8)
    # what was done is never said not to have been taken: it would be done twice
    def deeds(l, n): l.send(OPEN, n, b"deed"); l.send(MSG, n, s_("deed/1") + b"\2"); return int(l.get(MSG)[2][2:])
    for way, user in (("by the bridge itself", None), ("through a user's helper", b"ale")):
        l = Link(can=b"known"); l.send(PROOF, 0, pc.pub + sign(pc.seed, l.nonce())); l.get(KNOWN); n0, few, N = deeds(l, 1), 0, 400
        for i in range(2, N + 2):
            l.send(OPEN, i, b"deed")
            if user: l.send(USER, i, user)
            l.send(MSG, i, s_("deed/1") + b"\0")
            while True:
                f = l.get(CLOSE)
                if not isinstance(f, tuple) or f[1] == i: break
            few += f == (CLOSE, i, b"\0\0\0\0")
        n = deeds(l, N + 2) - n0; say("%d deeds without an answer, %s: none said not to be taken" % (N, way), n == N and few == 0, "done %d, said not taken %d, last %r" % (n, few, f)); l.end()
    # a channel cut because its line is full, with the service alive and busy: what it takes later is not said not to be taken
    for way, user in (("by the bridge itself", None), ("through a user's helper", b"ale")):
        l = Link(can=b"known"); l.send(PROOF, 0, pc.pub + sign(pc.seed, l.nonce())); l.get(KNOWN); n0 = deeds(l, 1)
        l.send(OPEN, 2, b"deed"); l.send(MSG, 2, s_("deed/1") + b"\4"); time.sleep(slow); l.send(OPEN, 3, b"deed")
        if user: l.send(USER, 3, user)
        for i in range(200): l.send(MSG, 3, s_("deed/1") + b"\0")
        while True:
            f = l.get(CLOSE, 20)
            if not isinstance(f, tuple) or f[1] == 3: break
        time.sleep(1); n = deeds(l, 4) - n0; said = int.from_bytes(f[2], "big") if isinstance(f, tuple) else -1
        say("a line that is full, %s: what was done was said to be taken" % way, 0 <= n <= said, "done %d, said taken %d" % (n, said)); print("ipclink: (done %d, said taken %d)" % (n, said), flush=True); l.end()
l = Link(key=other); say("ipc's door: a key that is in no peers does not enter", l.get() is None, l.seen); l.end()
l = Link(); l.nonce(); l.p.stdin.write(b"\0\0\0\2xx"); l.p.stdin.flush(); say("a malformed frame ends the link", l.get(s=10) is None, l.seen); l.end()
l = Link(); l.nonce(); say("and only that one", True); l.end(); m.end()
print("ipclink: done, %d failed" % machine.failed, flush=True)
if not os.environ.get("KEEPDIR"): shutil.rmtree(D)
