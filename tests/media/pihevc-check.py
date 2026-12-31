#!/usr/bin/env python3
# pihevc-check: services/vc/pihevc.c (the Raspberry Pi's HEVC decoder's
# command lists) against the Linux driver's own code, on a PC:
#
#   tests/media/pihevc-check.py HEVC_DEC_DIR FILE.bit ...
#
# HEVC_DEC_DIR: drivers/media/platform/raspberrypi/hevc_dec of the
# Raspberry Pi's Linux (rpi-6.12.y). Its command-building functions are cut
# out of hevc_d_h265.c and built with pihevc-check.c; every word of every
# picture compared (the JCT-VC conformance streams:
# fate-suite.ffmpeg.org/hevc-conformance). Exit 1 if any differs.
import os, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

here = os.path.dirname(os.path.abspath(__file__))
src, files = sys.argv[1], sys.argv[2:]
tmp = tempfile.mkdtemp(prefix="pihevc")
t = open(os.path.join(src, "hevc_d_h265.c")).read()

def cut(a, b):
    i = t.index(a)
    return t[i:t.index(b, i)]

with open(os.path.join(tmp, "linux_part.h"), "w") as f:
    f.write(cut("#define NUM_SCALING_FACTORS", "static void aux_q_free"))
    f.write(cut("/*\n * Initialisation process for context variables", "static int write_cmd_buffer"))
    f.write(cut("static u32 mk_config2", "void hevc_d_h265_setup"))
h = open(os.path.join(src, "hevc_d_hw.h")).read()
with open(os.path.join(tmp, "registers_part.h"), "w") as f:
    f.write("".join(l + "\n" for l in h.splitlines() if l.startswith("#define RPI_")))
exe = os.path.join(tmp, "check")
subprocess.run(["cc", "-O1", "-g", "-fsanitize=address,undefined", "-w", "-I", tmp, "-o", exe, os.path.join(here, "pihevc-check.c"),
                os.path.join(here, "../../services/vc/pihevc.c"), os.path.join(here, "../../services/media/hevcparse.c")], check=True)
env = dict(os.environ, ASAN_OPTIONS="detect_leaks=0")
def one(p):
    r = subprocess.run([exe, p], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env)
    return r.returncode, r.stdout
bad = 0
with ThreadPoolExecutor(4) as ex:
    for rc, out in ex.map(one, files):
        bad |= rc != 0
        print(out, end="")
sys.exit(bad)
