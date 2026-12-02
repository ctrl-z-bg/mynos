#!/usr/bin/env python3
"""The reftests' gold standards: each reference of LIST as a mainstream
engine renders it (headless Chrome on the host), at the size of Ariadne's
page box (compare.py's BOX), with Ariadne's fonts (Liberation for serif,
sans-serif and monospace; WPT's Ahem), served as reftest.sh serves the
tests. compare.py compares Ariadne's tests with these, never with
Ariadne's own rendering of the references. Rerun only when the
references change (a file a reference, kept by a hash of its path).

  gold.py WPT_ROOT LIST GOLD       (PORT: 8125)"""
import hashlib, os, subprocess, sys, time, urllib.request

WPT, LIST, OUT = os.path.abspath(sys.argv[1]), sys.argv[2], os.path.abspath(sys.argv[3])
HERE = os.path.dirname(os.path.abspath(__file__))
PORT = int(os.environ.get("PORT", "8125"))
W, H = 877, 540                      # compare.py's BOX (875 x 538, from (1, 1) of Ariadne's page), and its offset
os.makedirs(OUT, exist_ok=True)

def gold_name(ref):
    return hashlib.sha1(ref.encode()).hexdigest()[:16] + ".png"

refs = sorted({l.split("\t")[1] for l in open(LIST) if "\t" in l})
fonts = os.path.join(OUT, "fonts.conf")
lib = os.path.abspath(os.path.join(HERE, "../../third_party/liberation-fonts"))
with open(fonts, "w") as f:
    f.write("""<?xml version="1.0"?><!DOCTYPE fontconfig SYSTEM "fonts.dtd"><fontconfig>
<dir>%s</dir><dir>%s</dir><cachedir>%s</cachedir>
<alias><family>serif</family><prefer><family>Liberation Serif</family></prefer></alias>
<alias><family>sans-serif</family><prefer><family>Liberation Sans</family></prefer></alias>
<alias><family>monospace</family><prefer><family>Liberation Mono</family></prefer></alias>
</fontconfig>""" % (lib, os.path.join(WPT, "fonts"), os.path.join(OUT, "fc-cache")))
plain = os.path.join(OUT, "plain.list")
with open(plain, "w") as f:
    f.write("/x\n")
server = subprocess.Popen([sys.executable, "-I", os.path.join(HERE, "serve.py"), WPT, str(PORT), plain,
                           os.path.join(OUT, "unused.jsonl")])
try:
    for _ in range(50):
        try:
            urllib.request.urlopen("http://127.0.0.1:%d/__state" % PORT, timeout=1)
            break
        except Exception:
            time.sleep(0.2)
    env = dict(os.environ, FONTCONFIG_FILE=fonts)
    for i, ref in enumerate(refs):
        out = os.path.join(OUT, gold_name(ref))
        if os.path.exists(out):
            continue
        subprocess.run(["google-chrome", "--headless=new", "--hide-scrollbars", "--force-device-scale-factor=1",
                        "--host-resolver-rules=MAP web-platform.test 127.0.0.1,MAP *.web-platform.test 127.0.0.1",
                        "--window-size=%d,%d" % (W, H), "--virtual-time-budget=5000", "--screenshot=" + out,
                        "http://web-platform.test:%d%s" % (PORT, ref)],
                       env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
        print("%d/%d %s" % (i + 1, len(refs), ref), file=sys.stderr)
finally:
    for p in subprocess.run(["pgrep", "-P", str(server.pid)], capture_output=True, text=True).stdout.split():
        subprocess.run(["kill", p])
    server.kill()
