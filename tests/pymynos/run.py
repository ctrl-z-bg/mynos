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
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: E402
from common import D, Machine, arch, kvm, say  # noqa: E402

got = common.prepare()
if got is None:
    sys.exit(0)
img = common.disk(*got, "disk.img")
m = Machine(img, 1, mem=1024, KVM=kvm, VIRTIO="1", ARCH=arch)
if not m.up:
    sys.exit("pymynos: FAIL  MyNOS did not start: " + m.said()[-400:])
if not common.install_library(m):
    say("done, 1 failed")
    m.end()
    sys.exit(0)
out = m.type("cd /home/user/pymynos; python3.13 tests/on_mynos.py 2>/tmp/py.err; tail -5 /tmp/py.err", 900)
lines = [l for l in out.splitlines() if l.startswith(("pymynos:", "  "))]
print("\n".join(lines), flush=True)
if not any(l.startswith("pymynos: done") for l in lines):
    say("FAIL  on_mynos.py did not end:\n" + "\n".join(out.splitlines()[-15:]))
    say("done, 1 failed")
m.end()
if not os.environ.get("KEEPDIR"):
    shutil.rmtree(D)
