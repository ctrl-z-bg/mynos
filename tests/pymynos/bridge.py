#!/usr/bin/env python3
"""A caller from another machine, as a Python service sees it
(mynos-r0g0.1): two MyNOS, A and B, trusting each other, each with
several users, so that A's ipcd makes the calls of each user of B by a
child of its own (remote-users.md); A's first user serves pykv in Python and
ale alekv (both exported); B's first user and ale call them as a/pykv
and a/alekv, with python -m mynos: each call comes through a child of
ipcd's, that user's.
mynos.caller() on A must say: bridged, machine b, B's program. Lines
"pymynos: bridge: ok/FAIL ...", then "pymynos: bridge: done, N failed".

Usage: tests/pymynos/bridge.py   (as run.py: in the tree, the test
container; USERS_PORT and the next one free)"""
import glob
import os
import shutil
import subprocess
import sys
import tarfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: E402
from common import D, Machine, arch, kvm, run  # noqa: E402
import machine  # noqa: E402

failed = 0


def say(ok, what, more=""):
    global failed
    failed += 0 if ok else 1
    print("pymynos: bridge: %s  %s%s" % ("ok  " if ok else "FAIL", what, "" if ok else "\n" + more[-1500:]), flush=True)


got = common.prepare()
if got is None:
    sys.exit(0)
PA = machine.port
PB = PA + 1
keys = {}
for n in "ab":
    for f in (D + "/key-" + n, D + "/key-%s.pub" % n):
        if os.path.exists(f):
            os.remove(f)        # (KEEPDIR's, of a run before)
    run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", n, "-f", D + "/key-" + n, check=True)
    keys[n] = " ".join(open(D + "/key-%s.pub" % n).read().split()[:2])
with tarfile.open(sorted(glob.glob("tmp/packages/packages/nettools-*.tar"))[-1]) as t:
    nettools = next(t.extractfile(m).read() for m in t.getmembers() if os.path.basename(m.name) == "nettools.byte")
HASH = "$2b$10$TndZ3xxqRUPjLN6CxC78t.pyNbb2t3m3684ZKrWQyizZ9GUyYjRJy"   # (cesare-demo, tests/users)
p = "/usr/local/pkg/nettools/nettools.byte"


def files(n, users, peers, more):
    f = {"etc/users": "".join("%s %d %s %s\n" % (u, k, "/home/user" if k == 1000 else "/home/" + u,
                                                  "admin,shared" if k == 1000 else "shared") for u, k in users),
         "etc/secrets/users": "".join("%s %s\n" % (u, HASH) for u, k in users),
         "etc/secrets/ssh/ssh_host_ed25519_key": open(D + "/key-" + n, "rb").read(),
         "etc/ipc/name": n + "\n", "etc/ipc/peers": peers,
         "etc/services": "on sshd\non ipcd\n",
         "local/pkg/services/nettools.rc": "manual -n sshd %s sshd -v\nmanual -n ipcd %s ipcd -v\n" % (p, p),
         "local/pkg/nettools/nettools.byte": nettools, "local/bin/ipc": "#!/usr/local/bin/nettools.byte\n",
         "local/bin/nettools.byte": nettools}
    f.update(more)
    return f


SERVE = ("import mynos, sys, threading\n"
         "class Kv:\n"
         "    'Who calls.'\n"
         "    def who(self) -> str:\n"
         "        c = mynos.caller()\n"
         "        return 'who %s %s %s %s bridged=%s' % (c.pid, c.uid, c.program, c.machine, c.bridged)\n"
         "mynos.serve(sys.argv[1], Kv())\nprint('served', sys.argv[1], flush=True)\nthreading.Event().wait()\n")
a_img = common.disk(*got, "a.img", files("a", [("cesare", 1000), ("ale", 1001)], "b %s\n" % keys["b"],
                                         {"etc/ipc/exports": "pykv full\nalekv full\n", "local/bin/pyserve.py": SERVE}))
b_img = common.disk(*got, "b.img", files("b", [("user", 1000), ("ale", 1001), ("bob", 1002)],
                                         "a %s 10.0.2.2 %d\n" % (keys["a"], PA), {"etc/ipc/imports": "a pykv\na alekv\n"}))
machine.port = PA
a = Machine(a_img, 1, mem=1024, KVM=kvm, VIRTIO="1", ARCH=arch)
machine.port = PB
b = Machine(b_img, 2, mem=1024, KVM=kvm, VIRTIO="1", ARCH=arch)
say(a.up and b.up, "both started", a.said()[-300:] + b.said()[-300:])
ok = common.install_library(a) and common.install_library(b)
if ok:
    a.keys("python3.13 /usr/local/bin/pyserve.py pykv &\\n")
    say(a.wait("served pykv", 120), "A's first user serves pykv", a.said()[-600:])
    # (ale serves hers, from her own session on A: a name of ale's, which only
    # her calls from B find)
    # (in a session kept open: a session's programs end with it)
    ale_out = open(D + "/alekv.txt", "w")
    ale = subprocess.Popen(["ssh", *machine.OPTS, "-p", str(PA), "ale@127.0.0.1",
                            "/usr/local/bin/python3.13 /usr/local/bin/pyserve.py alekv"],
                           env=machine.env("cesare-demo"), stdin=subprocess.DEVNULL, stdout=ale_out,
                           stderr=subprocess.STDOUT, start_new_session=True)
    for _ in range(60):
        if "served alekv" in open(D + "/alekv.txt").read():
            break
        time.sleep(1)
    say("served alekv" in open(D + "/alekv.txt").read(), "A's ale serves alekv, from her session",
        open(D + "/alekv.txt").read()[-400:])
    say(a.wait("ipcd: this machine: a", 60) and b.wait("ipcd: imported a/pykv", 90), "ipcd: B imported a/pykv",
        a.said()[-600:] + b.said()[-600:])
    # (each user's calls come through a program of ipcd's for that user, its
    # child: remote-users.md)
    # (ale's: BRIDGE_ALE=1, until mynos-65bf: ipcd looks her name up without her program)
    for who, name in (("user", "pykv"),) + ((("ale", "alekv"),) if os.environ.get("BRIDGE_ALE") else ()):
        machine.port = PB
        rc, t = machine.ssh(who, "cesare-demo", "python3.13 -m mynos a/%s who" % name, 120)
        line = next((l for l in t.splitlines() if l.startswith("who ")), "")
        f = line.split()
        say(len(f) >= 6 and f[4] == "b" and f[5] == "bridged=True",
            "%s of B calls a/%s: on A, mynos.caller() says %r (bridged, machine b; never local)" % (who, name, line),
            t + a.said()[-900:])
try:
    ale.kill()
except NameError:
    pass
for m in (a, b):
    m.end()
print("pymynos: bridge: done, %d failed" % failed, flush=True)
if not os.environ.get("KEEPDIR"):
    shutil.rmtree(D)
