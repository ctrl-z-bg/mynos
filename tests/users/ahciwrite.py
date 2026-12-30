#!/usr/bin/env python3
"""ahciwrite.py: ahcid writes a SATA disk only when the administrator names it
(mynos-85gq, services/ahci/ahcid.c): /etc/drivers/ahciwrite, a line of which is
the disk's serial. A blank disk on QEMU's AHCI controller (the PC's machine
with an ich9-ahci: q35's would take the system's IDE disk too), its serial set:
refused without the file, and with a file naming other serials; with its
serial, 1, 32 and 40 sectors (32 + 8: Block.write's requests) read back, a
request of 33 refused, the flush answered; the file removed, refused again;
after a new start the sectors are still there, and the host finds them in the
image, and nothing else. QEMU's trace counts the commands that reached the
disk: no write and no flush but those allowed.
Lines "users: ... ok" or "FAIL". The machine: machine.py. The PC's only."""
from machine import *

SERIAL, SECTORS = "MYNOS-SATA-7", 16384
sata = D + "/sata.img"
open(sata, "wb").write(bytes(SECTORS * 512))
img = disk({}, ["etc/drivers"])

def boot(n):
    return Machine(img, n, qemu=["-device", "ahci,id=sata", "-drive", "file=%s,format=raw,if=none,id=sd0" % sata,
                                 "-device", "ide-hd,drive=sd0,bus=sata.0,serial=" + SERIAL,
                                 "-trace", "ide_bus_exec_cmd", "-D", D + "/trace%d" % n])

def as_root(m, *ops):
    """sata.byte's OPS as the system's (sudo: its password once in five minutes): {op: what came}"""
    m.typed += 1; n = m.typed; was = len(m.said()); asked = m.said().count("Password for")
    m.keys("sudo ocamlrun /usr/local/bin/sata.byte %s; echo done-$((%d + 1))\\n" % (" ".join(ops), n - 1))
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

def commands(n, cmd):
    """how many times the ATA command CMD reached a disk in boot N (0x35, 0xea, 0x25: only ahcid's; ata's are others)"""
    try: return len(re.findall(r"cmd 0x%02x\b" % cmd, open(D + "/trace%d" % n, errors="replace").read()))
    except OSError: return -1

def pattern(lba, seed):
    b = bytearray(((lba * 31 + seed * 17 + i * 7) & 255) for i in range(512))
    h = ("ahci seed %d sector %d\n" % (seed, lba)).encode(); b[:len(h)] = h
    return bytes(b)

def same(r, *ops): return all(r.get(o) == "same" for o in ops)
def denied(r, op, why): return ("denied: ahci0 is read only: " + why) in r.get(op, "")

m = boot(1)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 40)
log = m.type("log") + m.said()
say("ahcid finds the disk: model, serial, read only, in the log",
    re.search(r"ahcid: AHCI [0-9a-f:.]+, port \d+: QEMU HARDDISK, serial %s, %d sectors \(8 MB\), read only unless /etc/drivers/ahciwrite names it, as ahci0" % (SERIAL, SECTORS), log), log[-900:])

r, t = as_root(m, "describe", "write,0,1,1", "zero,0,1")
say("its description: model and serial", "QEMU HARDDISK, serial %s;" % SERIAL in r.get("describe", "") and "Read only unless /etc/drivers/ahciwrite names this serial" in r.get("describe", ""), t)
say("without /etc/drivers/ahciwrite: refused, and why", denied(r, "write,0,1,1", "no /etc/drivers/ahciwrite") and same(r, "zero,0,1"), t)

# (an administrator writes it, without sudo: /etc/drivers is the administrators')
m.type("echo MYNOS-SATA > /etc/drivers/ahciwrite; echo ' MYNOS-SATA-77' >> /etc/drivers/ahciwrite; echo MYNOS-SATA-7x >> /etc/drivers/ahciwrite")
r, t = as_root(m, "write,0,1,1", "zero,0,1")
say("a file naming other serials (a prefix, longer ones): refused, and why",
    denied(r, "write,0,1,1", "this disk's serial is not in /etc/drivers/ahciwrite") and same(r, "zero,0,1"), t)

m.type("echo other-machine > /etc/drivers/ahciwrite; echo '  %s  ' >> /etc/drivers/ahciwrite" % SERIAL)
r, t = as_root(m, "write,0,1,1", "write,100,32,2", "write,200,40,3", "raw33,300", "check,0,1,1", "check,100,32,2", "check,200,40,3",
               "zero,300,33", "zero,1,99", "zero,132,68", "flush")
say("named: 1, 32 and 40 sectors written and read back", all(r.get(o) == "ok" for o in ("write,0,1,1", "write,100,32,2", "write,200,40,3"))
    and same(r, "check,0,1,1", "check,100,32,2", "check,200,40,3"), t)
say("a request of 33 sectors: refused, nothing written", r.get("raw33,300", "").startswith("invalid: sectors out of range") and same(r, "zero,300,33"), t)
say("the sectors around them untouched", same(r, "zero,1,99", "zero,132,68"), t)
say("the flush", r.get("flush") == "ok", t)
r, t = as_root(m, "write,500,2,4", "check,500,2,4")
log = m.type("log")                       # (the log once: the console has its lines too)
said = re.findall(r"ahcid: writing to QEMU HARDDISK %s, as /etc/drivers/ahciwrite allows" % SERIAL, log)
say("the first write of the start said in the log, once", r.get("write,500,2,4") == "ok" and same(r, "check,500,2,4") and len(said) == 1,
    "%d said\n%s" % (len(said), log[-900:]))

m.type("rm /etc/drivers/ahciwrite"); time.sleep(6)   # (the next reading: 5 s at most when idle)
r, t = as_root(m, "write,0,1,9", "check,0,1,1")
say("the file removed: refused again by the next reading", denied(r, "write,0,1,9", "no /etc/drivers/ahciwrite") and same(r, "check,0,1,1"), t)
off(m)
writes, flushes = commands(1, 0x35), commands(1, 0xea)
say("the disk got 5 writes (1, 1, 32 + 8, 1) and a flush, and no more", writes == 5 and flushes >= 1, "writes %d, flushes %d" % (writes, flushes))

want = bytearray(SECTORS * 512)
for lba, count, seed in ((0, 1, 1), (100, 32, 2), (200, 40, 3), (500, 2, 4)):
    for k in range(count): want[(lba + k) * 512:(lba + k + 1) * 512] = pattern(lba + k, seed)
got = open(sata, "rb").read()
bad = [i // 512 for i in range(0, len(want), 512) if got[i:i + 512] != want[i:i + 512]]
say("the image, from the host: the sectors written, nothing else", len(got) == len(want) and not bad, "sectors differing: %s" % bad[:20])

m = boot(2)
r, t = as_root(m, "check,0,1,1", "check,100,32,2", "check,200,40,3", "check,500,2,4", "write,0,1,5", "flush")
say("a new start: the sectors read back", same(r, "check,0,1,1", "check,100,32,2", "check,200,40,3", "check,500,2,4"), t)
say("and without the file: refused, its flush touches nothing", denied(r, "write,0,1,5", "no /etc/drivers/ahciwrite") and r.get("flush") == "ok", t)
off(m)
writes, flushes, reads = commands(2, 0x35), commands(2, 0xea), commands(2, 0x25)
say("the disk got reads, and no write, no flush", reads > 0 and writes == 0 and flushes == 0, "reads %d, writes %d, flushes %d" % (reads, writes, flushes))
say("the image unchanged", open(sata, "rb").read() == bytes(want), "")
finish(m)
