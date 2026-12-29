#!/usr/bin/env python3
"""py313-mynos, the library as a package of pkgsrc's kind (mynos-r0g0.1;
the RFC's name): mynos/ in /usr/local/lib/python3.13/site-packages, it
needs python313. The library is Python alone, so the archive is the same
for each processor but its +BUILD_INFO's MACHINE_ARCH (pkg's index gives
each processor its own). tools/pkg-build-pkgsrc.sh puts them in a
repository, as pkgsrc's own; its category: ports/pkgsrc/categories.

Usage: python/package/make.py OUTDIR [ARCH...]   (default: x86_64 i386 aarch64)
Writes OUTDIR/py313-mynos-VERSION-ARCH.tgz, the same bytes each time."""
import io
import os
import re
import sys
import tarfile

here = os.path.dirname(os.path.abspath(__file__))
src = os.path.join(here, "..", "mynos")
version = re.search(r'^__version__ = "([^"]+)"', open(os.path.join(src, "__init__.py")).read(), re.M).group(1)
out, archs = sys.argv[1], sys.argv[2:] or ["x86_64", "i386", "aarch64"]
os.makedirs(out, exist_ok=True)
site = "lib/python3.13/site-packages/mynos/"
files = sorted(f for f in os.listdir(src) if f.endswith(".py"))
licence = open(os.path.join(here, "..", "LICENSE"), "rb").read()       # (mynos-lib/COPYING.LIB, the same)
doc = "share/doc/py313-mynos/LICENSE"
size = sum(os.path.getsize(os.path.join(src, f)) for f in files)
name = "py313-mynos-" + version
for arch in archs:
    meta = [
        ("+CONTENTS", "@name %s\n@pkgdep python313>=3.13\n@cwd /usr/local\n%s%s\n" % (name, "".join(site + f + "\n" for f in files), doc)),
        ("+COMMENT", "MyNOS's services from Python, and Python's as MyNOS's (import mynos)\n"),
        ("+DESC", "The Python library mynos: every service of MyNOS an object, its requests\n"
                  "methods (from their descriptions), and a Python class a service of MyNOS's.\n"
                  "python3.13 -m mynos calls them from a terminal.\n"),
        ("+BUILD_INFO", "MACHINE_ARCH=%s\nOPSYS=MyNOS\nOS_VERSION=2.0\nPKGPATH=devel/py-mynos\n"
                        "LICENSE=gnu-lgpl-v2.1\nCATEGORIES=mynos python\n" % arch),
        ("+SIZE_PKG", "%d\n" % size),
    ]
    path = os.path.join(out, "%s-%s.tgz" % (name, arch))
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w", format=tarfile.PAX_FORMAT) as t:
        def add(n, data, mode):
            i = tarfile.TarInfo(n)
            i.size, i.mode, i.mtime, i.uid, i.gid, i.uname, i.gname = len(data), mode, 0, 0, 0, "root", "root"
            t.addfile(i, io.BytesIO(data))
        for n, text in meta:
            add(n, text.encode(), 0o644)
        for f in files:
            add(site + f, open(os.path.join(src, f), "rb").read(), 0o644)
        add(doc, licence, 0o644)
    import gzip
    with open(path, "wb") as fh, gzip.GzipFile(fileobj=fh, mode="wb", mtime=0, filename="") as g:
        g.write(raw.getvalue())
    print("make.py: %s" % path)
