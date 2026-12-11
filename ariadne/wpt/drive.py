#!/usr/bin/env python3
"""Drive x86-64 MyNOS headless through QEMU's monitor: boot it to its
GUI and a Terminal, then type, move and click the mouse, take screenshots.

  drive.py boot TREE OUT          boot (QEMU stays running), gui, a Terminal
  drive.py do TREE OUT ACTION...  actions, in order:
      keys:TEXT  send:QEMU-KEY  click:X,Y  rclick:X,Y  mclick:X,Y  to:X,Y  down  up  wheel:N  sleep:S  shot:NAME  quit
The pointer's position is kept in OUT/pos (moves are relative).
Environment: DISK (the disk image), MEM (MB), KVM (set: -accel kvm),
VIRTIO (passed on to run-qemu.sh)."""
import os, socket, subprocess, sys, time

import hashlib
cmd, tree, out = sys.argv[1], os.path.abspath(sys.argv[2]), os.path.abspath(sys.argv[3])
os.makedirs(out, exist_ok=True)
log, pos_file = (os.path.join(out, n) for n in ("log", "pos"))
# the monitor's socket: a short path from the tree (a socket's path is at
# most 107 bytes), one for each output directory
os.chdir(tree)
os.makedirs("tmp-bench", exist_ok=True)
mon_path = "tmp-bench/mon-" + hashlib.sha1(out.encode()).hexdigest()[:10]

def mon(c):
    s = socket.socket(socket.AF_UNIX); s.connect(mon_path)
    s.sendall((c + "\n").encode()); time.sleep(0.15); s.close()

def get_pos():
    try: return [int(v) for v in open(pos_file).read().split()]
    except OSError: return [512, 384]

def to(x, y):
    px, py = get_pos(); dx, dy = x - px, y - py
    while dx or dy:
        sx, sy = max(-40, min(40, dx)), max(-40, min(40, dy))
        mon("mouse_move %d %d" % (sx, sy)); dx -= sx; dy -= sy
    open(pos_file, "w").write("%d %d" % (x, y))

def keys(t): subprocess.run([os.path.join(tree, "tools/type-keys.py"), mon_path, t], check=True)

def shot(name):
    ppm = os.path.join(out, name + ".ppm")
    mon("screendump " + ppm); time.sleep(1.5)
    subprocess.run(["python3", os.path.join(tree, "tools/ppm2png.py"), ppm,
                    os.path.join(out, name + ".png")], check=True)
    print(os.path.join(out, name + ".png"), flush=True)

if cmd == "boot":
    for f in (log, mon_path, pos_file):
        if os.path.exists(f): os.remove(f)
    ocamlrun = subprocess.check_output(["tools/ocamlrun-path.sh"], cwd=tree, text=True).strip()
    # (DRIVE_ARCH: aarch64 too, on a Pi with KVM; its pointer moved by
    # steps as here, a mouse, not the tablet)
    arch = os.environ.get("DRIVE_ARCH", "x86_64")
    env = dict(os.environ, ARCH=arch, NET="1", MEM=os.environ.get("MEM", "256"),
               DISK=os.environ.get("DISK", "system/disk.img"))
    if arch == "aarch64": env["POINTER"] = "mouse"
    x86 = arch != "aarch64"
    q = subprocess.Popen(["tools/run-qemu.sh", ocamlrun, "services/registry/registry",
                          "services/fs/memrofs/memrofsd", "system/ramdisk.dsk", "--"] +
                         (["-machine", "vmport=off"] if x86 else []) +
                         (["-accel", "kvm"] if os.environ.get("KVM") and x86 else []) +
                         ["-display", "none", "-serial", "null",
                          "-serial", "file:" + log, "-monitor", "unix:%s,server,nowait" % mon_path]
                         # (QEMU_EXTRA: more of QEMU's options, a host's USB camera with USB=1:
                         # -device usb-host,bus=xhci.0,port=3,hostbus=1,hostaddr=3)
                         + os.environ.get("QEMU_EXTRA", "").split(),
                         cwd=tree, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True)
    for _ in range(90):
        time.sleep(1)
        if os.path.exists(log) and b"mynos:/" in open(log, "rb").read(): break
    else:
        sys.exit("drive.py: MyNOS did not boot (QEMU: %s)" % ("running" if q.poll() is None else "exited %s" % q.returncode))
    keys("gui\\n"); time.sleep(12)
    to(20, 10); mon("mouse_button 1"); mon("mouse_button 0"); time.sleep(1)   # the menu
    to(40, 39); mon("mouse_button 1"); mon("mouse_button 0"); time.sleep(4)   # its Terminal
    to(400, 300); mon("mouse_button 1"); mon("mouse_button 0")
    print("qemu pid", q.pid, flush=True)
else:
    for a in sys.argv[4:]:
        k, _, v = a.partition(":")
        if k == "keys": keys(v)
        elif k in ("click", "to", "rclick", "mclick"):
            x, y = (int(n) for n in v.split(",")); to(x, y)
            if k == "click": mon("mouse_button 1"); mon("mouse_button 0")
            # (the secondary button, the middle one: QEMU's bits 2 and 4)
            if k == "rclick": mon("mouse_button 2"); mon("mouse_button 0")
            if k == "mclick": mon("mouse_button 4"); mon("mouse_button 0")
        elif k == "wheel": mon("mouse_move 0 0 %d" % int(v))
        elif k == "send": mon("sendkey " + v)
        elif k == "down": mon("mouse_button 1")
        elif k == "up": mon("mouse_button 0")
        elif k == "sleep": time.sleep(float(v))
        elif k == "shot": shot(v)
        elif k == "quit": mon("quit")
