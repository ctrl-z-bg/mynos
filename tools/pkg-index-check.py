#!/usr/bin/env python3
"""A package published: its native builds of the same version (the owner's,
2026-12-28, mynos-i21l: a Pi was given zxspectrum 1.8, its native, when its
bytecode was 1.14; the emulators' bytecode had been published six times
without their aarch64 builds).

Usage: pkg-index-check.py NEW OLD [NAME...]
  NEW, OLD: folders with the packages' indexes (index-*.json), as they will
  be and as they are published. A package is published when one of its
  entries in NEW differs from OLD's (bytecode or native), or it is a NAME.
  In an index of NEW where a package published has a native entry and a
  bytecode one of other versions, older or newer: an error (exit 1). Other
  packages' such entries, from before, are said only.

tools/pkg-publish.sh runs it before it uploads anything;
tools/pkg-index-check.sh CLONE, on a clone of the packages' repository
changed by hand, before it is pushed."""
import json, os, sys

def load(d, f):
    p = os.path.join(d, f)
    return json.load(open(p))["packages"] if os.path.exists(p) else []

def kind(p): return p.get("kind", "bytecode")

def main(new, old, names):
    names = set(names)
    files = sorted(f for f in os.listdir(new) if f.startswith("index-") and f.endswith(".json"))
    for f in files:
        was = {(p["name"], kind(p)): p for p in load(old, f)}
        for p in load(new, f):
            if was.get((p["name"], kind(p))) != p: names.add(p["name"])
    bad, before = [], []
    for f in files:
        ps = load(new, f)
        byte = {p["name"]: p["version"] for p in ps if kind(p) == "bytecode"}
        for p in ps:
            if kind(p) == "native" and p["name"] in byte and byte[p["name"]] != p["version"]:
                line = "%s: %s %s, its native build %s (%s)" % (
                    f, p["name"], byte[p["name"]], p["version"], " ".join(sorted(p.get("archives", {}))))
                (bad if p["name"] in names else before).append(line)
    for l in before:
        print("pkg-index-check: not published now, of other versions: " + l, file=sys.stderr)
    if bad:
        print("pkg-index-check: a package published with native builds of another version: nothing published\n  "
              + "\n  ".join(bad) + "\n(build its native packages, tools/pkg-build-native.sh or"
              " tools/pkg-build-ocaml-native.sh, and publish them with it)", file=sys.stderr)
        return 1
    return 0

if __name__ == "__main__":
    if len(sys.argv) < 3: sys.exit(__doc__)
    sys.exit(main(sys.argv[1], sys.argv[2], sys.argv[3:]))
