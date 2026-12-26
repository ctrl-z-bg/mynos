#!/usr/bin/env python3
"""lock.py: who comes back after the screensaver gives the password
(mynos-t6ra.4): nothing is asked where there is none; the key that wakes the
screen is not part of it; another user's desktop left alone goes to the gate.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *

m = Machine(disk(), 5)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40)
ok, t = answers("old", "0ldpass")                       # (the first user, who has no password yet)
m.keys("gui\\n"); time.sleep(20 * slow); one = shot(m, "one")
c, t = ssh("old", "0ldpass", "screensaver %g 5; echo end" % (0.1 * slow))   # (six seconds, as slow as the machine)
time.sleep(12 * slow); dark = shot(m, "dark"); m.keys("x"); time.sleep(3 * slow); woken = shot(m, "woken")
say("without a password: the Labyrinth, a key, the desktop", differ(one, dark) > 500 and not at_gate(woken) and differ(one, woken) < 60, "%d %d" % (differ(one, dark), differ(one, woken)))
p = subprocess.Popen(["ssh", *OPTS, "-tt", "-p", str(port), "old@127.0.0.1"], env=env("0ldpass"), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
time.sleep(4 * slow)
for l in (b"user password\r", b"cespass1\r", b"cespass1\r", b"exit\r"): p.stdin.write(l); p.stdin.flush(); time.sleep(3 * slow)
p.stdin.close(); p.wait()
m.keys("{shift}"); time.sleep(24 * slow)                # (displayd looks at the users every 15 s; six seconds idle)
again = shot(m, "again"); m.keys("x"); time.sleep(3 * slow); g = shot(m, "gate")
say("with one: a key finds the gate", differ(one, again) > 500 and not at_gate(again) and at_gate(g), "%d" % differ(one, again))
m.keys("cespass1\\n"); time.sleep(4 * slow); back = shot(m, "back")
say("the password alone opens it, and the Labyrinth has gone", not at_gate(back) and differ(one, back) < 60, "%d" % differ(one, back))
time.sleep(10 * slow); asleep = not at_gate(shot(m, "asleep")) and differ(one, shot(m, "asleep")) > 500
m.keys("{shift}"); time.sleep(2 * slow); say("Shift alone finds it too", asleep and at_gate(shot(m, "shift")))
m.keys("cespass1\\n"); time.sleep(3 * slow); say("(and the password opens it)", not at_gate(shot(m, "in")))
time.sleep(10 * slow); asleep = differ(one, shot(m, "asleep")) > 500 and not at_gate(shot(m, "asleep"))
run("socat", "-", "UNIX-CONNECT:" + m.mon, input=b"mouse_move 30 0\n"); time.sleep(2 * slow)
say("the pointer moved too", asleep and at_gate(shot(m, "moved")))
m.keys("{down}alepass1\\n"); time.sleep(5 * slow); time.sleep(3 * slow)
c, t = ssh("ale", "alepass1", "ps"); hers = t.count("displayd") == 2
time.sleep(14 * slow)
say("ale's desktop left alone goes to the gate", hers and at_gate(shot(m, "alone")), t)
c, t = ssh("user", "cespass1", "screensaver off; echo end")
m.keys("{up}cespass1\\n"); time.sleep(12 * slow)
say("off: neither", not at_gate(shot(m, "off")) and differ(one, shot(m, "off2")) < 60)
finish(m)
