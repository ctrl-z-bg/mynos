#!/usr/bin/env python3
"""The Python library on MyNOS (mynos-r0g0.1), from the host: pkgsrc's
python313 and what it needs, from the release pkgsrc-2.1 (tests/pkgin/
fetch.py, kept in tmp/pkgsrc-cache by their hash), in a local repository
on a FAT disk with python/ (the library and its tests); MyNOS boots (the
x86-64's tree; virtio's disk, KVM if it can), pkg installs python313 from
that repository (its output shown), the disk with it kept beside the
archives, by their hashes, for the next run (only python/ copied again
then), and python/tests/on_mynos.py runs. Its lines ("pymynos: ok
...", "pymynos: FAIL ...", "pymynos: time ...", "pymynos: done, N
failed") are printed. Without the archives (no network, no release):
"pymynos: skipped: ...", exit 0.

Usage: tests/pymynos/run.py   (in the tree, in the test container;
USERS_PORT a free port, as tests/users' machines want; SLOW)"""
import hashlib
import os
import shutil
import subprocess
import sys
import time

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, "..", "users"))
os.environ.setdefault("USERS_PORT", "47460")
import machine  # noqa: E402  (it goes to the tree's root)
from machine import D, Machine, run  # noqa: E402

cache = "tmp/pkgsrc-cache/python313"   # (its own: fetch.py removes what it was not asked for)
f = run("python3", "tests/pkgin/fetch.py", cache, "python313")
if f.returncode != 0:
    print("pymynos: skipped: python313's archives could not be had (%s)"
          % f.stdout.decode(errors="replace").strip().splitlines()[-1:])
    sys.exit(0)
repo = D + "/repo"
names = [l.split("=")[0] for l in open(cache + "/versions.txt").read().split()]
archives = [os.path.join(cache, a) for a in sorted(os.listdir(cache)) if a.endswith(".tgz")]
r = run("tools/pkg-build-pkgsrc.sh", repo, *archives)
if r.returncode != 0:
    sys.exit("pymynos: FAIL  the local repository: %s" % r.stdout.decode(errors="replace")[-400:])
shutil.copy(repo + "/index-2.1.json", repo + "/index.json")
img = D + "/disk.img"
key = hashlib.sha256(open(cache + "/versions.txt", "rb").read() + open(cache + "/index-2.1.json", "rb").read()).hexdigest()[:16]
kept = "%s/installed-%s.img" % (cache, key)
have = os.path.exists(kept)
if have:
    shutil.copy(kept, img)
    run("mdeltree", "-i", img, "::/home/user/pymynos")
else:
    for old in os.listdir(cache):
        if old.startswith("installed-"):
            os.remove(os.path.join(cache, old))
    root = D + "/root"
    for d in ("etc/secrets", "home/user", "var/log", "local/bin", "local/pkg"):
        os.makedirs(root + "/" + d, exist_ok=True)
    shutil.copytree(repo, root + "/home/user/repo")
    run("mkfs.fat", "-C", "-F", "32", img, str(2048 * 1024), check=True)   # (python313 and its needs: 311 MB)
    run("mcopy", "-s", "-i", img, *[root + "/" + d for d in os.listdir(root)], "::", check=True)
src = D + "/pymynos"
shutil.copytree("python", src, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
run("mcopy", "-s", "-i", img, src, "::/home/user/", check=True)
m = Machine(img, 1, mem=1024, KVM=os.environ.get("KVM", "1"), VIRTIO="1", ARCH=os.environ.get("ARCH", "x86_64"))
if not m.up:
    sys.exit("pymynos: FAIL  MyNOS did not start: " + m.said()[-400:])
if not have:
    t = time.time()
    out = m.type("export MYNOS_PKG_URL=/home/user/repo; pkg update > /tmp/pu.txt 2>&1; pkg install python313 > /tmp/pi.txt 2>&1; "
                 "echo pi-$?; tail -3 /tmp/pi.txt; sync", 900)
    print("pymynos: time  pkg install python313 %.0f s" % (time.time() - t), flush=True)
    if "pi-0" not in out:
        print("pymynos: FAIL  pkg install python313:\n" + "\n".join(out.splitlines()[-6:]))
        print("pymynos: done, 1 failed")
        m.end()
        sys.exit(0)
    m.end()
    shutil.copy(img, kept)              # (python313 on it: the next runs start from here)
    m = Machine(img, 2, mem=1024, KVM=os.environ.get("KVM", "1"), VIRTIO="1", ARCH=os.environ.get("ARCH", "x86_64"))
    if not m.up:
        sys.exit("pymynos: FAIL  MyNOS did not start again: " + m.said()[-400:])
out = m.type("cd /home/user/pymynos; export PYTHONPATH=/home/user/pymynos; python3.13 tests/on_mynos.py 2>/tmp/py.err; tail -5 /tmp/py.err", 900)
lines = [l for l in out.splitlines() if l.startswith(("pymynos:", "  "))]
print("\n".join(lines), flush=True)
if not any(l.startswith("pymynos: done") for l in lines):
    print("pymynos: FAIL  on_mynos.py did not end:\n" + "\n".join(out.splitlines()[-15:]))
    print("pymynos: done, 1 failed")
m.end()
if not os.environ.get("KEEPDIR"):
    shutil.rmtree(D)
