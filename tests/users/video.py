#!/usr/bin/env python3
"""video.py: a video at another user's desktop on the display controller's
layers (mynos-t6ra.9, doc/decisions/users.md): the layer is the main displayd's, the
holes ale's displayd's. No controller here: /etc/drivers/testlayers has the main
displayd show a layer as a colour, ff00fe. The window and its layer are of a program
of ale's; the pictures come from another's, as mediad's do.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *

H = {"cesare": "$2b$10$TndZ3xxqRUPjLN6CxC78t.pyNbb2t3m3684ZKrWQyizZ9GUyYjRJy", "ale": "$2b$10$E7xDs96WRU4XmNb1QY0aj.blfl74Xz2F8tATruV4WiGzDjSk.mq9."}
m = Machine(disk({"etc/users": "cesare 1000 /home/user admin,shared\nale 1001 /home/ale shared\nnext 1002\n", "etc/secrets/users": "".join("%s %s\n" % x for x in H.items()),
                  "etc/drivers/testlayers": "", "local/bin/vlayer": Path("tests/vlayer/vlayer")}, ["home/ale", "etc/drivers"]), 5)
answers("ale", "ale-demo")
m.keys("gui\\n"); time.sleep(20 * slow)
def key(a): p = a[2]; return sum(1 for i in range(0, len(p), 3 * 5) if p[i:i + 3] == b"\xff\x00\xfe") * 5
def gate(who): m.keys("{ctrl-alt-home}"); time.sleep(2 * slow); m.keys(who); time.sleep(8 * slow)
ALE, CESARE = "{down}ale-demo\\n", "{up}cesare-demo\\n"
c, t = ssh("cesare", "cesare-demo", "/usr/local/bin/vlayer 1; echo end")
say("the first user's own video has a layer", "30 pictures shown" in t, t + m.said()[-500:])
gate(ALE); quiet = shot(m, "quiet")
hold = subprocess.Popen(["ssh", *OPTS, "-p", str(port), "ale@127.0.0.1", "/usr/local/bin/vlayer hold %d" % (150 * slow)], env=env("ale-demo"), stdin=subprocess.DEVNULL, stdout=open(D + "/hold", "wb"), stderr=subprocess.STDOUT, start_new_session=True)
token = None
for i in range(40 * slow):
    r = re.search(r"token (\d+)", open(D + "/hold").read()); time.sleep(0.5)
    if r: token = r.group(1); break
say("a program of ale's at her desktop has one too", token, open(D + "/hold").read() + m.said()[-900:])
feed = subprocess.Popen(["ssh", *OPTS, "-p", str(port), "cesare@127.0.0.1", "/usr/local/bin/vlayer feed %s %d" % (token, 120 * slow)], env=env("cesare-demo"), stdin=subprocess.DEVNULL, stdout=open(D + "/feed", "wb"), stderr=subprocess.STDOUT, start_new_session=True)
time.sleep(5 * slow); a = shot(m, "video"); n = key(a)
say("its pictures are shown by the controller, at the window's place", key(quiet) == 0 and 0.9 * 720 * 405 < n < 1.02 * 720 * 405, "%d of %d\n%s" % (n, 720 * 405, open(D + "/feed").read() + m.said()[-700:]))
# its window dragged about by its title, the screen seen meanwhile: the video always
# all there (her picture was read half composed: blocks of it flashed on Cesare's Pi 500)
w, h, px = a; on = [i // 3 for i in range(0, len(px), 3 * 7) if px[i:i + 3] == b"\xff\x00\xfe"]
left, top = min(i % w for i in on), min(i // w for i in on)
def mon(*cs):
    for c in cs: run("socat", "-", "UNIX-CONNECT:" + m.mon, input=(c + "\n").encode())
mon(*["mouse_move -40 -40"] * 60); x, y = left + 60, top - 38    # (vlayer.c: 27 rows of the window over its video)
while x or y: dx, dy = min(8, x), min(8, y); x -= dx; y -= dy; mon("mouse_move %d %d" % (dx, dy))
mon("mouse_button 1")
going = [True]
def about():
    k = 0
    while going[0]: mon("mouse_move %d %d" % ((6, 3) if k // 12 % 2 == 0 else (-6, -3))); k += 1
import threading
th = threading.Thread(target=about); th.start(); time.sleep(1); seen = []; where = set()
for i in range(16):
    b = shot(m, "drag"); seen.append(key(b)); where.add(next((j for j in range(0, len(b[2]), 3 * 7) if b[2][j:j + 3] == b"\xff\x00\xfe"), None))
going[0] = False; th.join(); mon("mouse_button 0"); time.sleep(2 * slow)
say("its window dragged about: the video always whole", len(where) > 2 and min(seen) > 0.98 * n, "%d places, %d of %d; %s" % (len(where), min(seen), n, seen))
a = shot(m, "video2"); n = key(a)
c, t = ssh("ale", "ale-demo", "ocamlrun /bin/clock.byte > /dev/null & sleep 5; echo end")
k = key(shot(m, "clock"))
say("a window of hers over it covers it", n / 4 < k < n - 5000, "%d, then %d" % (n, k))
gate(CESARE)
say("the first user at the screen: no video of hers", key(shot(m, "away")) == 0)
gate(ALE); k2 = key(shot(m, "again"))
say("and hers again as she left it", abs(k2 - k) < 3000, "%d, then %d" % (k, k2))
c, t = ssh("ale", "ale-demo", "ps"); pids = re.findall(r"^ *(\d+)\b.*\bvlayer\b", t, re.M)
c, t2 = ssh("ale", "ale-demo", "".join("kill %s; " % p for p in pids) + "sleep 2; echo end")
say("the program ended: no layer left", key(shot(m, "ended")) == 0, t + t2)
c, t = ssh("cesare", "cesare-demo", "/usr/local/bin/vlayer feed %s 1; echo end" % token)
say("and its token is worth nothing", "no layer" in t, t)
for p in (hold, feed):
    try: os.killpg(p.pid, signal.SIGKILL)
    except ProcessLookupError: pass
finish(m)
