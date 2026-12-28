"""What tests/pymynos's runs share (mynos-r0g0.1): python313 from the
release pkgsrc-2.1, a local repository with it and py313-mynos (this
tree's python/), and a FAT disk with python313 installed, kept beside the
archives by their hashes (made once: MyNOS boots, pkg installs it)."""
import hashlib
import os
import shutil
import sys

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, "..", "users"))
os.environ.setdefault("USERS_PORT", "47470")
import machine  # noqa: E402  (it goes to the tree's root)
from machine import D, Machine, run  # noqa: E402

arch = os.environ.get("ARCH", "x86_64")
kvm = os.environ.get("KVM", "1")


def say(line):
    print("pymynos: " + line, flush=True)


def prepare():
    """(repository, installed disk), or None when the archives cannot be
    had (said: skipped)."""
    cache = "tmp/pkgsrc-cache/python313-" + arch     # (its own: fetch.py removes what it was not asked for)
    f = run("env", "FETCH_ARCH=" + arch, "python3", "tests/pkgin/fetch.py", cache, "python313")
    if f.returncode != 0:
        say("skipped: python313's archives could not be had (%s)"
            % f.stdout.decode(errors="replace").strip().splitlines()[-1:])
        return None
    repo = D + "/repo"
    archives = [os.path.join(cache, a) for a in sorted(os.listdir(cache)) if a.endswith(".tgz")]
    shutil.rmtree(D + "/pm", ignore_errors=True)
    run("python3", "python/package/make.py", D + "/pm", arch, check=True)
    archives.append("%s/pm/%s" % (D, os.listdir(D + "/pm")[0]))
    shutil.rmtree(repo, ignore_errors=True)
    r = run("env", "PKGSRC_SUMMARY_ARCH=" + arch, "tools/pkg-build-pkgsrc.sh", repo, *archives)
    if r.returncode != 0:
        sys.exit("pymynos: FAIL  the local repository: %s" % r.stdout.decode(errors="replace")[-400:])
    shutil.copy(repo + "/index-2.1.json", repo + "/index.json")
    key = hashlib.sha256(open(cache + "/versions.txt", "rb").read() + open(cache + "/index-2.1.json", "rb").read()).hexdigest()[:16]
    kept = "%s/installed-%s.img" % (cache, key)
    if not os.path.exists(kept):
        for old in os.listdir(cache):
            if old.startswith("installed-"):
                os.remove(os.path.join(cache, old))
        root = D + "/root0"
        for d in ("etc/secrets", "home/user", "var/log", "local/bin", "local/pkg"):
            os.makedirs(root + "/" + d, exist_ok=True)
        shutil.copytree(repo, root + "/home/user/repo")
        img = D + "/install.img"
        run("mkfs.fat", "-C", "-F", "32", img, str(2048 * 1024), check=True)   # (python313 and its needs: 311 MB)
        run("mcopy", "-s", "-i", img, *[root + "/" + d for d in os.listdir(root)], "::", check=True)
        m = Machine(img, 9, mem=1024, KVM=kvm, VIRTIO="1", ARCH=arch)
        if not m.up:
            sys.exit("pymynos: FAIL  MyNOS did not start: " + m.said()[-400:])
        import time
        t = time.time()
        out = m.type("export MYNOS_PKG_URL=/home/user/repo; pkg update > /tmp/pu.txt 2>&1; pkg install python313 > /tmp/pi.txt 2>&1; "
                     "echo pi-$?; tail -3 /tmp/pi.txt; sync", 900)
        m.end()
        say("time  pkg install python313 %.0f s" % (time.time() - t))
        if "pi-0" not in out:
            say("FAIL  pkg install python313:\n" + "\n".join(out.splitlines()[-6:]))
            say("done, 1 failed")
            sys.exit(0)
        run("mdeltree", "-i", img, "::/home/user/repo")
        shutil.move(img, kept)
    return repo, kept


def disk(repo, kept, name, files=None):
    """A copy of the installed disk, with the repository (py313-mynos in
    it), python/ in /home/user/pymynos, and files (path on the disk:
    text, or bytes)."""
    img = D + "/" + name
    shutil.copy(kept, img)
    src = D + "/pymynos"
    if not os.path.exists(src):
        shutil.copytree("python", src, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    run("mdeltree", "-i", img, "::/home/user/repo")       # (a disk kept by an earlier run may have them)
    run("mdeltree", "-i", img, "::/home/user/pymynos")
    run("mcopy", "-s", "-i", img, repo, src, "::/home/user/", check=True)
    for path, data in (files or {}).items():
        local = D + "/f-" + path.replace("/", "_")
        open(local, "wb").write(data if isinstance(data, bytes) else data.encode())
        parts = path.split("/")
        for i in range(1, len(parts)):
            run("mmd", "-i", img, "::/" + "/".join(parts[:i]))
        run("mcopy", "-o", "-i", img, local, "::/" + path, check=True)
    return img


def install_library(m):
    """pkg install py313-mynos, from the disk's repository: True or False, said."""
    out = m.type("export MYNOS_PKG_URL=/home/user/repo; pkg update > /tmp/pu.txt 2>&1; pkg install py313-mynos > /tmp/pm.txt 2>&1; "
                 "echo pm-$?; tail -2 /tmp/pm.txt", 300)
    ok = "pm-0" in out
    say("%s  pkg install py313-mynos (this tree's python/, as a package)%s"
        % ("ok  " if ok else "FAIL", "" if ok else ":\n" + "\n".join(out.splitlines()[-4:])))
    return ok
