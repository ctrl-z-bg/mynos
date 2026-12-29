#!/usr/bin/env python3
# h264parse-check: services/media/h264parse.c (built on the host as
# h264parse-test: make -C services/media h264parse-test) against FFmpeg,
# for an H.264 file (MP4):
#
#   tests/media/h264parse-check.py [--test PATH] FILE.mp4 ...
#
# - every SPS, PPS and slice header's syntax elements, against FFmpeg's
#   trace_headers bitstream filter (cbs: the standard's names);
# - the pictures' order counts: sorted by them (an IDR or an mmco5 a new
#   sequence), the pictures come in the order of their presentation
#   times (ffprobe's packets);
# - the reference frames after each reference picture's marking, against
#   FFmpeg's decoder's
#   short-term and long-term lists (-debug mmco, one thread): their
#   frame_num and picture order counts.
#
# A raw stream (Annex B: the JVT's conformance streams, FFmpeg's
# fate-suite/h264-conformance) has no presentation times: its pictures'
# order is not checked, its reference frames' order counts are. A stream
# h264parse refuses as meant (interlaced, data partitions, MVC) says so.
#
# Prints one line a file, "ok" or what differs; exit 1 if any differs.
# Needs ffmpeg and ffprobe (aleforce2 has them: mynos-rawl's UVD).

import os, re, subprocess, sys, tempfile

def run(cmd):
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace").stdout

def records(lines, start="forbidden_zero_bit"):
    """(name, value) lists, one a NAL unit"""
    out, cur = [], None
    for name, value in lines:
        if name == start:
            cur = []
            out.append(cur)
        if cur is not None:
            cur.append((re.sub(r"\[.*?\]", "", name), value))
    return out

def nal_type(rec):
    for n, v in rec:
        if n == "nal_unit_type":
            return v
    return -1

def check(path, test):
    tmp = tempfile.mkdtemp(prefix="h264chk")
    es = os.path.join(tmp, "s.h264")
    run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", path, "-map", "0:v:0", "-c:v", "copy",
         "-bsf:v", "h264_mp4toannexb,h264_metadata=aud=insert", "-f", "h264", es])
    # FFmpeg's elements
    tr = run(["ffmpeg", "-hide_banner", "-i", es, "-c", "copy", "-bsf:v", "trace_headers", "-f", "null", "-"])
    theirs, packets = [], False
    for l in tr.splitlines():
        if "] Packet:" in l:
            packets = True                    # (not the demuxer's extradata, traced first)
        if not packets:
            continue
        m = re.match(r"\[trace_headers @ [^\]]*\] \d+\s+(\S+)\s+[01]+ = (-?\d+)$", l)
        if m:
            theirs.append((m.group(1), int(m.group(2))))
    # ours
    mine_out = run([test, es])
    mine, pics, dpbs, err = [], [], [], None
    for l in mine_out.splitlines():
        m = re.match(r"  (\S+) = (-?\d+)$", l)
        if m:
            mine.append((m.group(1), int(m.group(2))))
        elif l.startswith("pic "):
            pics.append(l.split())
        elif l.startswith("dpb "):
            dpbs.append(l.split())
        elif l.startswith("error"):
            err = l
    if err:
        for why in ("interlaced", "data partitions", "MVC", "separate colour", "chroma_format", "slice groups"):
            if why in err:
                return "refused (as meant): " + err
        return "h264parse: " + err
    a = [r for r in records(theirs) if nal_type(r) in (1, 5, 7, 8)]
    b = [r for r in records(mine) if nal_type(r) in (1, 5, 7, 8)]
    names = set(n for r in b for n, _ in r)
    if len(a) != len(b):
        return "%d NAL units (SPS, PPS, slices) in FFmpeg's trace, %d here" % (len(a), len(b))
    for i, (ra, rb) in enumerate(zip(a, b)):
        fa = [(n, v) for n, v in ra if n in names]
        if fa != rb:
            for j, (x, y) in enumerate(zip(fa, rb)):
                if x != y:
                    return "NAL unit %d (type %d), element %d: FFmpeg's %s = %d, here %s = %d" % (
                        i, nal_type(ra), j, x[0], x[1], y[0], y[1])
            return "NAL unit %d (type %d): %d elements in FFmpeg's, %d here" % (i, nal_type(ra), len(fa), len(rb))
    # the order counts against the presentation times
    # (a raw stream has none: its reference pictures' order counts are
    # checked below only)
    pk = run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pts", "-of", "csv=p=0", path])
    pts = [int(x) for x in pk.split() if x.strip().lstrip("-").isdigit()]
    raw = not path.endswith((".mp4", ".mov", ".m4v", ".mkv", ".webm"))
    if raw:
        pts = list(range(len(pics)))
    elif len(pts) != len(pics):
        return "%d packets, %d pictures here" % (len(pts), len(pics))
    seq, groups = 0, []
    for i, p in enumerate(pics):
        idr, mmco5 = int(p[3]), int(p[12])
        # (a picture with mmco5 is output after the earlier ones, its
        # POC 0 in the sequence it starts)
        if idr or mmco5:
            seq += 1
        top, bottom = int(p[9]), int(p[10])
        groups.append((seq, 0 if mmco5 else min(top, bottom), pts[i]))
    order = sorted(range(len(pics)), key=lambda i: (groups[i][0], groups[i][1]))
    shown = [pts[i] for i in order]
    if not raw and shown != sorted(shown):
        k = next(i for i in range(1, len(shown)) if shown[i] < shown[i - 1])
        return "the order counts sort picture %d (pts %d) before pts %d" % (order[k - 1], shown[k - 1], shown[k])
    # the references after each reference picture's marking, against FFmpeg's
    # (ffprobe: one thread, whose lines come in order; ffmpeg's demuxing
    # thread's parser said nal_unit_type between the decoder's lines, and
    # av_log's state shared between them lost some)
    dbg = run(["ffprobe", "-hide_banner", "-loglevel", "repeat+debug", "-threads", "1", "-debug", "mmco",
               "-show_frames", "-of", "compact", es])
    # (the decoder's own lines: one context's, the one that says most; not
    # what avformat_find_stream_info decoded first)
    lines, started = [], False
    for l in dbg.splitlines():
        if "After avformat_find_stream_info()" in l:
            started = True
        m = re.match(r"\[h264 @ ([^\]]*)\] (.*)$", l)
        if started and m:
            lines.append((m.group(1), m.group(2)))
    ctx = max(set(c for c, _ in lines), key=lambda c: sum(1 for d, _ in lines if d == c)) if lines else None
    blocks, cur, state, after_mark = [], None, None, False
    for c, l in lines:
        if c != ctx:
            continue
        m = re.match(r"(\d+) fn:(-?\d+) poc:(-?\d+)", l)
        if l.startswith("no mmco here") or l.startswith("mmco:") or l.startswith("remove short"):
            after_mark = True
            continue
        if l.startswith("short term list:"):
            if cur is not None:
                blocks.append(cur)
            cur = {"short": [], "long": [], "post": after_mark}
            after_mark = False
            state = "short"
        elif l.startswith("long term list:"):
            state = "long"
        elif m and cur is not None:
            cur[state].append((int(m.group(2)), int(m.group(3))))
    if cur is not None:
        blocks.append(cur)
    post = [b for b in blocks if b["post"]]
    # ours: the references the picture after each reference picture sees
    def refs(p):
        out = {"short": [], "long": []}
        for r in p[2:]:
            f = r.split(":")
            (out["long"] if "L" in f[3:] else out["short"]).append((int(f[0]), min(int(f[1]), int(f[2]))))
        return out
    # (each frame of a gap in frame_num a marking of FFmpeg's, a list:
    # skipped)
    # (after an mmco5, until the next IDR, frame numbers only: FFmpeg keeps
    # the picture's POCs as decoded and counts the next ones from them,
    # 8.2.1 resets them)
    ours, skips, di, reset = [], [], 0, False
    for p in pics:
        g = int(p[14])
        if int(p[3]):
            reset = False
        if int(p[12]):
            reset = True
        if int(p[5]):
            r = refs(dpbs[di])
            r["frames_only"] = reset
            ours.append(r)
            skips.append(g)
            di += 1
    k2, aligned = 0, []
    for o, g in zip(ours, skips):
        k2 += g
        if k2 < len(post):
            aligned.append(post[k2])
        k2 += 1
    post = aligned
    n = min(len(post), len(ours))
    if n == 0:
        return "FFmpeg decoded nothing (-debug mmco): not compared"
    off = None
    for k in range(n):
        a_, b_ = post[k], ours[k]
        if [f for f, _ in a_["short"]] != [f for f, _ in b_["short"]] or len(a_["long"]) != len(b_["long"]):
            return "after reference picture %d: FFmpeg's short-term %s long-term %s, here %s %s" % (
                k, a_["short"], a_["long"], b_["short"], b_["long"])
        if b_["frames_only"]:
            continue
        for (fa, pa), (fb, pb) in zip(a_["short"] + a_["long"], b_["short"] + b_["long"]):
            if off is None:
                off = pa - pb
            if pa - pb != off:
                return "after reference picture %d: frame %d's POC %d in FFmpeg's (offset %d), %d here" % (k, fa, pa, off, pb)
    gaps = sum(int(p[14]) for p in pics)
    return "ok: %d NAL units, %d pictures, %d reference lists (FFmpeg's %d)%s" % (
        len(a), len(pics), n, len(post), ", %d frames of gaps" % gaps if gaps else "")

def main():
    args = sys.argv[1:]
    test = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "services", "media", "h264parse-test")
    if args[:1] == ["--test"]:
        test, args = args[1], args[2:]
    bad = 0
    for f in args:
        r = check(f, test)
        print("%s: %s" % (os.path.basename(f), r))
        bad |= not r.startswith("ok") and not r.startswith("refused") and not r.startswith("FFmpeg decoded nothing")
    sys.exit(1 if bad else 0)

main()
