#!/usr/bin/env python3
"""The Hardware window on a PC of QEMU's (mynos-hb75; sec_hwsupport):
window.py MONITOR QMP DIR STICK, the graphical session starting.

The window opened from a Terminal, then devices plugged in and taken out
through QEMU's monitor; what it says of each at its left's bottom, by the
ground's colour: a smart card reader that no driver takes (red), a stick
that umsd drives (green), the stick taken out (grey: within 9 s, though
umsd waits 15 for it to come back); then its Drivers tab. A line each,
"hardware-window: WHAT: ok" or "not seen".
The pointer goes by QMP, to places (a tablet, or the vmmouse)."""
import json, os, socket, subprocess, sys, time

mon, qmp, tmp, stick = sys.argv[1:5]
slow = int(os.environ.get("SLOW", "1"))

def monitor(line):
    s = socket.socket(socket.AF_UNIX); s.connect(mon); s.settimeout(0.3)
    s.sendall((line + "\n").encode())
    try:
        while s.recv(4096): pass
    except OSError: pass
    s.close()

q = socket.socket(socket.AF_UNIX); q.connect(qmp); f = q.makefile("rw"); f.readline()
def ask(name, **a):
    f.write(json.dumps({"execute": name, "arguments": a}) + "\n"); f.flush()
    while True:
        r = json.loads(f.readline())
        if "return" in r or "error" in r: return
ask("qmp_capabilities")

def click(x, y):
    ask("input-send-event", events=[
        {"type": "abs", "data": {"axis": "x", "value": x * 32767 // 1023}},
        {"type": "abs", "data": {"axis": "y", "value": y * 32767 // 767}}])
    for down in (True, False):
        time.sleep(0.2)
        ask("input-send-event", events=[{"type": "btn", "data": {"down": down, "button": "left"}}])

def screen():
    p = tmp + "/hwwin.ppm"
    monitor("screendump " + p); time.sleep(0.3)
    d = open(p, "rb").read().split(b"\n", 3)
    w, h = map(int, d[1].split())
    return w, h, d[3]

def count(s, c, x0, y0, x1, y1):
    w, h, p = s
    if (w, h) != (1024, 768): return 0
    c = bytes([c >> 16, c >> 8 & 255, c & 255])
    return sum(p[(y * w + x) * 3:(y * w + x) * 3 + 3] == c for y in range(y0, y1, 2) for x in range(x0, x1, 4))

def wait(what, seconds, seen):
    end = time.time() + seconds * slow
    while time.time() < end:
        try:
            if seen(screen()):
                print("hardware-window: %s: ok" % what, flush=True); return True
        except (OSError, IndexError, ValueError): pass
        time.sleep(0.3)
    print("hardware-window: %s: not seen" % what, flush=True); return False

TITLE = 0x2D6CA2                                # a focused window's title, the accent
news = lambda c: lambda s: count(s, c, 140, 600, 460, 732) > 500   # (a strip: 320x42)

ok = wait("the welcome window", 60, lambda s: count(s, TITLE, 300, 80, 560, 94) > 300)
if ok:
    click(140, 428)                             # its Terminal button
    ok = wait("a terminal", 30, lambda s: count(s, TITLE, 300, 108, 700, 122) > 400)
if ok:
    time.sleep(2)
    subprocess.run(["tools/type-keys.py", mon, "hardware &\\n"])
    ok = wait("the window", 40, lambda s: count(s, 0x1B3A57, 480, 156, 720, 192) > 800)
if ok:
    time.sleep(3)
    monitor("device_add usb-ccid,bus=xhci.0,port=1.2,id=hwcard")
    wait("plugged in, no driver", 30, news(0xF9DEDC))
    monitor("drive_add 0 if=none,id=hwstick,file=%s,format=raw" % stick)
    monitor("device_add usb-storage,bus=xhci.0,port=4,drive=hwstick,id=hwstickdev")
    wait("plugged in, driven", 30, news(0xDDF0DE))
    monitor("device_del hwstickdev")
    wait("taken out", 9, news(0xDDE3E9))
    click(383, 209)
    wait("the drivers", 15, lambda s: count(s, TITLE, 310, 194, 460, 197) > 60)
