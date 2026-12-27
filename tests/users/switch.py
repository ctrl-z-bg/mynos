#!/usr/bin/env python3
"""switch.py: two people at one screen (mynos-t6ra.4, doc/decisions/users.md): the
gate (Ctrl-Alt-Home), another user's desktop on the whole screen, back again;
each as it was left; nobody without a password; the first user's viewer sees
nothing meanwhile.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *
import threading

m = Machine(disk(), 4)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 40)
ok, t = answers("ale", "alepass1")
m.keys("gui\\n"); time.sleep(20 * slow)                 # (displayd counts the users every 15 s)
def shot(name):
    f = "%s/%s.ppm" % (D, name)
    run("socat", "-", "UNIX-CONNECT:" + m.mon, input=("screendump %s\n" % f).encode()); time.sleep(1)
    b = open(f, "rb").read(); w, h = map(int, b.split(b"\n", 2)[1].split()); return w, h, b.split(b"\n", 3)[3]
def differ(a, b): return sum(1 for i in range(a[0] * 3 * 24, min(len(a[2]), len(b[2])), 3 * 53) if a[2][i:i + 3] != b[2][i:i + 3])
def at(a, x, y): i = (y * a[0] + x) * 3; return a[2][i:i + 3].hex()
GATE = "14283c"
def gate(): m.keys("{ctrl-alt-home}"); time.sleep(2 * slow)
one = shot("one")
say("the first user's desktop", at(one, 5, 700) != GATE and differ(one, one) == 0)
gate(); g = shot("gate")
say("Ctrl-Alt-Home: the gate, and no window", at(g, 5, 700) == GATE and at(g, 1000, 40) == GATE)
m.keys("{down}wrongpass\\n"); time.sleep(4 * slow)
say("a wrong password: still the gate", at(shot("wrong"), 5, 700) == GATE)
c, t = ssh("user", "cespass1", "screenshot /tmp/s.png; gui stop; ocamlrun /bin/clock.byte > /dev/null & sleep 3; echo end")
say("the first user's programs do not change it", at(shot("still"), 5, 700) == GATE and "end" in t, t)
m.keys("alepass1\\n"); time.sleep(14 * slow); hers = shot("hers")
c, t = ssh("ale", "alepass1", "ps")
say("ale's password: her desktop on the screen", at(hers, 5, 700) != GATE and t.count("displayd") == 2, "%d\n%s\n%s" % (differ(one, hers), t, m.said()[-900:]))
c, t = ssh("ale", "alepass1", "ocamlrun /bin/clock.byte > /dev/null & sleep 5; echo end")
two = shot("two")
say("a program of hers opens there", differ(hers, two) > 100, str(differ(hers, two)))
c, t = ssh("user", "cespass1", "ocamlrun /bin/terminal.byte > /dev/null & sleep 4; echo end")
say("one of the first user's does not", differ(two, shot("quiet")) < 60)
# (the gate offers who was at the screen: up, the first)
gate(); m.keys("{up}cespass1\\n"); time.sleep(5 * slow); back = shot("back")
say("the first user's password: that desktop again, with what was opened meanwhile", at(back, 5, 700) == at(one, 5, 700) and differ(back, two) > 100)
gate(); m.keys("{down}alepass1\\n"); time.sleep(5 * slow)
say("and hers, as she left it", differ(two, shot("again")) < 60, str(differ(two, shot("again2"))))
# (her menu has Switch user too, its last: Cesare on the Pi 500, 2026-12-27)
def pointer(x, y):
    todo = ["mouse_move -40 -40"] * 60
    while x or y: dx, dy = min(8, x), min(8, y); x -= dx; y -= dy; todo.append("mouse_move %d %d" % (dx, dy))
    for c in todo + ["mouse_button 1", "mouse_button 0"]: run("socat", "-", "UNIX-CONNECT:" + m.mon, input=(c + "\n").encode()); time.sleep(0.02)
items = open("services/display/displayd.c").read().split("static const struct menu_item menu[] = {")[1].split("};")[0]
last = len(re.findall(r"^  \{ ", items, re.M)) - 1
pointer(20, 10); time.sleep(1 * slow); pointer(40, 24 + 4 + last * 22 + 11); time.sleep(3 * slow)
say("Switch user in her menu: the gate", at(shot("hermenu"), 5, 700) == GATE)
m.keys("alepass1\\n"); time.sleep(5 * slow)
say("and her desktop again, with her password", at(shot("hers3"), 5, 700) == at(hers, 5, 700))
m.keys("{ctrl-alt-end}"); time.sleep(5 * slow)
c, t = ssh("ale", "alepass1", "ps")
say("her session ended by her key: the gate; the first user's goes on", at(shot("ended"), 5, 700) == GATE and t.count("displayd") == 1 and " gui " in t, t)
m.keys("cespass1\\n"); time.sleep(4 * slow)               # (hers has gone: the first is offered)
c, t = ssh("ale", "alepass1", "gui; sleep 1; echo end", 60)
gate(); m.keys("{down}alepass1\\n"); time.sleep(10 * slow)
c, t = ssh("ale", "alepass1", "ps")
say("a desktop begun by ssh is the one shown", at(shot("same"), 5, 700) != GATE and t.count("displayd") == 2, t + m.said()[-600:])
gate(); m.keys("{up}cespass1\\n"); time.sleep(4 * slow)
say("back once more", at(shot("last"), 5, 700) == at(one, 5, 700))

# ---- the keys: whose they are, while a program of the first user's asks consoled for them ----
def listens(how, do):
    got = []
    th = threading.Thread(target=lambda: got.append(ssh("user", "cespass1", "ocamlrun /usr/local/bin/keys.byte %d %s" % (14 * slow, how), 60))); th.start()
    time.sleep(4 * slow); do(); th.join(); return got[0][1]
def microphone(user, pw):
    c, t = ssh(user, pw, "ocamlrun /usr/local/bin/tries.byte"); r = re.search(r"^tries: microphone: (.*)$", t, re.M); return r.group(1) if r else t[-300:]
a, b = microphone("user", "cespass1"), microphone("ale", "alepass1")
gate(); m.keys("{down}alepass1\\n"); time.sleep(6 * slow); c, d = microphone("user", "cespass1"), microphone("ale", "alepass1")
say("the microphone is for who sits there", a == d == "no microphone" and b == c == "denied", repr((a, b, c, d)))
gate(); m.keys("{up}cespass1\\n"); time.sleep(4 * slow)
for how in ("mode", "read", "front"):
    gate()
    t = listens(how, lambda: (m.keys("{down}alepass1\\n"), time.sleep(5 * slow)))
    a = shot("k-" + how)
    say("the password at the gate is not for the first user's programs (%s)" % how, "keys: " in t and not re.search("[a-z]lepas|epass|pass1", t), t)
    say("and lets ale in", at(a, 5, 700) not in (GATE,) and differ(a, back) > 100)
    t = listens(how, lambda: m.keys("typedbyale\\n"))
    say("nor what she types at her desktop (%s)" % how, "keys: " in t and not re.search("typed|edby|byale", t), t)
    gate(); m.keys("{up}cespass1\\n"); time.sleep(4 * slow)
    say("the screen goes back to the first user", at(shot("kb-" + how), 5, 700) == at(one, 5, 700))
# the session's end, by its key: the console's shell has its keys again
m.keys("{ctrl-alt-end}"); time.sleep(4 * slow)
t = m.type("echo shell-$((20 + 3))")
say("the session ended: the text console's shell reads its keys", "shell-23" in t and m.said().count("started sh.byte") == 1, t)
finish(m)
