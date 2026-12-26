#!/usr/bin/env python3
"""doors.py: what is the system's or everybody's, tried by a user who is no
administrator and by one who is (mynos-t6ra.2, doc/decisions/users.md): the
disk's sectors, the recorder, the log, the screen, the console, services,
power, packages; requests that go to an administrator; sudo.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *
import threading

m = Machine(disk(), 2)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 40)
ok, t = answers("user", "cespass1")
say("both may enter", ok and answers("ale", "alepass1")[0], t)

def tries(user, pw, word=""):
    c, t = ssh(user, pw, "ocamlrun /usr/local/bin/tries.byte " + word)
    return dict(re.findall(r"^tries: ([^:]+): (.*)$", t, re.M)), t
first, t = tries("user", "cespass1", "of-cesare")
want = {"sectors": "denied", "recorder": "ok", "log": "ok", "screen": "ok", "screen info": "ok", "console": "ok", "stop a service": "ok",
        "list the services": "ok", "mount": "ok", "become": "denied", "answer": "denied", "signal init": "denied", "port 80": "ok", "vpn": "ok", "microphone": "no microphone", "camera": "camera_attach"}
# (an answer is a person's, not any program's)
say("an administrator: all but the disk's sectors", all(first.get(k, "").startswith(v) for k, v in want.items()), t)
hers, t = tries("ale", "alepass1")
want = {k: "denied" for k in want}; want.update({"list the services": "ok", "recorder": "ok", "log": "denied"})
bad = [k for k, v in want.items() if k not in hers or not (hers[k].startswith(v) or (v == "denied" and hers[k].startswith("error")))]
# (her own table is hers: a bind there changes nobody else's)
if "mount" in bad and hers.get("mount") == "ok": bad.remove("mount")
say("who is not: none of them", not bad, "%s\n%s" % (bad, t))
say("each has a clipboard of its own", hers.get("clipboard") == '""' and tries("user", "cespass1")[0].get("clipboard") == '"of-cesare"', t)
c, t = ssh("ale", "alepass1", "cat /svc/clipboard/get; cat /svc/approvals/pending; cat /svc/clipboard/schema.json; service stop httpd; service off httpd; kill clipboard; echo end")
say("nor through /svc, service and kill", "of-cesare" not in t and "clipboard/1" in t and t.count("administrators") >= 2 and "another user's" in t and "end" in t, t)
pid = lambda: (re.findall(r"^ *(\d+) +1 +\d+ +(?:io +)?clipboard ", m.type("ps"), re.M) or ["0"])[-1]
a = pid(); t = m.type("kill clipboard"); time.sleep(2 * slow); b = pid()
say("an administrator ends a service's process, init starts it again", a != "0" and b != "0" and a != b, "%s %s %s" % (a, b, t))

# ---- the first user's screen by httpd's page, through ssh -L ----
import socket
def page(user, pw, n):
    """/screen/ws asked through that user's ssh -L: the answer's first line"""
    at = 47700 + (port - 47260) * 4 + n
    p = subprocess.Popen(["ssh", *OPTS, "-N", "-L", "127.0.0.1:%d:127.0.0.1:80" % at, "-p", str(port), user + "@127.0.0.1"], env=env(pw),
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT, start_new_session=True)
    time.sleep(3 * slow); got = ""
    try:
        for what in ("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n",
                     "GET /screen/ws HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"):
            s = socket.create_connection(("127.0.0.1", at), 10); s.settimeout(15 * slow); s.sendall(what.encode())
            got += s.recv(400).decode("latin-1").split("\r\n")[0] + "; "; s.close()
    except OSError as e: got += repr(e)
    os.killpg(p.pid, signal.SIGKILL); p.wait(); return got
a, b = page("user", "cespass1", 0), page("ale", "alepass1", 1)
say("the page of the screen: the first user's ssh -L, not another's", "101" in a and "200" in b and "403" in b, a + "|" + b)

# ---- asked of an administrator ----
def asks(user, pw, command, what, answer):
    """a command that waits for an answer; what waits, seen and answered by the first user"""
    got = []
    th = threading.Thread(target=lambda: got.append(ssh(user, pw, command, 100))); th.start()
    n = None
    for i in range(30):
        c, l = ssh("user", "cespass1", "approve")
        r = re.search(r"^\D*(\d+)[^\n]*(?:\n[^\n]*)?%s" % what, l, re.M)
        if r: n = r.group(1); break
        time.sleep(1)
    c, hers = ssh("ale", "alepass1", "approve; approve %s y; echo end" % (n or 0))
    c, r = ssh("user", "cespass1", "approve %s %s" % (n or 0, answer))
    th.join()
    return n, l, hers, got[0][1]
n, l, h, t = asks("ale", "alepass1", "shutdown; echo still-here", "turn the machine off", "n")
say("ale's shutdown waits for an administrator, who says no", n and "ale" in l and "denied" in t.lower() + h and "still-here" in t, "%s|%s|%s" % (l, h, t))
say("she cannot answer it herself", "an administrator answers" in h and "end" in h, h)
n, l, h, t = asks("ale", "alepass1", "pkg install nothing-there; echo end", "install the package nothing-there", "n")
say("so does a package", n and "said no" in t, "%s|%s" % (l, t))
n, l, h, t = asks("ale", "alepass1", "pkg install nothing-there; echo end", "install the package nothing-there", "y")
say("yes: pkg runs, and she reads what it said", n and "said no" not in t and "end" in t and len(t.split("\n")) > 2, t)

# ---- sudo ----
def terminal(user, pw, steps):
    """a session with a terminal: (what to send, seconds to wait after)"""
    p = subprocess.Popen(["ssh", *OPTS, "-tt", "-p", str(port), user + "@127.0.0.1"], env=env(pw), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    out = []
    def rd():
        while True:
            d = os.read(p.stdout.fileno(), 4096)
            if not d: break
            out.append(d)
    th = threading.Thread(target=rd, daemon=True); th.start()
    time.sleep(4 * slow)
    for s, w in steps: p.stdin.write(s); p.stdin.flush(); time.sleep(w * slow)
    p.stdin.close(); time.sleep(slow)
    try: os.killpg(p.pid, signal.SIGKILL)
    except ProcessLookupError: pass
    p.wait(); th.join(2)
    return re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]", "", b"".join(out).decode("utf-8", "replace").replace("\r", "\n"))
t = terminal("user", "cespass1", [(b"sudo cat /proc/self/status\r", 2), (b"cespass1\r", 5), (b"echo between\r", 1), (b"sudo cat /proc/self/status\r", 4),
                                  (b"cat /proc/self/status\r", 2)])
u = re.findall(r"^Uid:\t(\d+)", t, re.M)
say("sudo: the command is the system's, the shell stays; asked once", u == ["0", "0", "1000"] and t.count("Password for") == 1 and "cespass1" not in t, t)
t = terminal("user", "cespass1", [(b"sudo cat /proc/self/status\r", 2), (b"wrong\r", 5), (b"echo end-$((1 + 1))\r", 2)])
say("a wrong password: no", "wrong password" in t and not re.search(r"^Uid", t, re.M) and "end-2" in t, t)
t = terminal("ale", "alepass1", [(b"sudo cat /proc/self/status\r", 3), (b"alepass1\r", 4), (b"echo end-$((1 + 1))\r", 2)])
say("who is no administrator: no, whatever the password", "is not an administrator" in t and not re.search(r"^Uid", t, re.M) and "end-2" in t, t)
t = terminal("user", "cespass1", [(b"sudo ocamlrun /usr/local/bin/tries.byte\r", 2), (b"cespass1\r", 8), (b"ocamlrun /usr/local/bin/tries.byte\r", 5)])
say("with it the disk's sectors, without it not", re.findall(r"^tries: sectors: (\w+)", t, re.M) == ["ok", "denied"], t)
t = terminal("user", "cespass1", [(b"echo 'while true; do sleep 1; done' > loop.sh; sudo sh loop.sh\r", 2), (b"cespass1\r", 4), (b"\x03", 2), (b"\x03", 3), (b"echo end-$((1 + 1))\r", 3)])
c, p = ssh("user", "cespass1", "for p in /proc/[0-9]*; do cat $p/cmdline; echo; done")
say("Ctrl-C reaches the command", "end-2" in t and "loop.sh" not in p, t + p)
t = terminal("user", "cespass1", [(b"echo 'echo mine' > /tmp/id; PATH=/tmp:$PATH EVIL=x sudo sh -c 'echo path $PATH evil $EVIL.'\r", 2), (b"cespass1\r", 5)])
say("the environment is not the caller's", "path /usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin evil ." in t, t)

# ---- for good ----
c, t = ssh("ale", "alepass1", "echo hers > a.txt; mkdir d; echo x > d/b; echo end")
n, l, h, t = asks("user", "cespass1", "user delete ale; echo end", "delete the user ale", "n")
say("a user deleted: asked of a person, even for an administrator; no", n and "said no" in t and answers("ale", "alepass1")[0], "%s|%s" % (l, t))
n, l, h, t = asks("user", "cespass1", "user delete ale; echo end", "delete the user ale", "y")
c, t2 = ssh("user", "cespass1", "ls /home; user"); c, t3 = ssh("ale", "alepass1", "echo entered")
say("yes: gone, with her files", "are gone" in t and "ale" not in t2 and "entered" not in t3, t + t2 + t3)
finish(m)
