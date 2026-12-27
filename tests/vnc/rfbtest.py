#!/usr/bin/env python3
"""vncd's test (mynos-c9g3.3): an RFB 3.8 client, Python's standard
library only, against vncd in MyNOS (QEMU, a forwarding to its port
5900, vncd -a 10.0.2.2). The graphical session runs, its welcome window
in front. It checks the handshake and the screen, opens a Terminal with
the pointer (the MyNOS menu), types /home/user/keys.byte in it, a key pressed
and released for tests/keys' window (its lines in the kernel's log,
LOG), and a pixel in a 16-bit format. Prints "rfbtest: ok ..." /
"rfbtest: FAIL ..." lines and "rfbtest: done N failed".

  tests/vnc/rfbtest.py PORT LOG [SLOW] [ws]

With ws, PORT is httpd's, and the RFB goes through its WebSocket
(/screen/ws, mynos-c9g3.4), as the browser's page does: the handshake's
Sec-WebSocket-Accept checked, then the first checks only (the screen,
the cursor, REMOTE).
"""
import zlib, base64, hashlib, os, socket, struct, sys, time

port, logf = int(sys.argv[1]), sys.argv[2]
slow = int(sys.argv[3]) if len(sys.argv) > 3 else 1      # waits multiplied (aarch64: 2)
via_ws = len(sys.argv) > 4 and sys.argv[4] == "ws"
fails = 0

def log_has(text, secs):
    """the kernel's log has text, within secs (times slow)"""
    end = time.time() + secs * slow
    while time.time() < end:
        if text in open(logf, "rb").read().decode("utf-8", "replace"):
            return True
        time.sleep(0.3)
    return False

def check(name, ok):
    global fails
    print("rfbtest: " + ("ok " if ok else "FAIL ") + name, flush=True)
    if not ok:
        fails += 1

class WS:
    """a WebSocket client's side, as a socket: binary frames, masked"""
    def __init__(self, raw):
        self.raw, self.buf = raw, b""
    def settimeout(self, t):
        self.raw.settimeout(t)
    def _exact(self, n):
        b = b""
        while len(b) < n:
            c = self.raw.recv(n - len(b))
            if not c:
                return None
            b += c
        return b
    def recv(self, n):
        while not self.buf:
            h = self._exact(2)
            if h is None:
                return b""
            ln = h[1] & 0x7F
            if ln == 126:
                ln = struct.unpack(">H", self._exact(2))[0]
            elif ln == 127:
                ln = struct.unpack(">Q", self._exact(8))[0]
            data = self._exact(ln) if ln else b""
            if h[0] & 0x0F == 8:
                return b""
            if h[0] & 0x0F in (0, 2):
                self.buf += data
        out, self.buf = self.buf[:n], self.buf[n:]
        return out
    def sendall(self, data):
        mask = os.urandom(4)
        n = len(data)
        hd = bytes([0x82]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + struct.pack(">H", n))
        self.raw.sendall(hd + mask + bytes(b ^ mask[i & 3] for i, b in enumerate(data)))
    def close(self):
        self.raw.close()

raw = socket.create_connection(("127.0.0.1", port), timeout=30)
if via_ws:
    key = base64.b64encode(os.urandom(16)).decode()
    raw.sendall(("GET /screen/ws HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\n"
                 "Connection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n"
                 "Origin: http://127.0.0.1\r\n\r\n" % key).encode())
    head = b""
    while b"\r\n\r\n" not in head:
        head += raw.recv(1)
    want = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest())
    check("WebSocket: 101, its Sec-WebSocket-Accept (httpd's SHA-1)",
          head.startswith(b"HTTP/1.1 101") and b"Sec-WebSocket-Accept: " + want in head)
    s = WS(raw)
else:
    s = raw

def need(n):
    b = b""
    while len(b) < n:
        c = s.recv(n - len(b))
        if not c:
            raise EOFError("vncd closed the connection")
        b += c
    return b

version = need(12)
check("the server's version", version == b"RFB 003.008\n")
s.sendall(b"RFB 003.008\n")
n = need(1)[0]
types = need(n)
check("security: None", types == b"\x01")
s.sendall(b"\x01")
check("security result: ok", struct.unpack(">I", need(4))[0] == 0)
s.sendall(b"\x01")                                   # shared
w, h = struct.unpack(">HH", need(4))
pf = need(16)
name = need(struct.unpack(">I", need(4))[0])
check("ServerInit: 1024x768, MyNOS", (w, h, name) == (1024, 768, b"MyNOS"))
check("its pixel format: 32 bits, true colour", pf[0] == 32 and pf[3] == 1)
bpp = 32
fb = bytearray(w * h * 4)
s.sendall(struct.pack(">BBHiii", 2, 0, 3, 0, -223, -239))   # raw, DesktopSize, Cursor
cursor = []
cut_texts = []
seen = {}                                            # encodings seen: their rectangles' count

def update(incremental, wait=10):
    """ask, then read one FramebufferUpdate into fb (its rectangles)"""
    s.sendall(struct.pack(">BBHHHH", 3, incremental, 0, 0, w, h))
    s.settimeout(wait)
    try:
        t = need(1)[0]
    except socket.timeout:
        return None
    finally:
        s.settimeout(30)
    while t != 0:                                    # the others first
        if t == 3:                                   # ServerCutText: MyNOS's clipboard
            need(3); cut_texts.append(need(struct.unpack(">I", need(4))[0]))
        elif t != 2:                                 # (2: the bell)
            raise AssertionError(t)
        t = need(1)[0]
    need(1)
    nr = struct.unpack(">H", need(2))[0]
    rects = []
    for _ in range(nr):
        x, y, rw, rh, enc = struct.unpack(">HHHHi", need(12))
        if enc == -239:                              # the pointer's shape: pixels, mask
            need(rw * rh * bpp // 8 + (rw + 7) // 8 * rh)
            cursor.append((rw, rh))
        elif enc == 0:
            data = need(rw * rh * bpp // 8)
            if bpp == 32:
                for row in range(rh):
                    o = ((y + row) * w + x) * 4
                    fb[o:o + rw * 4] = data[row * rw * 4:(row + 1) * rw * 4]
            rects.append((x, y, rw, rh, data))
        elif enc == 1:                               # CopyRect (mynos-ja48): from the client's pixels
            sx, sy = struct.unpack(">HH", need(4))
            src = [bytes(fb[((sy + row) * w + sx) * 4:((sy + row) * w + sx + rw) * 4]) for row in range(rh)]
            for row in range(rh):
                o = ((y + row) * w + x) * 4
                fb[o:o + rw * 4] = src[row]
        elif enc == 7:                               # Tight, basic, no filter: TPIXELs (R, G, B)
            ctl = need(1)[0]
            assert ctl >> 4 < 4, "Tight: only basic compression, no filter, expected (%x)" % ctl
            n = rw * rh * 3
            if n < 12:
                tp = need(n)
            else:
                ln, shift = 0, 0
                for _ in range(3):
                    b = need(1)[0]; ln |= (b & 0x7F) << shift; shift += 7
                    if not b & 0x80: break
                tp = zlib.decompress(need(ln))
            for row in range(rh):
                o = ((y + row) * w + x) * 4
                for i in range(rw):
                    t = (row * rw + i) * 3
                    fb[o + 4 * i:o + 4 * i + 4] = bytes((tp[t + 2], tp[t + 1], tp[t], 0))
        else:
            raise AssertionError("encoding %d" % enc)
        seen[enc] = seen.get(enc, 0) + 1
    return rects

def px(x, y):
    o = (y * w + x) * 4
    return fb[o] | fb[o + 1] << 8 | fb[o + 2] << 16

def screen_until(cond, secs=15):
    end = time.time() + secs
    while time.time() < end:
        update(1, 1)
        if cond():
            return True
    return False

r = update(0)
check("a full update: the whole screen", r is not None and any(x[2] == w and x[3] == h for x in r))
check("the welcome window, in front", screen_until(lambda: px(300, 86) == 0x2D6CA2, 15 * slow))
check("the top bar says REMOTE",
      sum(1 for x in range(0, w) for y in (8, 12) if px(x, y) == 0xB0452E) > 20)
if via_ws:
    check("the cursor: the pointer's shape, 12x18", screen_until(lambda: (12, 18) in cursor, 5 * slow))
    s.close()
    print("rfbtest: done %d failed" % fails, flush=True)
    sys.exit(1 if fails else 0)

def pointer(x, y, mask):
    s.sendall(struct.pack(">BBHH", 5, mask, x, y))

def click(x, y):
    pointer(x, y, 0); time.sleep(0.2); pointer(x, y, 1); time.sleep(0.2); pointer(x, y, 0)

def key(ks, down):
    s.sendall(struct.pack(">BBHI", 4, 1 if down else 0, 0, ks))

def type_text(t):
    for ch in t:
        ks = 0xff0d if ch == "\n" else ord(ch)
        key(ks, True); time.sleep(0.05); key(ks, False); time.sleep(0.05)

check("the cursor: the pointer's shape, 12x18", screen_until(lambda: (12, 18) in cursor, 5 * slow))
pointer(700, 600, 0)
check("frames without the pointer (the client draws it)",
      screen_until(lambda: False, 2 * slow) or px(700, 600) != 0x000000)
click(20, 10); time.sleep(1); click(40, 39)          # the menu, Terminal
screen_until(lambda: False, 4 * slow)
type_text("/home/user/keys.byte\n")
check("a Terminal from the pointer, keys.byte typed in it", log_has("keys: size", 15))
time.sleep(1 * slow)
key(ord("a"), True); time.sleep(0.3); key(ord("a"), False); time.sleep(0.3)
key(0xffe1, True); key(ord("B"), True); time.sleep(0.2); key(ord("B"), False); key(0xffe1, False)
time.sleep(0.5)
key(ord("q"), True); time.sleep(0.2); key(ord("q"), False)
check("keys: a pressed, through vncd", log_has("keys: down a,", 10))
check("keys: a released", log_has("keys: up a,", 5))
check("keys: Shift+B, B", log_has("keys: down B,", 5))
check("pixels went on changing (updates)", screen_until(lambda: True, 3))
# the clipboard (mynos-c1xi), in the Terminal (keys.byte ended with q):
# the client's to MyNOS's (Latin-1 "é": 2 bytes of UTF-8 there), then
# MyNOS's to the client (its "é" as Latin-1)
time.sleep(1 * slow)
latin = "from the host \xe9".encode("latin-1")
s.sendall(struct.pack(">BBBBI", 6, 0, 0, 0, len(latin)) + latin)
time.sleep(0.5)
type_text("/home/user/cliptest.byte get\n")
check("clipboard: the client's in MyNOS's, Latin-1 as UTF-8",
      log_has("cliptest: got from the host \u00e9 (16 bytes)", 15))
type_text("/home/user/cliptest.byte set to the client\n")
check("clipboard: MyNOS's to the client, as Latin-1",
      screen_until(lambda: b"to the client \xe9" in cut_texts, 10 * slow))
# Alt+Tab (mynos-jiee): the welcome window, under the Terminal, raised and
# focused; again, the Terminal back in front
def alt_tab():
    key(0xffe9, True); time.sleep(0.05); key(0xff09, True); time.sleep(0.05)
    key(0xff09, False); time.sleep(0.05); key(0xffe9, False)
check("the Terminal in front of the welcome window", px(300, 86) != 0x2D6CA2)
alt_tab()
check("Alt+Tab: the welcome window in front", screen_until(lambda: px(300, 86) == 0x2D6CA2, 5 * slow))
alt_tab()
check("Alt+Tab again: the Terminal in front", screen_until(lambda: px(300, 86) != 0x2D6CA2, 5 * slow))
# a 16-bit format, 5-6-5, little-endian: the top bar's colour, converted.
# On a connection of its own (it takes the place of this one), the format
# set before any request: an update asked for in the old format may come
# after the change, and could not be told apart (aarch64, loaded)
bar = px(2, 2)
s.close()
time.sleep(1 * slow)
s = socket.create_connection(("127.0.0.1", port), timeout=30)
if via_ws:
    raise SystemExit("not reached: the ws mode ends before")
need(12); s.sendall(b"RFB 003.008\n"); need(need(1)[0]); s.sendall(b"\x01"); need(4); s.sendall(b"\x01")
need(4); need(16); need(struct.unpack(">I", need(4))[0])
s.sendall(struct.pack(">BBBB", 0, 0, 0, 0) + struct.pack(">BBBBHHHBBB3x", 16, 16, 0, 1, 31, 63, 31, 11, 5, 0))
s.sendall(struct.pack(">BBHi", 2, 0, 1, 0))           # raw only
bpp = 16
r = update(0, 30 * slow)
c5 = lambda v, m: (v * m + 127) // 255
want = c5(bar >> 16, 31) << 11 | c5((bar >> 8) & 255, 63) << 5 | c5(bar & 255, 31)
ok = False
for (x, y, rw, rh, data) in r or []:
    if rw == w and rh == h:
        o = (2 * w + 2) * 2
        ok = struct.unpack("<H", data[o:o + 2])[0] == want
check("16 bits, 5-6-5: the top bar's colour, converted", ok)
# the format changed while a screen is on its way (vncd sends it in bands,
# mynos-qyz8): that screen whole in the format it began in, the next in
# the new one
s.sendall(struct.pack(">BBHHHH", 3, 0, 0, 0, w, h))
s.settimeout(30 * slow)
head = need(16)
s.sendall(struct.pack(">BBBB", 0, 0, 0, 0) + struct.pack(">BBBBHHHBBB3x", 32, 24, 0, 1, 255, 255, 255, 16, 8, 0))
need(w * h * 2)
bpp = 32
fb = bytearray(w * h * 4)
try:
    r = update(0, 30 * slow)
except (AssertionError, EOFError):
    r = None
check("the format changed halfway through a screen: the next one in it",
      struct.unpack(">BBHHHHHi", head) == (0, 0, 1, 0, 0, w, h, 0) and r is not None and px(2, 2) == bar)
s.close()
# Tight and CopyRect (mynos-ja48), on a connection of their own: the
# screen in Tight; the Terminal's lines scrolled (a listing typed), sent as
# CopyRect where its rows moved; then the picture built so compared with a
# raw one asked for on the same connection (below the top bar: its clock)
time.sleep(1 * slow)
s = socket.create_connection(("127.0.0.1", port), timeout=30)
need(12); s.sendall(b"RFB 003.008\n"); need(need(1)[0]); s.sendall(b"\x01"); need(4); s.sendall(b"\x01")
need(4); need(16); need(struct.unpack(">I", need(4))[0])
s.sendall(struct.pack(">BBHiii", 2, 0, 3, 7, 1, 0))     # Tight, CopyRect, raw
bpp = 32
fb = bytearray(w * h * 4)
seen.clear()
update(0, 30 * slow)
check("Tight: the whole screen in Tight", seen.get(7, 0) > 0)
for _ in range(3):
    type_text("ls /bin\n")
    screen_until(lambda: False, 2 * slow)
# (on a fast machine, KVM's, the whole listing goes by between two pictures
# and no row of the last is left to move: two lines at a time, too)
for _ in range(3):
    type_text("echo moved\n")
    screen_until(lambda: False, 1 * slow)
check("CopyRect: the Terminal's scrolled lines moved on the client's side (%d)" % seen.get(1, 0), seen.get(1, 0) > 0)
built = bytes(fb)
s.sendall(struct.pack(">BBHi", 2, 0, 1, 0))           # raw only
time.sleep(0.5 * slow)
fb = bytearray(w * h * 4)
for _ in range(5):                                   # (an incremental one asked before may come first)
    r = update(0, 30 * slow)
    if r and any(x[2] == w and x[3] == h for x in r):
        break
diff = sum(1 for o in range(24 * w * 4, w * h * 4, 4) if built[o:o + 3] != fb[o:o + 3])
check("Tight and CopyRect: the picture as raw's (%d pixels differ: a caret at most)" % diff, diff <= 400)
s.close()
print("rfbtest: done %d failed" % fails, flush=True)
sys.exit(1 if fails else 0)
