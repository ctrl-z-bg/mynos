#!/usr/bin/env python3
"""calls.py: the microphone and the camera follow who is at the screen
(mynos-t6ra.4): a recording ends when another user has it; a call sends silence
and no picture until its user is back; the camera refused both ways. The
microphone and the camera are the tests' (tests/sound/tonemic, 440 Hz;
tests/camera/testcam), services as uaudiod and uvcd are; uvcd's own check needs
a real camera. The call is a page's with itself (loop.html), in Ariadne.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *
import http.server, tarfile, threading

said = []                                               # (when, what the page said)
class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        b = open("tests/users/loop.html", "rb").read(); self.send_response(200)
        self.send_header("Content-Type", "text/html"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_POST(self):
        said.append((time.time(), self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()))
        self.send_response(204); self.end_headers()
    def log_message(self, *a): pass
web = 47350 + port - 47260
srv = http.server.ThreadingHTTPServer(("127.0.0.1", web), Page); threading.Thread(target=srv.serve_forever, daemon=True).start()

with tarfile.open(sorted(glob.glob("tmp/packages/packages/ariadne-*.tar"))[-1]) as t:
    for f in t.getmembers():
        if os.path.basename(f.name) == "ariadne.byte": open(D + "/ariadne.byte", "wb").write(t.extractfile(f).read())
m = Machine(disk({"local/bin/ariadne.byte": Path(D + "/ariadne.byte"), "local/pkg/tonemic/tonemic": Path("tests/sound/tonemic"), "local/pkg/testcam/testcam": Path("tests/camera/testcam"),
                  "local/pkg/services/tonemic.rc": "start /usr/local/pkg/tonemic/tonemic\n", "local/pkg/services/testcam.rc": "start /usr/local/pkg/testcam/testcam\n"},
                 ("local/pkg/tonemic", "local/pkg/testcam")), 6, mem=1024)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 40)
ok, t = answers("ale", "alepass1")
m.keys("gui\\n"); time.sleep(20 * slow)
def tried(user, pw, what):
    c, t = ssh(user, pw, "ocamlrun /usr/local/bin/tries.byte"); r = re.search(r"^tries: %s: (.*)$" % what, t, re.M); return r.group(1) if r else t[-300:]
def to_ale(): m.keys("{ctrl-alt-home}"); time.sleep(2 * slow); m.keys("{down}alepass1\\n"); time.sleep(6 * slow)
def to_first(): m.keys("{ctrl-alt-home}"); time.sleep(2 * slow); m.keys("{up}cespass1\\n"); time.sleep(4 * slow)

# a recording, running: its program waiting in a read as it ends, or busy between two
def recording(pause):
    got = []
    th = threading.Thread(target=lambda: got.append(ssh("user", "cespass1", "ocamlrun /usr/local/bin/rec.byte %d%s" % (30 * slow, pause), 70)[1])); th.start()
    time.sleep(5 * slow); a = tried("user", "cespass1", "camera"), tried("ale", "alepass1", "camera")
    to_ale(); b = tried("user", "cespass1", "camera"), tried("ale", "alepass1", "camera"); th.join()
    r = re.search(r"rec: (\d+) frames, ended: (.*)", got[0])
    return r and int(r.group(1)) > (4800 if pause else 48000) and "another user has the screen" in r.group(2), got[0], a, b
r, t, a, b = recording(" 1")
say("a recording ends when another user has the screen, its program busy", r, t)
to_first(); r, t, a, b = recording("")
say("and waiting", r, t)
say("the camera is for who sits there, both ways", a == ("ok", "denied") and b == ("denied", "ok"), repr((a, b)))
c, t = ssh("ale", "alepass1", "ocamlrun /usr/local/bin/rec.byte 3")
say("and she may record", "ended: nobody" in t, t)
to_first()
c, t = ssh("user", "cespass1", "ocamlrun /usr/local/bin/rec.byte again 200")
say("the microphone given back and asked for at once, 200 times", "200 heard" in t, t)

# a call
ssh("user", "cespass1", "ARIADNE_AUTOPLAY=1 ARIADNE_TRUSTWORTHY=http://10.0.2.2:%d ocamlrun /usr/local/bin/ariadne.byte http://10.0.2.2:%d/ > /dev/null & sleep 1" % (web, web))
def strip():
    """the bar that asks: the left end of Allow, found by its colour"""
    w, h, px = shot(m, "ask")
    for y in range(h - 1, 24, -3):
        xs = [x for x in range(0, w, 4) if px[(y * w + x) * 3:(y * w + x) * 3 + 3] == b"\xff\xe0\xb2"]
        if len(xs) > 40: return max(xs), y
for i in range(30):
    bar = strip()
    if bar: break
    time.sleep(2)
if bar:
    # (from the screen's middle, where the pointer is: Allow is 136 left of the window's right edge)
    x, y = 512, 384; tx, ty = bar[0] - 136, bar[1] - 10
    cmds = []
    while (x, y) != (tx, ty):
        dx, dy = max(-40, min(40, tx - x)), max(-40, min(40, ty - y)); x += dx; y += dy; cmds.append("mouse_move %d %d" % (dx, dy))
    for c in cmds + ["mouse_button 1", "mouse_button 0"]: run("socat", "-", "UNIX-CONNECT:" + m.mon, input=(c + "\n").encode()); time.sleep(0.15)
    time.sleep(2); shot(m, "allowed")
def second(s=6):
    """what was heard, and the pictures sent, over the last s seconds"""
    time.sleep(s * slow); l = [(float(w[1]), int(w[2]), float(w[3]), int(w[4])) for when, x in said for w in [x.split()] if w[0] == "t" and when > time.time() - s * slow]
    return (max(x[0] for x in l), l[-1][1] - l[0][1], max(x[2] for x in l), l[-1][3] - l[0][3]) if len(l) > 1 else None
end = time.time() + 60 * slow
while time.time() < end and not any("t " == x[:2] and float(x.split()[1]) > 0.01 and int(x.split()[2]) > 5 for w, x in said): time.sleep(1)
on = second(); more = repr((on, bar, [x for w, x in said][:8]))
say("the page itself: hears the microphone, shows the camera", on and on[2] > 0.01 and on[3] > 5, more)
say("a call: heard and seen", on and on[0] > 0.01 and on[1] > 5, more)
m.keys("{ctrl-alt-right}"); time.sleep(4 * slow); hidden = second()
say("its window on another workspace: still heard and seen", hidden and hidden[0] > 0.01 and hidden[1] > 5, repr(hidden))
m.keys("{ctrl-alt-left}"); time.sleep(2 * slow); to_ale(); time.sleep(3 * slow); off = second()
say("another user at the screen: silence, and no picture sent", off and off[0] < 0.002 and off[1] == 0, repr(off))
say("nor does the page hear or see", off and off[2] < 0.002 and off[3] == 0, repr(off))
c, t = ssh("ale", "alepass1", "ocamlrun /usr/local/bin/rec.byte 3")
say("and the microphone is hers meanwhile", "ended: nobody" in t, t)
to_first(); time.sleep(4 * slow); again = second()
say("its user back: heard and seen again", again and again[0] > 0.01 and again[1] > 5 and again[2] > 0.01 and again[3] > 5, repr(again))
finish(m)
