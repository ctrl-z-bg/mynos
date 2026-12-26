#!/usr/bin/env python3
"""first.py: the first user's name (mynos-t6ra, doc/decisions/users.md): asked at
the first start of a disk that says so, once; taken from the disk without a
question where it is there.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *
img = disk({"etc/firstuser": "ask\n"})
m = Machine(img, 1, prompt=r"Your name here")
say("asked at the first start", m.up, m.said())
m.keys("Cesare!\\n"); again = m.wait(r"invalid[\s\S]*Your name here", 20); m.keys("cesare\\n"); m.wait("Password for cesare", 20); time.sleep(0.5 * slow)
m.keys("cespass1\\n"); m.wait("Again. Password", 20); time.sleep(0.5 * slow); m.keys("cespass1\\n")
say("a name that will not do is asked again; then a shell", again and m.wait("You are cesare", 30) and m.wait("mynos:/", 30), m.said())
time.sleep(slow); t = m.type("cat /proc/self/status mine.txt; user")
say("the same user, with that name", re.search(r"^Uid:\s1000", t, re.M) and "cesare's own" in t and re.search(r"^cesare +1000 +/home/user +admin,shared", t, re.M), t)
say("who enters by ssh with it", answers("cesare", "cespass1")[0])
time.sleep(4 * slow); m.type("ls > /dev/null"); time.sleep(3 * slow); m.end()
m = Machine(img, 2); t = m.type("user")
say("never asked again", m.up and "Your name here" not in m.said() and "cesare" in t, m.said()); m.end()
m = Machine(disk({"etc/firstuser": "anna\n"}), 3); t = m.type("user; ls /etc")
say("a name on the disk: no question", m.up and "Your name here" not in m.said() and re.search(r"^anna +1000", t, re.M) and "firstuser" not in t, t)
finish(m)
