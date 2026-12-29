#!/usr/bin/env python3
"""switches.py: the drivers' switches (mynos-t6ra.14, doc/decisions/users.md): in
/etc/drivers, first; in the first user's home as before, second, and said in the
log; an administrator's to change.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *
m = Machine(disk({"etc/drivers/onlynew": "on\n", "home/user/onlyold": "  off now\n", "etc/drivers/both": "new\n", "home/user/both": "old\n",
                  "etc/drivers/empty": "", "etc/drivers/long": "abcdefghijkl\n", "home/user/nowinplanes": "", "home/user/clips/a.mp4": "x", "etc/drivers/afolder/x": "", "local/bin/switches": Path("tests/users/switches")}, ["etc/drivers", "etc/drivers/afolder", "home/user/clips"]), 1)
t = m.type("switches onlynew onlyold both empty long nothere nowinplanes clips afolder")
def at(name, place, word): return re.search(r"^switch %s: %s \[%s\]$" % (name, place, word), t, re.M) is not None
say("one in /etc/drivers, its word", at("onlynew", "/etc/drivers/onlynew", "on"), t)
say("one in its old place, its first word", at("onlyold", "/home/user/onlyold", "off"), t)
say("of two, the one in /etc/drivers", at("both", "/etc/drivers/both", "new"), t)
say("a folder of the name is none, in either place (round 29c's /home/user/uvd)", at("clips", "none", "") and at("afolder", "none", ""), t)
say("empty; none; a word too long is cut", at("empty", "/etc/drivers/empty", "") and at("nothere", "none", "") and at("long", "/etc/drivers/long", "abcdefg") and "FAIL" not in t, t)
said = m.type("log") + m.said()
say("the old place is said, once, and only that", len(set(re.findall(r"/home/user/onlyold: a driver's switch in its old place: move it to /etc/drivers/onlyold", said))) == 1
    and "/etc/drivers/onlynew: a driver" not in said and "/home/user/both: a driver" not in said, said[-900:])
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40); answers("ale", "alepass1")
c, t = ssh("ale", "alepass1", "echo x > /etc/drivers/hers; rm /etc/drivers/onlynew; echo x > /home/user/hersold; switches hers onlynew; ls /etc/drivers; echo end")
say("who is no administrator changes none", at("onlynew", "/etc/drivers/onlynew", "on") and at("hers", "none", "") and "end" in t, t)
t = m.type("switches hersold; echo 1 > /etc/drivers/mine; switches mine; rm /etc/drivers/mine; switches mine")
say("nor with a file in her own home; an administrator does", at("hersold", "none", "") and at("mine", "/etc/drivers/mine", "1") and at("mine", "none", ""), t)
finish(m)
