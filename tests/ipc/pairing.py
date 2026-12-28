#!/usr/bin/env python3
"""pairing.py: two MyNOS that pair, as two persons do (mynos-cog0, doc/decisions/ipc-link.md, 7): on one
segment, each finding the other by its broadcast. A no; then again, another code; a yes on each, at
different moments; what is written, and that it works. NETTOOLS_A, NETTOOLS_B: another version of nettools
on that machine (one of before: the whole keys are compared, by the new side). NETTOOLS_BOTH: another
build, of these same rules, on both. EXT2, KEEPDIR, USERS_PORT, ARCH:
as tests/users/machine.py. Lines "pairing: ... ok" or "FAIL"."""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../users"))
import machine
from machine import *
def say(what, ok, more=""):
    machine.failed += not ok; print("pairing: %s: %s" % (what, "ok" if ok else "FAIL " + str(more)[-1100:]), flush=True)
old = {n: os.environ.get("NETTOOLS_" + n.upper()) for n in "ab"}; rc = "/usr/local/pkg/nettools/nettools.byte"; key, fp = {}, {}
for n in "ab":
    run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", n, "-f", D + "/key-" + n, check=True)
    key[n] = " ".join(open(D + "/key-%s.pub" % n).read().split()[:2]); fp[n] = run("ssh-keygen", "-lf", D + "/key-%s.pub" % n).stdout.decode().split()[1]
def one(n, i):
    f = {"etc/secrets/ssh/ssh_host_ed25519_key": Path(D + "/key-" + n), "etc/ipc/name": n + "\n", "etc/ipc/exports": "time read-only\n", "etc/address": "10.0.9.%d/24\n" % i, "etc/services": "on sshd\non ipcd\n",
         "local/bin/ipc": "#!/usr/local/bin/nettools.byte\n", "local/pkg/services/nettools.rc": "manual -n sshd %s sshd -v\nmanual -n ipcd %s ipcd -v\n" % (rc, rc)}
    if os.environ.get("NETTOOLS_BOTH"): f["local/pkg/nettools/nettools.byte"] = f["local/bin/nettools.byte"] = Path(os.environ["NETTOOLS_BOTH"])
    if old[n]: f["local/pkg/nettools/nettools.byte"] = f["local/bin/nettools.byte"] = Path(old[n])
    return Machine(disk(f, ["etc/ipc"], n + ".img"), i, NETDEV="socket,id=n0,mcast=230.0.0.1:%d" % port, MAC="52:54:00:12:34:%02x" % (0x60 + i))
M = {"a": one("a", 1), "b": one("b", 2)}
for n in "ab": M[n].wait("ipcd: this machine: " + n, 60)
other = {"a": "b", "b": "a"}; at = {}
def heard(n):
    for _ in range(12):
        if re.search(r"^%s +10\.0\.9" % other[n], M[n].type("ipc peers"), re.M): return True
        time.sleep(3)
say("each hears the other", heard("a") and heard("b"), M["a"].said()[-500:] + M["b"].said()[-500:])
def since(n): return M[n].said()[at[n]:]
def upto(n, what, s=40):
    end = time.time() + s * slow
    while not re.search(what, since(n), re.M) and time.time() < end: time.sleep(0.2)
    return re.search(what, since(n), re.M)
def begin(first):
    """both type ipc trust, one after the other; what each is asked"""
    for n in "ab": at[n] = len(M[n].said())
    M[first].keys("ipc trust %s\\n" % other[first]); second = other[first]; asked = upto(second, "%s .*asks to pair: here, ipc trust %s" % (first, first))
    time.sleep(3 * slow); early = re.search(r"code: \d", since(first)); M[second].keys("ipc trust %s\\n" % first)
    for n in "ab": upto(n, r"\(yes/no\)\?")
    return asked, early, codes()
def codes():
    for n in "ab": upto(n, r"\(yes/no\)\?")
    return {n: (re.findall(r"^code: (\d{3} \d{3})", since(n), re.M) or [None])[-1] for n in "ab"}
def said(): return "".join("\n---- %s: %s" % (n, since(n)[-900:]) for n in "ab")
def same(what, c, *before):
    say(what, c["a"] and c["a"] == c["b"] and c["a"] not in before, "%r, before: %r%s" % (c, before, said())); return c["a"]
def answer(n, what): M[n].keys(what + "\\n"); return upto(n, r"^%s trusted|^not trusted|^ipc: " % other[n], 15)
def peers(n): return M[n].type("cat /etc/ipc/peers")
if not any(old.values()):
    asked, early, c = begin("a"); say("the other side is told; no code before both have asked", asked and not early, since("a")); one_ = same("the same code on both", c)
    answer("a", "no"); answer("b", "no"); say("two noes: nothing is written", "ssh-ed25519" not in peers("a") + peers("b"))
    asked, early, c = begin("b"); say("the other side is told of the second time too", asked, since("a")); two = same("begun again, by the other: another code, the same on both", c, one_)
    # people in a hurry: what the first attempt still says must not spoil the second
    for n in "ab": at[n] = len(M[n].said()); M[n].keys("no\\nipc trust %s\\n" % other[n])
    three = same("two noes, and both again at once: the same code", codes(), one_, two)
    for n in "ab": at[n] = len(M[n].said())
    M["a"].keys("no\\nipc trust b\\n"); time.sleep(6 * slow); M["b"].keys("no\\n"); time.sleep(slow); M["b"].keys("ipc trust a\\n")
    same("one again while the other has not answered yet: the same code, once both have begun again", codes(), one_, two, three)
    answer("b", "yes"); time.sleep(8 * slow); t = M["b"].type("ipc list a"); say("one yes only: the other does not let in yet", "does not trust this machine yet" in t, t)
    answer("a", "yes")
else:
    for first in ("a", "b"):
        asked, early, c = begin(first); new = [n for n in "ab" if not old[n]][0]; o = other[new]; t = since(new)
        say("one of before, begun by %s: the new side shows no digits, the two whole keys" % ("the old" if first == o else "the new"), (asked or first == new) and not re.search(r"^code:", t, re.M) and "older version" in t and fp[o] in t and fp[new] in t, t)          # (one of before says it the first time only)
        say("and the old one has them on its screen too", fp[new] in since(o), since(o))
        answer(new, "yes" if first == "b" else "no"); answer(o, "yes" if first == "b" else "no")
        t = M[o].type("ipc peers"); say("its own on the first line of ipc peers", re.search("^this machine: %s \\(%s\\)" % (o, re.escape(fp[o])), t, re.M), t)
        if first == "a": say("a no: nothing is written by the new side", "ssh-ed25519" not in peers(new))
for n in "ab": t = peers(n); say("%s has the other's key" % n, "%s %s 10.0.9." % (other[n], key[other[n]]) in t, t)
for n in "ab": t = M[n].type("ipc list " + other[n], 40); say("%s calls the other" % n, re.search("^time +read-only", t, re.M), t)
for n in "ab": M[n].end()
print("pairing: done, %d failed" % machine.failed, flush=True)
if not os.environ.get("KEEPDIR"): shutil.rmtree(D)
