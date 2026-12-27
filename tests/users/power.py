#!/usr/bin/env python3
"""power.py: the machine turned off by a user who is no administrator
(mynos-6f9x, doc/decisions/users.md): from the menu at once if nobody else is
in; else a window, which takes an administrator's password; by ssh an
administrator is asked, as before; in a fence, never.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *
import threading

img = disk(); m = Machine(img, 1)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 40)
answers("ale", "alepass1")
P = "ocamlrun /usr/local/bin/whois.byte"
def off(m, s=40):
    """whether the machine turns itself off"""
    try: m.q.wait(s * slow); return True
    except subprocess.TimeoutExpired: return False
def alive(m): return m.q.poll() is None
def hers(word): return ssh("ale", "alepass1", word)[1]

# ---- by ssh ----
t = hers(P)
say("the console's shell alone is nobody; by ssh not at once", "at once false; in: ;" in t and "administrators: user." in t, t)
c, t = ssh("ale", "alepass1", "shutdown", 12); time.sleep(slow)
say("by ssh, alone: an administrator is asked, as before", "An administrator is asked" in t and alive(m) and "shutting down" not in m.said(), t)
t = hers(P + " ale alepass1") + hers(P + " user alepass1") + hers(P + " nobody x")
say("her own password, a wrong one, a name that is not there: no",
    "ale is not an administrator" in t and "denied: wrong password" in t and "nobody is not" in t and "allowed" not in t and alive(m), t)
F = "ns -p task-offline PROJECT=/home/ale SERVICES=power "
t = hers(F + P + "; " + F + P + " user cespass1; echo end")
say("in a fence: neither, with the right password too", "at once false; in: ; administrators: ." in t and "not from a fence" in t and "allowed" not in t and alive(m), t)
th = threading.Thread(target=lambda: ssh("user", "cespass1", "sleep %d" % (14 * slow))); th.start(); time.sleep(5 * slow)
t = hers(P); th.join(); time.sleep(slow); u = hers(P)
say("the first user by ssh is in, and no more when gone", "in: user (a shell);" in t and "in: ;" in u, t + u)

# ---- at the console ----
m.keys("su ale\\n"); time.sleep(2 * slow); m.keys("alepass1\\n"); time.sleep(3 * slow)
t = m.type(P)
say("at the console, by su, nobody else in: at once", "at once true; in: ;" in t, t)
th = threading.Thread(target=lambda: ssh("user", "cespass1", "sleep %d" % (12 * slow))); th.start(); time.sleep(5 * slow)
t = m.type(P); th.join()
say("not while the first user is in by ssh", "at once false; in: user" in t, t)
m.keys("exit\\n"); time.sleep(2 * slow)

# ---- at the screen ----
def gate(): m.keys("{ctrl-alt-home}"); time.sleep(2 * slow)
def desktop():
    m.keys("gui\\n"); time.sleep(20 * slow)           # (displayd counts the users every 15 s)
    gate(); m.keys("{down}alepass1\\n"); time.sleep(14 * slow)
def pointer(x, y):
    todo = ["mouse_move -40 -40"] * 60
    while x or y: dx, dy = min(8, x), min(8, y); x -= dx; y -= dy; todo.append("mouse_move %d %d" % (dx, dy))
    for c in todo + ["mouse_button 1", "mouse_button 0"]: run("socat", "-", "UNIX-CONNECT:" + m.mon, input=(c + "\n").encode()); time.sleep(0.02)
items = re.findall(r"^  \{ (.*?) *(?:,|\})", open("services/display/displayd.c").read().split("static const struct menu_item menu[] = {")[1].split("};")[0], re.M)
def menu(label):
    pointer(20, 10); time.sleep(1 * slow); pointer(40, 24 + 4 + items.index('"%s"' % label) * 22 + 11); time.sleep(5 * slow)
desktop()
t = hers(P)
say("her desktop at the screen, the first user's with nothing opened: at once", "at once true; in: ;" in t, t + m.said()[-600:])
c, t = ssh("user", "cespass1", "ocamlrun /bin/clock.byte > /dev/null 2>&1 & sleep 4; echo end")
t = hers(P)
say("not with a window opened in it", re.search(r"at once false; in: user \(clock\); administrators: user\.", t), t)
before = shot(m, "before"); menu("Shut down"); w = shot(m, "window"); t = hers("ps")
say("Shut down in her menu: a window, on her desktop", differ(before, w) > 200 and "turnoff" in t and alive(m), str(differ(before, w)) + t)
m.keys("wrongpass\\n"); time.sleep(4 * slow); x = shot(m, "wrong"); t = hers("ps")
say("a wrong password: it says so, and nothing happens", differ(w, x) > 5 and "turnoff" in t and alive(m) and "wrong password for user" in m.said() + ssh("user", "cespass1", "log")[1], str(differ(w, x)) + t)
m.keys("{esc}"); time.sleep(2 * slow); t = hers("ps")
say("given up: the window goes, and nothing happens", "turnoff" not in t and differ(before, shot(m, "after")) < 60 and alive(m), t)
menu("Shut down"); m.keys("cespass1\\n")
say("an administrator's password: the machine turns off", off(m) and "turning the machine off" in m.said(), m.said()[-600:]); m.end()

m = Machine(img, 2); answers("ale", "alepass1"); desktop(); menu("Reboot")
say("nobody else in: Reboot in her menu, at once", m.wait("MyNOS: restarting", 30), m.said()[-600:]); m.end()
m = Machine(img, 3); m.keys("su ale\\n"); time.sleep(2 * slow); m.keys("alepass1\\n"); time.sleep(3 * slow); m.keys("shutdown\\n")
say("and shutdown at the console", off(m) and "An administrator" not in m.said(), m.said()[-600:])
finish(m)
