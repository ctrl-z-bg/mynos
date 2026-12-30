#!/usr/bin/env python3
"""atawrite.py: ata writes a PC's disk only when the administrator names it
(mynos-gqdz, services/ata/ata.ml), as ahcid (ahciwrite.py): a PC whose SATA
controller is in IDE mode shows its own disk to ata. The system's disk a virtio
one (VIRTIO=1), so ata's is a blank IDE disk on the primary master, its model
and serial set as a real drive's: refused without /etc/drivers/ahciwrite and
with a file naming other serials; with its serial written and read back; the
file removed, refused again; QEMU's trace: no write but those allowed. Then
the same disk with QEMU's own model (QEMU HARDDISK, a virtual machine's: the
tests' disks) written without the file.
Lines "users: ... ok" or "FAIL". The machine: machine.py. The PC's only."""
from machine import *

SERIAL, MODEL, SECTORS = "MYNOS-IDE-3", "ST500LM001 HN-M500MBB", 16384
ide = D + "/ide.img"
open(ide, "wb").write(bytes(SECTORS * 512))
img = disk({}, ["etc/drivers"])

def boot(n, model=MODEL):
    dev = "ide-hd,drive=i0,bus=ide.0,unit=0,serial=" + SERIAL + (",model=" + model if model else "")
    return Machine(img, n, qemu=["-drive", "file=%s,format=raw,if=none,id=i0" % ide, "-device", dev,
                                 "-trace", "ide_bus_exec_cmd", "-D", D + "/trace%d" % n], VIRTIO="1")

def as_root(m, *ops):
    """sata.byte's OPS on ata0, as the system's (sudo): {op: what came}"""
    m.typed += 1; n = m.typed; was = len(m.said()); asked = m.said().count("Password for")
    m.keys("sudo ocamlrun /usr/local/bin/sata.byte service=ata0 %s; echo done-$((%d + 1))\\n" % (" ".join(ops), n - 1))
    m.wait(r"Password for [^\n]*\Z|^done-%d$" % n, 20)
    if m.said().count("Password for") > asked:
        time.sleep(0.5 * slow); m.keys("cespass1\\n")
    m.wait(r"^done-%d$" % n, 90)
    t = m.said()[was:]
    return dict(re.findall(r"^sata: (\S+): (.*)$", t, re.M)), t

def off(m):
    m.keys("shutdown\\n")
    try: m.q.wait(60 * slow)
    except subprocess.TimeoutExpired: say("the machine powers off", False, m.said()[-600:]); m.end()

def writes(n):
    """the write commands (WRITE SECTORS, WRITE MULTIPLE) that reached the IDE disk in boot N"""
    try: return len(re.findall(r"cmd 0x(?:30|c5)\b", open(D + "/trace%d" % n, errors="replace").read()))
    except OSError: return -1

def pattern(lba, seed):
    b = bytearray(((lba * 31 + seed * 17 + i * 7) & 255) for i in range(512))
    h = ("ahci seed %d sector %d\n" % (seed, lba)).encode(); b[:len(h)] = h
    return bytes(b)

def same(r, *ops): return all(r.get(o) == "same" for o in ops)
def denied(r, op, why): return ("denied: ata0 is read only: " + why) in r.get(op, "")

m = boot(1)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 40)
log = m.type("log") + m.said()
say("ata finds the disk: model, serial, read only, in the log",
    re.search(r"ata: disk of %d sectors \(8 MB\) on the primary channel's master, service ata0: %s, serial %s, read only unless /etc/drivers/ahciwrite names it"
              % (SECTORS, re.escape(MODEL), SERIAL), log), log[-900:])

r, t = as_root(m, "write,0,1,1", "zero,0,1")
say("without /etc/drivers/ahciwrite: refused, and why", denied(r, "write,0,1,1", "no /etc/drivers/ahciwrite") and same(r, "zero,0,1"), t)

m.type("echo MYNOS-IDE > /etc/drivers/ahciwrite; echo MYNOS-IDE-33 >> /etc/drivers/ahciwrite")
r, t = as_root(m, "write,0,1,1", "zero,0,1")
say("a file naming other serials: refused, and why",
    denied(r, "write,0,1,1", "this disk's serial is not in /etc/drivers/ahciwrite") and same(r, "zero,0,1"), t)

m.type("echo other-machine > /etc/drivers/ahciwrite; echo '  %s  ' >> /etc/drivers/ahciwrite" % SERIAL)
r, t = as_root(m, "write,0,1,1", "write,100,40,2", "check,0,1,1", "check,100,40,2", "zero,1,99", "flush")
say("named: 1 and 40 sectors written and read back, the flush", r.get("write,0,1,1") == "ok" and r.get("write,100,40,2") == "ok"
    and same(r, "check,0,1,1", "check,100,40,2", "zero,1,99") and r.get("flush") == "ok", t)
log = m.type("log")
say("the first write said in the log, once", len(re.findall(r"ata: writing to %s %s, as /etc/drivers/ahciwrite allows" % (re.escape(MODEL), SERIAL), log)) == 1, log[-900:])

m.type("rm /etc/drivers/ahciwrite"); time.sleep(6)   # (the next reading: 5 s at most when idle)
r, t = as_root(m, "write,0,1,9", "check,0,1,1")
say("the file removed: refused again by the next reading", denied(r, "write,0,1,9", "no /etc/drivers/ahciwrite") and same(r, "check,0,1,1"), t)
off(m)
w = writes(1)
say("the disk got the writes allowed and no more", w >= 2 and w <= 5, "writes %d" % w)

want = bytearray(SECTORS * 512)
for lba, count, seed in ((0, 1, 1), (100, 40, 2)):
    for k in range(count): want[(lba + k) * 512:(lba + k + 1) * 512] = pattern(lba + k, seed)
got = open(ide, "rb").read()
bad = [i // 512 for i in range(0, len(want), 512) if got[i:i + 512] != want[i:i + 512]]
say("the image, from the host: the sectors written, nothing else", len(got) == len(want) and not bad, "sectors differing: %s" % bad[:20])

m = boot(2, model=None)
r, t = as_root(m, "write,300,2,7", "check,300,2,7", "flush")
log = m.type("log")
say("QEMU's own model: a virtual machine's disk, written without the file",
    r.get("write,300,2,7") == "ok" and same(r, "check,300,2,7") and "service ata0: QEMU HARDDISK, serial %s, a virtual machine's: writable" % SERIAL in log, t + log[-600:])
off(m)
finish(m)
