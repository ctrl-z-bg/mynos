#!/usr/bin/env python3
"""openings.py: what a user may share without asking an administrator, and the
doors still shut beside it (mynos-t6ra.6, doc/decisions/users.md): a service
opened to the others, found as NAME@USER and never by the plain name; names of
the system's taken by a user; a user's own recording, trace's and traced's.
Lines "users: ... ok" or "FAIL". The machine: machine.py; the programs: share.ml."""
from machine import *
import threading

m = Machine(disk({"local/pkg/services/traced.rc": "start /usr/local/pkg/traced/traced.byte\n", "local/pkg/traced/traced.byte": Path("trace/traced.byte")}, ("local/pkg/traced",)), 7)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 40)
ok, t = answers("ale", "alepass1"); answers("user", "cespass1")
A, U = ("ale", "alepass1"), ("user", "cespass1")
SH = "ocamlrun /usr/local/bin/share.byte "
def share(who, what, s=60):
    """what share says, by what it was asked"""
    c, t = ssh(*who, SH + what, s)
    return dict(re.findall(r"^share: ((?:claim |listed |traced )?[^:]+): (.*)$", t, re.M)), t
def meanwhile(who, command, s=90):
    got = []; th = threading.Thread(target=lambda: got.append(ssh(*who, command, s)[1])); th.start(); return th, got

# ---- a service opened to the others ----
ssh(*A, SH + "serve chat open %d & %s serve diary closed %d & sleep 3" % (400 * slow, SH, 400 * slow))
r, t = share(U, "ask chat@ale chat@1001"); say("opened: another user finds it as NAME@USER, and it knows who calls", r.get("chat@ale") == r.get("chat@1001") == "1001 answers 1000", t)
r, t = share(U, "ask chat diary@ale nothing@ale chat@nobody diary@1001 nothing@1001")
say("not by the plain name", r.get("chat", "").startswith("error"), t)
say("one that is closed answers as one that is not there", len(r) == 6 and len(set(r.values())) == 1, t)
r, t = share(A, "ask chat chat@ale diary diary@ale"); say("its own user finds all, both ways", len(r) == 4 and set(r.values()) == {"1001 answers 1001"}, t)
c, t = ssh(*U, "user open"); say("the list says whose it is", "chat@ale" in t and "diary" not in t, t)
r, t = share(U, "listed chat"); say("and the names one's own programs find are as before", r.get("listed chat") == "", t)
th, got = meanwhile(U, SH + "serve chat closed %d" % (20 * slow)); time.sleep(5 * slow)
r, t = share(U, "ask chat chat@ale"); say("the plain name is one's own, whoever else has it", r == {"chat": "1000 answers 1000", "chat@ale": "1001 answers 1000"}, t); th.join()
r, t = share(A, "claim chat@user"); say("no name with an @ in it is given", r.get("claim chat@user", "").startswith("error"), t)

# ---- the guide's steps (doc/guides/two-people.md): the shared folder, its two programs ----
serve, asks_ = re.findall(r"```ocaml\n(.*?)```", open("doc/guides/two-people.md").read(), re.S)[:2]
def put(who, name, text): ssh(*who, "cat > " + name, input=text.encode(), stdin=None)
ssh(*A, "echo from ale > /home/shared/note.txt"); c, t = ssh(*U, "echo and from me >> /home/shared/note.txt; cat /home/shared/note.txt"); c, t2 = ssh(*A, "cat /home/shared/note.txt")
say("a file in /home/shared: both read and change it", t.split("\n")[:2] == ["from ale", "and from me"] and t2 == t, t + t2)
put(A, "chat.ml", serve.replace('"chat"', '"guide"')); put(U, "ask.ml", asks_.replace("chat@ale", "guide@ale"))
th, got = meanwhile(A, "ocaml chat.ml > /dev/null 2>&1 & sleep %d" % (12 * slow)); time.sleep(8 * slow)
c, t = ssh(*U, "user open; ocaml ask.ml"); th.join(); say("the guide's program, and who asks for it", "guide@ale" in t and "hello, user 1000" in t, t + got[0])

# ---- the system's names, taken by a user's program ----
for who, name in ((A, "a user"), (U, "an administrator")):
    r, t = share(who, "claim secrets ipc-caller media pager -- %s etc/secrets/probe.key" % disk_service)
    say("%s with the names of the system's services is not taken for them" % name, "claim secrets" in r and r.get("etc/secrets/probe.key", "").startswith(("denied", "not_allowed", "not_found")), t)
r, t = share(A, "ring"); say("the microphone is not to be had from mediad as rtcd has it", r.get("ring", "").startswith("denied"), t)

# ---- a recording of one's own ----
def counts(t): r = re.search(r"mine (\d+) others (\d+) irqs (\d+)", t); return [int(x) for x in r.groups()] if r else None
# (what the loops write goes out by the network: its card interrupts all the while)
busy = "i=0; while [ $i -lt 45 ]; do ls /home; cat /etc/users; sleep 0.3; i=$((i+1)); done"
th, got = meanwhile(U, busy); th2, got2 = meanwhile(A, busy); time.sleep(2 * slow)
c, hers = ssh(*A, SH + "record 4", 60); c, all_ = ssh(*U, SH + "record 4", 60); th.join(); th2.join()
a, b = counts(hers), counts(all_)
say("a user records its own programs, nothing of the others', no interrupts", a and a[0] > 20 and a[1:] == [0, 0], hers)
say("an administrator everybody's, the interrupts too", b and b[1] > 20 and b[2] > 0, all_)
c, t = ssh(*A, "trace ls /home"); say("trace: her command's calls, and it says that they are only hers", "your programs' events only" in t and re.search(r"recording: .* \(\d+ events", t), t)
th, got = meanwhile(U, "trace -s %d" % (9 * slow)); time.sleep(5 * slow)
c, t = ssh(*A, "trace -s 1"); th.join(); say("not while an administrator records", "another program is recording" in t and "events" in got[0], t + got[0])
th, got = meanwhile(A, "trace -s %d" % (12 * slow)); time.sleep(5 * slow)
c, t = ssh(*U, "trace -s 1"); th.join(); say("an administrator's takes its place, and it is told", "events" in t and "this one is over" in got[0], t + got[0])

# ---- traced, the system's: the same by who asks ----
r, t = share(A, "traced start"); time.sleep(2 * slow); r, t = share(A, "traced stop")
say("traced: a user's recording goes when who asked for it ends", r.get("traced stop", "").startswith("not_found"), t)
r, t = share(A, "traced start stop chunk"); say("a user's own", r.get("traced start") == "ok" and re.match(r"[1-9]\d* events", r.get("traced stop", "")) and r.get("traced chunk") == r.get("traced stop"), t)
th, got = meanwhile(A, SH + "traced hold %d" % (10 * slow)); time.sleep(5 * slow)
r, t = share(U, "traced start stop"); th.join()
say("an administrator's takes its place, and it is told", r.get("traced start") == "ok" and "events" in r.get("traced stop", "") and "busy: an administrator is recording" in got[0], t + got[0])
th, got = meanwhile(U, SH + "traced hold %d" % (10 * slow)); time.sleep(5 * slow)
r, t = share(A, "traced start stop chunk"); th.join()
say("not the reverse", r.get("traced start", "").startswith("busy") and r.get("traced stop", "").startswith(("denied", "busy")) and r.get("traced chunk", "").startswith(("denied", "busy")) and "events" in got[0], t + got[0])
r, t = share(A, "traced stop chunk"); say("nor what it recorded, once stopped", all(r.get(k, "").startswith(("denied", "busy")) for k in ("traced stop", "traced chunk")), t)
c, t = ssh(*U, "ps"); say("(traced is there still)", "traced" in t, t)
finish(m)
