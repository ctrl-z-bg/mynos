#!/usr/bin/env python3
"""desks.py: two desktops at once (mynos-t6ra.3, doc/decisions/users.md): the
first user's on the screen, ale's in memory, seen by VNC through her ssh; each
its own windows, and no way from one to the other.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *
import socket, struct

m = Machine(disk(), 3)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 40)
ok, t = answers("ale", "alepass1")
say("ale may enter", ok, t)
m.keys("gui\\n"); time.sleep(8 * slow)
def shot(name):
    f = "%s/%s.ppm" % (D, name)
    run("socat", "-", "UNIX-CONNECT:" + m.mon, input=("screendump %s\n" % f).encode()); time.sleep(1)
    b = open(f, "rb").read(); return b.split(b"\n", 3)[3]
first = shot("first")
say("the first user's desktop on the screen", len(set(first[i:i + 3] for i in range(0, len(first), 3 * 97))) > 20)
c, t = ssh("ale", "alepass1", "gui; echo end", 60)
say("ale's gui: a desktop of her own, its port", "port 5901" in t and "end" in t, t)

local = 47700 + (port - 47260) * 4                   # (six of us may run at once)
class Viewer:
    """ssh -L as that user, and an RFB 3.8 client on it"""
    def __init__(self, user, pw, n):
        self.p = subprocess.Popen(["ssh", *OPTS, "-N", "-L", "127.0.0.1:%d:127.0.0.1:5901" % (local + n), "-p", str(port), user + "@127.0.0.1"], env=env(pw),
                                  stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT, start_new_session=True)
        time.sleep(4 * slow)
        self.s = socket.create_connection(("127.0.0.1", local + n), 10); self.s.settimeout(20 * slow)
    def need(self, n):
        b = b""
        while len(b) < n:
            d = self.s.recv(n - len(b))
            if not d: raise EOFError
            b += d
        return b
    def begin(self):
        if self.need(12) != b"RFB 003.008\n": return None
        self.s.sendall(b"RFB 003.008\n"); n = self.need(1)[0]; self.need(n); self.s.sendall(b"\x01")
        if self.need(4) != b"\0\0\0\0": return None
        self.s.sendall(b"\x01"); self.w, self.h = struct.unpack(">HH", self.need(4)); self.need(16)
        self.need(struct.unpack(">I", self.need(4))[0]); self.px = bytearray(self.w * self.h * 4)
        self.s.sendall(struct.pack(">BxHi", 2, 1, 0)); return self.w, self.h
    def picture(self, changed=0):
        self.s.sendall(struct.pack(">BBHHHH", 3, changed, 0, 0, self.w, self.h))
        while self.need(1) != b"\0":                        # (a bell, a clipboard)
            self.need(3); self.need(struct.unpack(">I", self.need(4))[0])
        self.need(1)
        for i in range(struct.unpack(">H", self.need(2))[0]):
            x, y, w, h, e = struct.unpack(">HHHHi", self.need(12)); b = self.need(w * h * 4)
            for r in range(h): self.px[((y + r) * self.w + x) * 4:((y + r) * self.w + x + w) * 4] = b[r * w * 4:(r + 1) * w * 4]
        return bytes(self.px)
    def key(self, k):
        for down in (1, 0): self.s.sendall(struct.pack(">BBxxI", 4, down, k)); time.sleep(0.05)
    def end(self):
        try: self.s.close(); os.killpg(self.p.pid, signal.SIGKILL)
        except OSError: pass
        self.p.wait()
colours = lambda b: len(set(b[i:i + 3] for i in range(0, len(b), 4 * 97)))
try:
    v = Viewer("ale", "alepass1", 0); size = v.begin(); time.sleep(3 * slow); one = v.picture()
    say("seen by VNC through her ssh, 1280x800", size == (1280, 800) and colours(one) > 20, "%s %d" % (size, colours(one)))
except (OSError, EOFError) as e: say("seen by VNC through her ssh, 1280x800", False, repr(e) + m.said()[-900:]); v = None
before = shot("before")
c, t = ssh("ale", "alepass1", "ocamlrun /bin/clock.byte > /dev/null & sleep 6; ps; echo end")
if v:
    two = v.picture()
    say("a window of hers opens there", two != one and "clock" in t, t)
    # (a Terminal from her menu: its programs are at home, by its name; Cesare on
    # the Pi 500, 2026-12-27: /home/user, displayd's own words)
    def click(x, y):
        for mask in (0, 1, 0): v.s.sendall(struct.pack(">BBHH", 5, mask, x, y)); time.sleep(0.2)
    click(20, 10); time.sleep(1 * slow); click(40, 39); time.sleep(5 * slow)
    for ch in "echo $HOME > where; pwd >> where\n": v.key(0xff0d if ch == "\n" else ord(ch))
    time.sleep(2 * slow)
    c, t = ssh("ale", "alepass1", "cat /home/ale/where; echo end")
    say("a Terminal from her menu is in /home/ale", t.count("/home/ale") == 2 and "/home/user" not in t, t)
after = shot("after")
diff = sum(1 for i in range(1024 * 3 * 40, min(len(before), len(after)), 3 * 31) if before[i:i + 3] != after[i:i + 3])
say("and not on the first user's screen", diff < 40, str(diff))
for who, pw, n in (("user", "cespass1", 1),):
    try: w = Viewer(who, pw, n); r = w.begin(); w.end()
    except (OSError, EOFError): r = None
    say("another user's ssh does not lead there", r is None, str(r))
c, t = ssh("user", "cespass1", "(sleep 3) | ocamlrun /usr/local/bin/nettools.byte nc 127.0.0.1 5901; echo end")
say("nor a program of another user's", "RFB" not in t and "end" in t, t)
c, t = ssh("user", "cespass1", "ps; ocamlrun /usr/local/bin/tries.byte")
say("the first user's screen is the first user's", "tries: screen: ok" in t and t.count("displayd") == 2, t)
if v: v.end()
time.sleep(3 * slow)
c, t = ssh("ale", "alepass1", "ps; gui; echo end")
say("it stays when she leaves, and is found again", t.count("displayd") == 2 and "port 5901" in t, t)
c, t = ssh("ale", "alepass1", "gui stop; sleep 2; ps; echo end")
say("gui stop ends it, and only it", len(re.findall(r"^.*displayd", t, re.M)) == 1 and "vncd" not in t and shot("last") is not None, t)
finish(m)
