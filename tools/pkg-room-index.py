#!/usr/bin/env python3
"""pkg-room-index.py INDEX DIR...: the room each package takes (tools/pkg-room.sh,
mynos-k760) put in an index published before there was any: "installed" and "links" for
every archive that lacks them, from the archives themselves, found in the DIRs by the
name in their "url" and taken only if their size and BLAKE2b-256 are the index's.
Nothing else in INDEX changes, no archive is made or uploaded. It says which it did not
find; their entries stay as they are."""
import hashlib, json, os, subprocess, sys
index, dirs = sys.argv[1], sys.argv[2:]
here = os.path.dirname(os.path.abspath(__file__))
files = {f: os.path.join(top, f) for d in dirs for top, _, fs in os.walk(d) for f in fs}
text = open(index, encoding="utf-8").read(); new = json.loads(text)
end = "\n" if text.endswith("\n") else ""
write = lambda ascii: json.dumps(new, indent=1, ensure_ascii=ascii) + end
ascii = next((a for a in (True, False) if write(a) == text), None)
if ascii is None: sys.exit("pkg-room-index.py: %s is not written as pkg-publish.sh writes it" % index)
done, missing = 0, []
for p in new["packages"]:
    for arch, a in p.get("archives", {}).items():
        if "installed" in a: continue
        f = files.get(os.path.basename(a["url"]))
        data = open(f, "rb").read() if f else b""
        if len(data) != a["size"] or hashlib.blake2b(data, digest_size=32).hexdigest() != a["blake2b-256"]:
            missing.append("%s (%s)" % (p["name"], arch)); continue
        a.update(json.loads("{%s}" % subprocess.check_output([here + "/pkg-room.sh", f], text=True))); done += 1
open(index, "w", encoding="utf-8").write(write(ascii))
print("pkg-room-index.py: %d archives done, %d not found%s" % (done, len(missing), ": " + ", ".join(missing) if missing else ""))
