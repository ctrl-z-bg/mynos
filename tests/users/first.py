#!/usr/bin/env python3
"""first.py: the first user's name (mynos-t6ra, doc/decisions/users.md): asked at
the first start of a disk that says so, once; taken from the disk without a
question where it is there.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *
with tarfile.open(sorted(glob.glob("tmp/packages/packages/ariadne-*.tar"))[-1]) as t:
    for f in t.getmembers():
        if os.path.basename(f.name) == "ariadne.byte": open(D + "/ariadne.byte", "wb").write(t.extractfile(f).read())
img = disk({"etc/firstuser": "ask\n", "local/bin/ariadne.byte": Path(D + "/ariadne.byte")})
m = Machine(img, 1, prompt=r"Your name here")
say("asked at the first start", m.up, m.said())
m.keys("Cesare!\\n"); again = m.wait(r"invalid[\s\S]*Your name here", 20); m.keys("cesare\\n"); m.wait("Password for cesare", 20); time.sleep(0.5 * slow)
m.keys("cespass1\\n"); m.wait("Again. Password", 20); time.sleep(0.5 * slow); m.keys("cespass1\\n")
say("a name that will not do is asked again; then a shell", again and m.wait("You are cesare", 30) and m.wait("mynos:/", 30), m.said())
time.sleep(slow); t = m.type("cat /proc/self/status mine.txt; user")
say("the same user, with that name", re.search(r"^Uid:\s1000", t, re.M) and "cesare's own" in t and re.search(r"^cesare +1000 +/home/cesare +admin,shared", t, re.M), t)
t = m.type("pwd; echo $HOME; ls /home; cat /home/user/mine.txt; echo by-the-old-name > /home/user/old.txt; cat /home/cesare/old.txt")
say("the home has the name; /home/user is a second name of it, and not in a listing",
    t.count("/home/cesare") >= 2 and "cesare's own" in t and re.search(r"^by-the-old-name", t, re.M) and not re.search(r"^user/", t, re.M), t)
say("who enters by ssh with it", answers("cesare", "cespass1")[0])
c, t = ssh("cesare", "cespass1", "pwd; cat mine.txt /home/user/old.txt")
say("by ssh too", "/home/cesare" in t and "cesare's own" in t and "by-the-old-name" in t, t)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40); answers("ale", "alepass1")
c, t = ssh("ale", "alepass1", "pwd; echo hers > /home/user/a.txt; cat /home/ale/a.txt; cat /home/user/mine.txt /home/cesare/mine.txt; echo end")
say("another user's /home/user is their own, not the first's", "/home/ale" in t and "hers" in t and "cesare's own" not in t and "end" in t, t)
# (what a program writes of the home, and where it keeps its files: HOME's, mynos-t6ra.14)
for who, pw in (("cesare", "cespass1"), ("ale", "alepass1")):
    c, t = ssh(who, pw, "ariadne.byte --dump about:start; ariadne.byte --dump about:history; echo end", 90)
    say("%s's browser names the home /home/%s" % (who, who), "file:/home/%s/" % who in t and "in /home/%s/ariadne-history.txt" % who in t and "/home/user" not in t and "end" in t, t)
    c, t = ssh(who, pw, "echo 'Shell.help ();;' | ocaml; echo end", 60)
    say("the OCaml shell's help too", 'cd "/home/%s"' % who in t and "/home/user" not in t and "end" in t, t)
twice(m, "user add user", "New password:", "Again:", "userpass1"); say("no second user is called user", m.wait("exists: user", 40), m.said()[-500:])
time.sleep(4 * slow); m.type("ls > /dev/null"); time.sleep(3 * slow); m.end()
m = Machine(img, 2); t = m.type("user")
say("never asked again", m.up and "Your name here" not in m.said() and "cesare" in t, m.said()); m.end()
m = Machine(disk({"etc/firstuser": "anna\n"}), 3); t = m.type("user; ls /etc")
say("a name on the disk: no question", m.up and "Your name here" not in m.said() and re.search(r"^anna +1000 +/home/anna ", t, re.M) and "firstuser" not in t, t)
finish(m)
