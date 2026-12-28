#!/usr/bin/env python3
# Packages installed on a MyNOS disk already, as pkg install would put them
# (/usr/local/pkg/NAME with its "installed" record, its programs in
# /usr/local/bin, its services' /usr/local/pkg/services/NAME.rc): their
# files made ready in OUT (pkg/NAME/..., bin/...), for tools/make-sd-raspi.sh
# and tools/make-usb-pc.sh (PKGS), from a tree's build (SRC: tmp/packages,
# those not published yet too). Bytecode packages with programs, commands
# and services; not native ones, nor those that provide a service or have
# scripts or settings (pkg install them on the machine). A name "?NAME" is
# a default's: left out, and said, if it is not built.
#
# Usage: tools/pkgs-preinstall.py SRC OUT NAME...
import json, os, sys, tarfile
src, out, asked = sys.argv[1], sys.argv[2], sys.argv[3:]
try:
    index = {e["name"]: e for e in json.load(open(os.path.join(src, "index.json")))["packages"]}
except OSError:
    index = {}
# "?NAME": a default's (PKGS unset: the imager), left out if not built here
names = [n for n in (a.lstrip("?") for a in asked)]
for a in asked:
    if a.startswith("?") and a[1:] not in index:
        print("pkgs-preinstall: %s is not built (%s/index.json): left out" % (a[1:], src), file=sys.stderr)
        names.remove(a[1:])
os.makedirs(os.path.join(out, "pkg"), exist_ok=True)
os.makedirs(os.path.join(out, "bin"), exist_ok=True)
for n in names:
    e = index.get(n)
    if not e:
        sys.exit("pkgs-preinstall: PKGS: %s is not in %s/index.json" % (n, src))
    d = os.path.join(out, "pkg", n)
    os.makedirs(d)
    with tarfile.open(os.path.join(src, e["archive"])) as t:
        t.extractall(d, filter="data")
    m = json.load(open(os.path.join(d, "package.json")))
    if m.get("native") or m.get("provides") or m.get("scripts") or m.get("config"):
        sys.exit("pkgs-preinstall: PKGS: %s is native, or provides a service, or has scripts "
                 "or settings: pkg install it on the machine" % n)
    for dep in m.get("depends", []):
        if dep not in names:
            sys.exit("pkgs-preinstall: PKGS: %s needs %s: name it too" % (n, dep))
    os.makedirs(os.path.join(out, "bin"), exist_ok=True)
    progs = [p["program"] for p in m.get("programs", [])]
    for p in progs:
        with open(os.path.join(d, p), "rb") as f, open(os.path.join(out, "bin", p), "wb") as g:
            g.write(f.read())
    line = "/usr/local/bin/" + progs[0] if progs else None
    for c in m.get("commands", []):
        if line:
            open(os.path.join(out, "bin", c), "w").write("#!%s\n" % line)
    # its services, for init, as pkg writes them (pkg.ml, write_services):
    # /usr/local/pkg/services/NAME.rc, the manual ones off at boot unless
    # /etc/services turns them on (service on NAME)
    def command(l):
        w = l.split()
        if not w or w[0].startswith("/") or ".." in w[0].split("/") or not os.path.isfile(os.path.join(d, w[0])):
            sys.exit("pkgs-preinstall: PKGS: %s: a service not in the package: %s" % (n, l))
        return " ".join(["/usr/local/pkg/%s/%s" % (n, w[0])] + w[1:])
    rc = ["start %s\n" % command(l) for l in m.get("services", [])]
    for l in m.get("manual_services", []):
        w = l.split(None, 1)
        if len(w) < 2:
            sys.exit("pkgs-preinstall: PKGS: %s: manual_services: NAME PROGRAM ARGS: %s" % (n, l))
        rc.append("manual -n %s %s\n" % (w[0], command(w[1])))
    if rc:
        os.makedirs(os.path.join(out, "pkg", "services"), exist_ok=True)
        open(os.path.join(out, "pkg", "services", n + ".rc"), "w").write("".join(rc))
    how = "its bytecode" if progs else "data"
    open(os.path.join(d, "installed"), "w").write("%s\n%s\n%s\n" % (e["version"], how, e["blake2b-256"]))
    print("make-sd-raspi.sh: %s %s installed on the card" % (n, e["version"]), file=sys.stderr)
