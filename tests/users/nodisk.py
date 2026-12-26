#!/usr/bin/env python3
"""nodisk.py: a machine whose disk is not there (mynos-t6ra): the console's shell
is the first user's all the same, and stays. (userd's list of the users waited
for the disk's secrets, consoled for userd: the shell was refused its console,
ended, and was started again without end.)
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *
img = D + "/empty.img"; open(img, "wb").write(b"\0" * 1048576)
m = Machine(img, 1)
t = m.type("cat /proc/self/status; sudo ls")
say("without a disk: a shell, the first user's, that stays", m.up and re.search(r"^Uid:\s1000", t, re.M) and m.said().count("started sh.byte") == 1, m.said())
finish(m)
