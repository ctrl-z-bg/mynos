#!/usr/bin/env python3
"""convert.py: an ext2 system disk of before the modes (all of it user 1000's,
nobody held to it) put in order at its first start (mynos-t6ra.5): what is the
system's to the system, the homes private, the shared folder its group's; the
power cut in the middle; then never again. On FAT there is nothing to do.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *
if not ext2:
    print("users: FAT: convert: done, 0 failed (FAT keeps no owners: nothing to do)", flush=True); shutil.rmtree(D) if not os.environ.get("KEEPDIR") else None; sys.exit(0)

os.environ["MODES"] = "0"
many = {"local/lib/d%d/f%d" % (i // 100, i): "%d\n" % i for i in range(6000)}
many.update({"etc/users": "user 1000 /home/user admin,shared\nale 1001 /home/ale shared\nnext 1002\n", "home/ale/a.txt": "hers\n", "home/ale/d/b.txt": "hers\n", "home/shared/s.txt": "all\n", "home/shared/d/t.txt": "all\n", "games/g.txt": "mine\n"})
img = disk(many, sorted({os.path.dirname(f) for f in many}))
del os.environ["MODES"]
def look(*paths):
    """mode, owner, group of each, asked of the image itself"""
    out = []
    for p in paths:
        t = run("debugfs", "-R", 'stat "%s"' % p, img).stdout.decode("utf-8", "replace")
        r = re.search(r"Mode:\s+0*(\d+)", t), re.search(r"User:\s+(\d+)\s+Group:\s+(\d+)", t)
        out.append("%s %s %s" % (r[0].group(1), r[1].group(1), r[1].group(2)) if all(r) else None)
    return out
say("(a disk of before: all of it 1000's, no mark)", look("/etc", "/home/ale/a.txt", "/etc/permissions") == ["755 1000 1000", "644 1000 1000", None], repr(look("/etc", "/home/ale/a.txt", "/etc/permissions")))

# (the power cut as it begins: before the shell is there. Too late, and it is said)
for n in (9, 12, 13):
    if n > 9: os.environ["MODES"] = "0"; img = disk(many, sorted({os.path.dirname(f) for f in many})); del os.environ["MODES"]
    m = Machine(img, n, prompt="a disk of before", settle=0); began = m.up; m.end(); first = m.said()
    if "files and folders seen" not in first: break
say("begun, and the power cut before the end", began and "files and folders seen" not in first and look("/etc/permissions") == [None], first[-400:])
m = Machine(img, 10)
t = m.type("cat mine.txt; echo more >> mine.txt; cat mine.txt; echo x > /etc/made")
say("the next start does it, the shell working meanwhile", "cesare's own" in t and "more" in t and m.wait(r"done: \d+ files and folders seen", 90), t + m.said()[-600:])
time.sleep(4 * slow); m.keys("shutdown\\n"); m.q.wait(60 * slow)
got = look("/", "/etc", "/etc/users", "/etc/secrets/probe.key", "/local/lib/d7/f777", "/var/log", "/home", "/home/user", "/home/user/mine.txt", "/home/ale", "/home/ale/a.txt", "/home/ale/d/b.txt", "/home/shared", "/home/shared/s.txt",
           "/home/shared/d", "/games/g.txt", "/etc/permissions", "/etc/made")
want = ["755 0 0", "755 0 0", "644 0 0", "644 0 0", "644 0 0", "755 0 0", "755 0 0", "700 1000 1000", "644 1000 1000", "700 1001 1001", "644 1001 1001", "644 1001 1001", "2770 0 100", "664 1000 100", "2775 1000 100", "644 1000 1000", "644 0 0"]
say("each its own", got[:-1] == want and got[-1] and got[-1].endswith(" 0 0"), repr([x for x in zip(want + ["? 0 0"], got) if x[0] != x[1]]))
r = run("e2fsck", "-fn", img); say("the disk is in order", r.returncode == 0, r.stdout.decode()[-500:])
m = Machine(img, 11); m.wait("mynos:/", 20); t = m.type("cat mine.txt")
say("the start after: enforced at once, nothing put in order again", "modes and owners are enforced" in m.said() and "a disk of before" not in m.said() and "more" in t, t)
finish(m)
