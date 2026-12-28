#!/usr/bin/env python3
"""The Python library on MyNOS (mynos-r0g0.1), from the host: pkgsrc's
python313 and what it needs from the release pkgsrc-2.1, its disk kept
(tests/pymynos/common.py), py313-mynos built from this tree and installed
by pkg, then python/tests/on_mynos.py. Its lines ("pymynos: ok ...",
"pymynos: FAIL ...", "pymynos: time ...", "pymynos: done, N failed") are
printed; without the archives (no network, no release) "pymynos: skipped:
...", exit 0.

Usage: tests/pymynos/run.py   (in the tree, in the test container;
USERS_PORT a free port, as tests/users' machines want; ARCH, KVM, KEEPDIR)"""
import os
import re
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: E402
from common import D, Machine, arch, kvm, say  # noqa: E402

got = common.prepare()
if got is None:
    sys.exit(0)
# (a model for mynos.ai: tests/ipc/fakellm.byte, inside MyNOS, llmd pointed at it)
llm_env = ("LLM_DEFAULT=fake\nLLM_FAKE_API=anthropic\nLLM_FAKE_MODEL=fake-claude\nLLM_FAKE_KEY=k\n"
           "LLM_FAKE_URL=http://127.0.0.1:8090/v1\nLLM_FAKE_PRICE_IN=5\nLLM_FAKE_PRICE_OUT=25\n")
extra = {"etc/secrets/llm.env": llm_env}
if os.path.exists("tests/ipc/fakellm.byte"):
    extra["local/bin/fakellm.byte"] = open("tests/ipc/fakellm.byte", "rb").read()
img = common.disk(*got, "disk.img", extra)
m = Machine(img, 1, mem=1024, KVM=kvm, VIRTIO="1", ARCH=arch)
if not m.up:
    sys.exit("pymynos: FAIL  MyNOS did not start: " + m.said()[-400:])
if not common.install_library(m):
    say("done, 1 failed")
    m.end()
    sys.exit(0)
# (the window on_mynos.py shows: its pixels read on the screen, from here)
import threading  # noqa: E402
seen = {}


def watch():
    if not m.wait("^pymynos: window-shown", 600):
        return
    import time
    time.sleep(1.5)
    f = D + "/window.ppm"
    common.run("socat", "-", "UNIX-CONNECT:" + m.mon, input=("screendump %s\n" % f).encode())
    time.sleep(1)
    try:
        b = open(f, "rb").read()
        head = b.split(b"\n", 3)
        W, H = map(int, head[1].split())
        px = head[3]
        count = {}
        for i in range(0, W * H * 3, 3 * 7):
            c = px[i:i + 3]
            count[c] = count.get(c, 0) + 1
        seen["blue"] = count.get(bytes((0x22, 0x66, 0xAA)), 0) * 7
        seen["yellow"] = count.get(bytes((0xFF, 0xCC, 0x00)), 0) * 7
        if os.environ.get("SHOTS"):
            import shutil as _s
            _s.copy(f, os.environ["SHOTS"] + "/pymynos-window.ppm")
    except Exception as e:
        seen["error"] = repr(e)


threading.Thread(target=watch, daemon=True).start()
# (the example, mynos.talkers, which on_mynos.py runs while a program calls
# net: the screen read meanwhile, its nodes in NODE's colour, 0x3FA34D:
# not the blue of a focused window's title bar)
tk = {}


def shoot():
    if not m.wait("^pymynos: talkers-shown", 900):
        return
    import time
    f = D + "/talkers.ppm"
    end = time.time() + 60 * common.machine.slow
    while time.time() < end and tk.get("nodes", 0) < 81 * 2:
        time.sleep(2)               # (a screen every 2 s until the window is there: slow on AArch64)
        common.run("socat", "-", "UNIX-CONNECT:" + m.mon, input=("screendump %s\n" % f).encode())
        time.sleep(1)
        try:
            b = open(f, "rb").read()
            head = b.split(b"\n", 3)
            Wd, Hd = map(int, head[1].split())
            pxs = head[3]
            tk["nodes"] = sum(1 for i in range(0, Wd * Hd * 3, 3) if pxs[i:i + 3] == bytes((0x3F, 0xA3, 0x4D)))
        except Exception as e:
            tk["error"] = repr(e)
    if os.environ.get("SHOTS") and os.path.exists(f):
        import shutil as _s
        _s.copy(f, os.environ["SHOTS"] + "/pymynos-talkers.ppm")


threading.Thread(target=shoot, daemon=True).start()
m.keys("/usr/local/bin/fakellm.byte 8090 0 &\\n")
m.wait("fakellm: listening", 60)
out = m.type("cd /home/user/pymynos; python3.13 tests/on_mynos.py 2>/tmp/py.err; tail -5 /tmp/py.err", 900)
# (the yellow rectangle is 120 x 80 = 9600 pixels; the blue the rest of 320 x 200)
win_ok = 8000 <= seen.get("yellow", 0) <= 11500 and seen.get("blue", 0) >= 40000
out = out.replace("pymynos: window-shown", "pymynos: %s  window: its pixels on the screen (yellow %d, blue %d, about 9600 and 54400)%s"
                  % ("ok  " if win_ok else "FAIL", seen.get("yellow", 0), seen.get("blue", 0),
                     " " + seen.get("error", "") if "error" in seen else ""))
tk_ok = tk.get("nodes", 0) >= 81 * 2           # (two nodes at least: 9 x 9 pixels each)
out = out.replace("pymynos: talkers-shown", "pymynos: %s  example: its window on the screen (node pixels %d)%s"
                  % ("ok  " if tk_ok else "FAIL", tk.get("nodes", 0), " " + tk.get("error", "") if "error" in tk else ""))
if not tk_ok:
    out = re.sub(r"pymynos: done, (\d+) failed", lambda mm: "pymynos: done, %d failed" % (int(mm.group(1)) + 1), out, count=1)
if not win_ok:      # (one more failed: the screen's)
    out = re.sub(r"pymynos: done, (\d+) failed", lambda mm: "pymynos: done, %d failed" % (int(mm.group(1)) + 1), out, count=1)
lines = [l for l in out.splitlines() if l.startswith(("pymynos:", "  "))]
print("\n".join(lines), flush=True)
if not any(l.startswith("pymynos: done") for l in lines):
    say("FAIL  on_mynos.py did not end:\n" + "\n".join(out.splitlines()[-15:]))
    say("done, 1 failed")
m.end()
if not os.environ.get("KEEPDIR"):
    shutil.rmtree(D)
