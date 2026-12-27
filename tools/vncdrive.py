#!/usr/bin/env python3
"""tools/vncdrive.py: a MyNOS desktop driven through vncd, from a PC (after
tests/vnc/rfbtest.py; Python's standard library and Pillow): a board's
real screen and absolute clicks, where QEMU's relative mouse drifts.
On the board, from an ssh session that stays open: gui; then
vncd -a 127.0.0.1; on the PC: ssh -N -L 5911:127.0.0.1:5900 BOARD.
Never on a screen that may show someone's mail or other private windows.
Actions, in order:
  vnc.py PORT shot FILE.png | click X Y | dclick X Y | rclick X Y | drag X1 Y1 X2 Y2
             | wheel X Y N | key NAME | type TEXT | shiftkey NAME | sleep S ..."""
import socket, struct, sys, time
from PIL import Image

KEYS = {"ret": 0xff0d, "esc": 0xff1b, "bs": 0xff08, "tab": 0xff09, "del": 0xffff, "spc": 0x20,
        "up": 0xff52, "down": 0xff54, "left": 0xff51, "right": 0xff53, "shift": 0xffe1, "ctrl": 0xffe3}

s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=20)
buf = b""
def need(n):
    global buf
    while len(buf) < n:
        d = s.recv(1 << 20)
        if not d: raise SystemExit("vnc: closed")
        buf += d
    r, buf = buf[:n], buf[n:]
    return r

ver = need(12)
s.sendall(b"RFB 003.008\n")
n = need(1)[0]
types = need(n)
if 1 not in types: raise SystemExit("vnc: no security None: %r" % types)
s.sendall(b"\x01")
if struct.unpack(">I", need(4))[0] != 0: raise SystemExit("vnc: refused")
s.sendall(b"\x01")
w, h = struct.unpack(">HH", need(4))
need(16)
nl = struct.unpack(">I", need(4))[0]; need(nl)
s.sendall(struct.pack(">BxxxBBBBHHHBBBxxx", 0, 32, 24, 0, 1, 255, 255, 255, 16, 8, 0))
s.sendall(struct.pack(">BxHi", 2, 1, 0))
fb = bytearray(w * h * 4)

def update(incremental=0):
    s.sendall(struct.pack(">BBHHHH", 3, incremental, 0, 0, w, h))
    while True:
        t = need(1)[0]
        if t == 0:
            need(1); nr = struct.unpack(">H", need(2))[0]
            for _ in range(nr):
                x, y, rw, rh, enc = struct.unpack(">HHHHi", need(12))
                if enc != 0: raise SystemExit("vnc: encoding %d" % enc)
                data = need(rw * rh * 4)
                for r in range(rh):
                    o = ((y + r) * w + x) * 4
                    fb[o:o + rw * 4] = data[r * rw * 4:(r + 1) * rw * 4]
            return
        elif t == 2: pass
        elif t == 3: need(3); l = struct.unpack(">I", need(4))[0]; need(l)
        else: raise SystemExit("vnc: message %d" % t)

def ptr(x, y, mask): s.sendall(struct.pack(">BBHH", 5, mask, x, y)); time.sleep(0.03)
def key(ks, down): s.sendall(struct.pack(">BBxxI", 4, down, ks)); time.sleep(0.02)
def tap(ks): key(ks, 1); key(ks, 0)

a = sys.argv[2:]
i = 0
while i < len(a):
    c = a[i]
    if c == "shot":
        update(0)
        img = Image.frombuffer("RGBX", (w, h), bytes(fb), "raw", "BGRX", 0, 1).convert("RGB")
        img.save(a[i + 1]); i += 2
    elif c in ("click", "dclick", "rclick"):
        x, y = int(a[i + 1]), int(a[i + 2]); m = 4 if c == "rclick" else 1
        ptr(x, y, 0); time.sleep(0.1)
        for _ in range(2 if c == "dclick" else 1): ptr(x, y, m); ptr(x, y, 0)
        i += 3
    elif c == "drag":
        x1, y1, x2, y2 = map(int, a[i + 1:i + 5])
        ptr(x1, y1, 0); time.sleep(0.1); ptr(x1, y1, 1)
        for k in range(1, 21): ptr(x1 + (x2 - x1) * k // 20, y1 + (y2 - y1) * k // 20, 1); time.sleep(0.02)
        ptr(x2, y2, 0); i += 5
    elif c == "wheel":
        x, y, n = int(a[i + 1]), int(a[i + 2]), int(a[i + 3])
        ptr(x, y, 0)
        for _ in range(abs(n)): m = 8 if n < 0 else 16; ptr(x, y, m); ptr(x, y, 0)
        i += 4
    elif c == "key": tap(KEYS.get(a[i + 1], ord(a[i + 1][0]))); i += 2
    elif c == "shiftkey": key(0xffe1, 1); tap(KEYS.get(a[i + 1], ord(a[i + 1][0]))); key(0xffe1, 0); i += 2
    elif c == "type":
        for ch in a[i + 1]: tap(0xff0d if ch == "\n" else ord(ch))
        i += 2
    elif c == "sleep": time.sleep(float(a[i + 1])); i += 2
    else: raise SystemExit("vnc: what is " + c)
s.close()
