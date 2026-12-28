#!/usr/bin/env python3
"""users.py: DOSBox as two users (mynos-t6ra.16): each has a configuration and a C:, ~/dos,
of their own, made at the first start; what is there stays. By hand, not in the suite:
ports/dosbox/build.sh ARCH first; then as tests/users' tests (USERS_PORT, EXT2=1, KVM=1).
Lines "users: ... ok" or "FAIL"."""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../tests/users"))
from machine import *
P = "local/pkg/dosbox/"
m = Machine(disk({"etc/firstuser": "cesare\n", P + "bin/dosbox": Path("build/dosbox-%s/stage/dosbox.elf" % os.environ.get("ARCH", "i386")),
                  P + "dosbox.conf": Path("ports/dosbox/files/dosbox.conf"), P + "dos-readme.txt": Path("ports/dosbox/files/dos-readme.txt"),
                  "local/bin/dosbox": "#!!/usr/local/pkg/dosbox/bin/dosbox\n"}, [P + "bin"]), 1)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 20)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40); answers("ale", "alepass1")
m.keys("gui\\n"); time.sleep(8 * slow)
c, t = ssh("ale", "alepass1", "gui; echo end", 60); say("ale has a desktop", "end" in t, t)
for who, pw in (("cesare", "cespass1"), ("ale", "alepass1")):
    c, t = ssh(who, pw, "ls ~/dos; dosbox -c 'echo by-%s > c:\\out.txt' -c exit; ls -a ~ ~/dos; cat ~/dos/OUT.TXT ~/dos/out.txt; tail -n 3 ~/.dosbox/dosbox-0.74-3.conf; echo end" % who, 90)
    say("%s's C: is ~/dos, made now with the configuration" % who, re.search(r"^by-%s" % who, t, re.M) and "README.TXT" in t and "mount c ~/dos" in t and "end" in t, t)
c, t = ssh("ale", "alepass1", "echo '# mine' >> ~/.dosbox/dosbox-0.74-3.conf; rm ~/dos/README.TXT; dosbox -c exit; tail -n 1 ~/.dosbox/dosbox-0.74-3.conf; ls ~/dos; echo end", 90)
say("a second start leaves it as it is", "# mine" in t and "README.TXT" not in t and "end" in t, t)
finish(m)
