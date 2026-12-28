#!/usr/bin/env python3
"""pkghome.py: a package's configuration for a home goes in the home of who installs it,
whatever its name (mynos-t6ra.16, doc/decisions/users.md); the first user's when
the system installs. The packages are made here, served by a web server of this program's.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
import functools, gzip, hashlib, http.server, io, json, threading
from machine import *
arch = os.environ.get("ARCH", "i386"); gen = re.search(r'^let generation = "(.*)"', open("pkg/pkgdb.ml").read(), re.M)[1]
W = D + "/web"; os.makedirs(W, exist_ok=True); packages = []
def add(name, *places):
    b = io.BytesIO(); files = {"a.conf": b"of " + name.encode() + b"\n"}
    files["package.json"] = json.dumps({"name": name, "version": "1.0", "kind": "native", "generation": gen, "config": [{"file": "a.conf", "to": p} for p in places]}).encode()
    with tarfile.open(fileobj=b, mode="w", format=tarfile.USTAR_FORMAT) as t:
        for f, text in files.items():
            i = tarfile.TarInfo("./" + f); i.size = len(text); t.addfile(i, io.BytesIO(text))
    z = gzip.compress(b.getvalue(), 1, mtime=0); open("%s/%s-1.0.tar.gz" % (W, name), "wb").write(z)
    packages.append({"name": name, "version": "1.0", "description": name, "license": "MIT", "kind": "native", "generation": gen, "min_mynos": gen, "depends": [], "programs": [],
                     "archives": {arch: {"url": name + "-1.0.tar.gz", "size": len(z), "blake2b-256": hashlib.blake2b(z, digest_size=32).hexdigest(), "compression": "gzip"}}})
add("dots", "/home/user/.dots/a.conf", "~/b.conf", "/etc/dots.conf"); add("hers", "/home/user/.hers/a.conf")
bad = {"other": "/home/ale/x", "up": "~/../ale/x", "secret": "/etc/secrets/x", "var": "/var/x"}
for n, p in bad.items(): add(n, p)
open("%s/index-%s.json" % (W, gen), "w").write(json.dumps({"format": 2, "packages": packages}))
class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a): pass
srv = http.server.ThreadingHTTPServer(("127.0.0.1", port + 5), functools.partial(Quiet, directory=W)); threading.Thread(target=srv.serve_forever, daemon=True).start()

m = Machine(disk({"etc/firstuser": "cesare\n", "home/user/b.conf": "my own\n", "local/pkg/url": "http://10.0.2.2:%d/\n" % (port + 5)}), 1)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 20)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40); answers("ale", "alepass1")
c, t = ssh("cesare", "cespass1", "pkg update; pkg install dots; cat /home/cesare/.dots/a.conf /etc/dots.conf /home/cesare/b.conf; echo end", 60)
say("in the home of who installs, by its name; what is there stays", t.count("of dots") == 2 and "my own" in t and "end" in t, t)
c, t = ssh("cesare", "cespass1", "".join("pkg install %s; " % n for n in bad) + "ls /var /home/cesare; pkg list -i; echo end", 60)
say("nowhere else", t.count("not a place in /etc or in a home") == len(bad) and "end" in t, t)
got = []; th = threading.Thread(target=lambda: got.append(ssh("ale", "alepass1", "pkg install hers; ls -a /home/ale; echo end", 90))); th.start()
for i in range(30):
    c, l = ssh("cesare", "cespass1", "approve")
    n = re.search(r"^\D*(\d+)\D.*(?:\n.*)*?wants to install the package hers", l, re.M)
    if n: break
    time.sleep(1)
if n: ssh("cesare", "cespass1", "approve %s y" % n[1])
th.join(); c, t = ssh("cesare", "cespass1", "cat /home/cesare/.hers/a.conf; echo end")
say("asked for by another user, the system installs it, and writes nothing in her home", "of hers" in t and got and ".hers" not in got[0][1] and "end" in got[0][1], t + str(got) + l)
# (whose they are, before the user changes anything: FAT keeps no owner, and says the home's)
for d, how in (("dots", "by its user"), ("hers", "by the system")):
    c, t = ssh("cesare", "cespass1", "cd /home/cesare/.%s; ocamlrun /usr/local/bin/modes.byte stat,. stat,a.conf; echo more >> a.conf; echo new > b; mv b c; cat a.conf c; rm c a.conf; ls -a; echo end" % d)
    owners = re.findall(r"^modes: stat,\S+: \d+ (\d+) ", t, re.M)
    say("installed %s, the file and its folder are the user's to change" % how, owners == ["1000", "1000"] and re.search(r"^more$", t, re.M) and re.search(r"^new$", t, re.M)
        and "denied" not in t.lower() and "a.conf" not in t.split("new\n")[-1] and "end" in t, t)
finish(m)
