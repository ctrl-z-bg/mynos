#!/usr/bin/env python3
# Hostile media for mediad's decoding (doc/decisions/media.md, Testing):
# the files of tests/media cut short, bytes changed at random and bits
# flipped, each decoded by mediatool, the same code as mediad's, fed in
# pieces of random sizes, half of them with a seek. A crash, or a
# sanitizer's report, is a failure;
# a decode error is not (the session fails, nothing else). Best with a
# mediatool built with AddressSanitizer:
#
#   cd services/media && make mediatool          (or, with ASan:)
#   cc -g -O1 -fsanitize=address,undefined -DMEDIA_PATENTED=1 \
#      -I../../third_party/minimp3 -I../../third_party/dr_flac -Iconfig \
#      -I../../third_party/libogg/include -I../../third_party/libvorbis/include \
#      -I../../third_party/opus/include -I../../third_party/faad2/include \
#      -o mediatool mediatool.c media.c codec.c raw.c ogg.c mkv.c mp4.c \
#      host/decoders.o host/libdecoders.a -lm
#   tests/media/fuzz.py services/media/mediatool [SEED [COUNT]]
#
# A failing file is kept in the current directory as crashN.EXT.
import glob, os, random, subprocess, sys, tempfile

tool = os.path.abspath(sys.argv[1])
random.seed(int(sys.argv[2]) if len(sys.argv) > 2 else 1)
count = int(sys.argv[3]) if len(sys.argv) > 3 else 500
here = os.path.dirname(os.path.abspath(__file__))
files = sorted(glob.glob(os.path.join(here, "tone-*")))
bad = 0
with tempfile.TemporaryDirectory() as tmp:
    for it in range(count):
        f = random.choice(files)
        d = bytearray(open(f, "rb").read())
        kind = random.randrange(3)
        if kind == 0:
            d = d[:random.randrange(len(d))]
        else:
            for _ in range(random.choice([1, 4, 16, 64])):
                i = random.randrange(len(d))
                d[i] = random.randrange(256) if kind == 1 else d[i] ^ (1 << random.randrange(8))
        ext = f[f.rfind("."):]
        p = os.path.join(tmp, "fuzz" + ext)
        open(p, "wb").write(d)
        args = [tool, p, os.devnull, str(random.choice([500, 4096, 100000]))]
        if random.randrange(2):                 # a seek, after some of it
            args += [str(random.randrange(800)), str(random.choice([0, 0, 100, 300]))]
        r = subprocess.run(args, capture_output=True, timeout=60)
        if r.returncode not in (0, 1) or b"ERROR" in r.stderr or b"runtime error" in r.stderr:
            bad += 1
            open("crash%d%s" % (bad, ext), "wb").write(d)
            print("crash: %s (%s), status %d\n%s" % (os.path.basename(f), ["cut", "bytes", "bits"][kind],
                  r.returncode, r.stderr.decode(errors="replace")[:800]))
print("fuzz: %d files, %d crashes" % (count, bad))
sys.exit(1 if bad else 0)
