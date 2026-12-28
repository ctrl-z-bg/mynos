#!/usr/bin/env python3
"""machines.py: two MyNOS, each with its users, that trust each other
(mynos-t6ra.8, doc/decisions/remote-users.md): from B, ale reaches on A what is
ale's there and no more, the first user what is the first's; who has no name
on A, nothing; and all of them everything once A says that B is open.
Lines "users: ... ok" or "FAIL". The machines: machine.py; B reaches A's sshd
through the host's port."""
from machine import *
import machine

PA, PB = port, port + 1
HASH = {"ale-demo": "$2b$10$E7xDs96WRU4XmNb1QY0aj.blfl74Xz2F8tATruV4WiGzDjSk.mq9.",
        "cesare-demo": "$2b$10$TndZ3xxqRUPjLN6CxC78t.pyNbb2t3m3684ZKrWQyizZ9GUyYjRJy"}
keys = {}
for n in "ab":
    run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", n, "-f", D + "/key-" + n, check=True)
    keys[n] = " ".join(open(D + "/key-%s.pub" % n).read().split()[:2])

def one(n, users, peers, **more):
    p = "/usr/local/pkg/nettools/nettools.byte"
    f = {"etc/users": "".join("%s %d %s %s\n" % (u, k, "/home/user" if k == 1000 else "/home/" + u, "admin,shared" if k == 1000 else "shared") for u, k in users) + "next 1009\n",
         "etc/secrets/users": "".join("%s %s\n" % (u, HASH["cesare-demo" if k == 1000 else "ale-demo"]) for u, k in users),
         "etc/secrets/ssh/ssh_host_ed25519_key": Path(D + "/key-" + n), "etc/ipc/name": n + "\n", "etc/ipc/peers": peers,
         "etc/services": "on sshd\non ipcd\n", "local/pkg/services/nettools.rc": "manual -n sshd %s sshd -v\nmanual -n ipcd %s ipcd -v\n" % (p, p),
         "local/bin/ipc": "#!/usr/local/bin/nettools.byte\n", "local/bin/whotest.byte": Path("tests/ipc/whotest.byte")}
    for u, k in users:
        if k != 1000: f["home/%s/hers.txt" % u] = "%s's on %s\n" % (u, n)
    f["home/user/first.txt"] = "the first user's on %s\n" % n
    # (NETTOOLS_A, NETTOOLS_B: another version of nettools on that machine)
    if os.environ.get("NETTOOLS_" + n.upper()): f["local/pkg/nettools/nettools.byte"] = f["local/bin/nettools.byte"] = Path(os.environ["NETTOOLS_" + n.upper()])
    f.update(more.get("files", {}))
    return disk(f, ["etc/ipc"] + ["home/" + u for u, k in users if k != 1000], n + ".img")

fs = disk_service
imgs = one("a", [("cesare", 1000), ("ale", 1001)], "b %s\n" % keys["b"], files={"etc/ipc/exports": "%s read-only\ntmpfs full\nwhoami full\n" % fs}), \
       one("b", [("user", 1000), ("ale", 1001), ("bob", 1002)], "a %s 10.0.2.2 %d\n" % (keys["a"], PA), files={"etc/ipc/imports": "a %s\na tmpfs\na whoami\n" % fs})
machine.port = PA; a = Machine(imgs[0], 1)
machine.port = PB; b = Machine(imgs[1], 2)
say("both started", a.up and b.up, a.said()[-300:] + b.said()[-300:])
a.wait("ipcd: this machine: a", 60); b.wait("ipcd: imported a/whoami", 60)
def on(m, who, command, s=60):
    machine.port = PA if m == "a" else PB
    return ssh(who, "ale-demo" if who in ("ale", "bob") else "cesare-demo", command, s)[1]
for m, who in (("a", "ale"), ("b", "ale")):
    for i in range(20):
        if "in-42" in on(m, who, "echo in-$((40 + 2))"): break
        time.sleep(2)

DISK = "/net/a/disk"
t = on("b", "ale", "cat %s/home/ale/hers.txt; cat %s/home/user/first.txt; ls %s/home/user; cat %s/etc/ipc/name; cat %s/etc/secrets/users; echo end" % ((DISK,) * 5))
say("ale of B is ale on A: her files, not the first user's, nor the secrets", "ale's on a" in t and "first user's" not in t and "\na\n" in t and "$2b$" not in t and "end" in t, t + a.said()[-900:])
t = on("b", "user", "cat %s/home/user/first.txt; cat %s/home/ale/hers.txt; echo x > %s/home/user/new.txt; cat %s/home/user/new.txt; echo end" % ((DISK,) * 4))
say("the first user, called user there and cesare here, is the first; read-only is read-only", "first user's on a" in t and "ale's" not in t and "\nx" not in t and "end" in t, t + a.said()[-900:])
t = on("b", "bob", "cat %s/home/ale/hers.txt; cat %s/etc/ipc/name; ocamlrun /usr/local/bin/fsdirect.byte a/%s etc/ipc/name; echo end" % (DISK, DISK, fs))
say("bob, whom A does not know, has nothing, and A's log says why", "ale's" not in t and "\na\n" not in "\n" + t and "end" in t and "name: denied" in t and "b: its bob is nobody here: user add bob" in a.said(), t + a.said()[-600:])
t = on("b", "ale", "echo from-b > /net/a/tmp/b.txt; cat /net/a/tmp/b.txt; echo end")
t2 = on("a", "ale", "cat /tmp/b.txt; echo end"); t3 = on("a", "cesare", "cat /tmp/b.txt; echo end")
say("what ale writes on A from B is ale's there", "from-b" in t and "from-b" in t2 and "from-b" not in t3, t + t2 + t3)

# a program of A's first user's is his: ale does not find it, he does, and it is told who calls
a.keys("ocamlrun /usr/local/bin/whotest.byte serve &\\n"); time.sleep(3 * slow)
t = on("b", "ale", "ocamlrun /usr/local/bin/whotest.byte ask a"); t2 = on("b", "user", "ocamlrun /usr/local/bin/whotest.byte ask a")
say("a program of the first user's: not found by ale, and told machine, key and program of the first user's caller",
    "FAIL whoami" in t and "ok whoami" not in t and "ok whoami: this machine, its key, this pid and program" in t2, t + t2)

# ---- open ----
t = on("a", "ale", "ipc open b; ipc peers")
say("ale does not open A", "denied: only an administrator" in t and not re.search("trusted, open$", t, re.M), t)
t = a.type("ipc open b; ipc peers", 40)
say("the administrator opens it to B", "b is open" in t and re.search("trusted, open$", t, re.M), t)
t = on("b", "bob", "cat %s/home/user/first.txt %s/home/ale/hers.txt; ipc list a; cat %s/etc/secrets/users; echo end" % ((DISK,) * 3))
say("open: anybody of B reads everybody's, every service is listed; not the secrets", "first user's on a" in t and "ale's on a" in t and re.search(r"^clipboard +full", t, re.M) and "$2b$" not in t and not re.search(r"^secrets ", t, re.M), t + a.said()[-900:])
t = on("b", "user", "ipc import a secrets; ocamlrun /usr/local/bin/fsdirect.byte a/secrets users; echo end")
say("open: the secrets' keeper is not reached", "$2b$" not in t and "end" in t, t)
t = on("b", "ale", "echo w > %s/home/user/w.txt; cat %s/home/user/w.txt; echo end" % (DISK, DISK))
say("open: in full, whatever the exports say", re.search("^w$", t, re.M), t + a.said()[-600:])
t = a.type("ipc close b; ipc peers", 40)
t2 = on("b", "ale", "cat %s/home/user/first.txt; cat %s/home/ale/hers.txt; echo end" % (DISK, DISK))
say("closed again: as before", not re.search("trusted, open$", t, re.M) and "first user's" not in t2 and "ale's on a" in t2, t + t2)
open(D + "/a.txt", "w").write(a.said()); open(D + "/b.txt", "w").write(b.said())
a.end(); finish(b)
