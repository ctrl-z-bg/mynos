#!/usr/bin/env python3
"""A USB device made of nothing but this script, for QEMU's usb-redir
(the usbredir protocol, 0.7): what QEMU's own devices lack for testing
usbd and the QEMU port's usb-host (mynos-z9hq).

  fakedev.py PORT|SOCKET [SECONDS [high] [loop]] &   (a TCP port, or a Unix socket's path)
  qemu... -device qemu-xhci -chardev socket,id=r,host=127.0.0.1,port=PORT
          -device usb-redir,chardev=r

Full speed, 1209:0001 "MyNOS test device"; with "high", high speed,
1209:0002, the same packets (one a millisecond: bInterval 4), for EHCI,
whose own ports take no full-speed device (mynos-3a9g.116.3.1.1); with
"miconly", interfaces 0 and 1 alone (a USB microphone, as a Pi's K38):
  interface 0, 1   a microphone: 48000 Hz, mono, 16 bits. Its samples
                   count: 0, 1, 2... (mod 65536): a hole is seen at once
  interface 2      a speaker: 48000 Hz, stereo, 16 bits, asynchronous, with
                   a feedback endpoint that asks for 48.0 frames a ms.
                   Played such a count (left: n, right: n), it says how many
                   samples came, and how often the count jumped
  interface 3      a HID of the vendor's: a 64-byte report sent (interrupt
                   OUT 04) comes back (interrupt IN 84) with each byte + 1
With "hub", a hub of 4 ports and nothing else (mynos-cp8r): 6 s after
its ports are powered, port 2 has an over-current for 2.5 s and port 3
for good, each cutting its port's power as a hub does; it tells when the
host powers them again (port 3: each time, the over-current cutting it
again).
With "hub3", a USB 3 hub of 4 ports (mynos-e35k.2), which refuses what is
a USB 2 hub's alone, and its ports until it is told its depth: port 1
has a device that is enabled by a reset, port 2 a link that is inactive,
which only a warm reset brings back; 6 s later port 3 has the
over-current of "hub"'s port 2, and port 4 gets a device. (The devices
themselves are not there: QEMU has none behind such a hub.)
With "lowkbd", a low-speed boot keyboard and nothing else (mynos-r9g1; QEMU's
own are full speed), its endpoint 0 of 8 bytes: it types "echo lowkeys" and
Enter once there is a file SOCKET.go.
With "quietmic", the microphone sends a 440 Hz tone at about -30 dB.
With "stereomic", the microphone has two channels: left the count, right
its negative (a card's two inputs told apart: Euterpe's tracks' inputs,
mynos-dchy.75).
What happened is told on standard output, a line at a time.
"""
import os, socket, struct, sys, time, select, math

HIGH = 'high' in sys.argv[3:]
LOOP = 'loop' in sys.argv[3:]            # its microphone sends what its speaker got: a cable from out to in
MICONLY = 'miconly' in sys.argv[3:]      # interfaces 0, 1 only: a USB microphone, no speaker, no HID (a Pi's K38)
STEREOMIC = 'stereomic' in sys.argv[3:]  # its microphone two channels: the count, its negative
QUIETMIC = 'quietmic' in sys.argv[3:]    # its microphone a 440 Hz tone at about -30 dB (a quiet singer: Euterpe's normalize)
HUB3 = 'hub3' in sys.argv[3:]            # a USB 3 hub of 4 ports
HUB = HUB3 or 'hub' in sys.argv[3:]              # a hub of 4 ports whose ports 2 and 3 have an over-current
LOWKBD = 'lowkbd' in sys.argv[3:]        # a low-speed keyboard
MIC_CH = 2 if STEREOMIC else 1
MIC_MPS = 196 if STEREOMIC else 100
IV = 4 if HIGH else 1                   # an isochronous endpoint's bInterval: a packet a ms

HELLO, CONNECT, _, RESET, IFACES, EPS, SET_CONF, GET_CONF, CONF_ST, SET_ALT, GET_ALT, ALT_ST, \
    ISO_START, ISO_STOP, ISO_ST, INT_START, INT_STOP, INT_ST = range(18)
CANCEL, CONTROL, BULK, ISO, INT = 21, 100, 101, 102, 103

def desc(*b): return bytes([len(b) + 1]) + bytes(b)
def u16(v): return v & 255, v >> 8
def rate(v): return v & 255, v >> 8 & 255, v >> 16

def audio_stream(iface, terminal, channels, ep, attr, mps, sync):
    d = desc(4, iface, 0, 0, 1, 2, 0, 0) + desc(4, iface, 1, 2 if sync else 1, 1, 2, 0, 0)
    d += desc(0x24, 1, terminal, 1, 1, 0)                              # AS general: PCM
    d += desc(0x24, 2, 1, channels, 2, 16, 1, *rate(48000))            # 16 bits, 48000 Hz
    d += desc(5, ep, attr, *u16(mps), IV, 0, sync) + desc(0x25, 1, 0, 0, 0, 0)
    return d + (desc(5, sync, 0x11, 3, 0, IV, 2, 0) if sync else b'')   # (high speed too: 10.14, a ms's)

HID_REPORT = bytes([6, 0, 0xFF, 9, 1, 0xA1, 1, 0x15, 0, 0x26, 0xFF, 0, 0x75, 8, 0x95, 64,
                    9, 1, 0x81, 2, 9, 1, 0x91, 2, 0xC0])
ac = desc(0x24, 2, 1, 1, 2, 0, MIC_CH, 3 if STEREOMIC else 0, 0, 0, 0) + desc(0x24, 3, 2, 1, 1, 0, 1, 0)         # mic -> USB
if not MICONLY:
    ac += desc(0x24, 2, 3, 1, 1, 0, 2, 3, 0, 0, 0) + desc(0x24, 3, 4, 1, 3, 0, 3, 0)    # USB -> speaker
if MICONLY: body = desc(4, 0, 0, 0, 1, 1, 0, 0) + desc(0x24, 1, 0, 1, *u16(9 + len(ac)), 1, 1) + ac
else: body = desc(4, 0, 0, 0, 1, 1, 0, 0) + desc(0x24, 1, 0, 1, *u16(10 + len(ac)), 2, 1, 2) + ac
body += audio_stream(1, 2, MIC_CH, 0x81, 0x05, MIC_MPS, 0)
if not MICONLY:
    body += audio_stream(2, 3, 2, 0x02, 0x05, 196, 0x83)
    body += desc(4, 3, 0, 2, 3, 0, 0, 0) + desc(0x21, 0x11, 1, 0, 1, 0x22, *u16(len(HID_REPORT)))
    body += desc(5, 0x84, 3, 64, 0, 4) + desc(5, 0x04, 3, 64, 0, 4)
CONFIG = desc(2, *u16(9 + len(body)), 2 if MICONLY else 4, 1, 0, 0x80, 50) + body
DEVICE = desc(1, 0, 2, 0, 0, 0, 64, *u16(0x1209), *u16(2 if HIGH else 1), 0, 1, 1, 2, 0, 1)
if HUB:
    body = desc(4, 0, 0, 1, 9, 0, 0, 0) + desc(5, 0x81, 3, 1, 0, 1)
    CONFIG = desc(2, *u16(9 + len(body)), 1, 1, 0, 0xE0, 50) + body
    DEVICE = desc(1, 0, 2, 9, 0, 0, 64, *u16(0x1209), *u16(3), 0, 1, 1, 2, 0, 1)
    HUB_DESC = desc(0x29, 4, 0x09, 0, 50, 100, 0, 0xFF)    # 4 ports, each its power and over-current; 100 ms to power good
if HUB3:
    body = desc(4, 0, 0, 1, 9, 0, 0, 0) + desc(5, 0x81, 0x13, 2, 0, 8) + desc(0x30, 0, 0, 2, 0)     # (as a VIA VL813's)
    CONFIG = desc(2, *u16(9 + len(body)), 1, 1, 0, 0xE0, 0) + body
    DEVICE = desc(1, 0, 3, 9, 0, 3, 9, *u16(0x1209), *u16(4), 0, 1, 1, 2, 0, 1)
    HUB_DESC = desc(0x2A, 4, 0x09, 0, 50, 0, 4, 0, 0, 0, 0)
if LOWKBD:
    HID_REPORT = bytes([5, 1, 9, 6, 0xA1, 1, 5, 7, 0x19, 0xE0, 0x29, 0xE7, 0x15, 0, 0x25, 1, 0x75, 1, 0x95, 8, 0x81, 2,
                        0x95, 1, 0x75, 8, 0x81, 1, 0x95, 6, 0x75, 8, 0x15, 0, 0x25, 101, 0x19, 0, 0x29, 101, 0x81, 0, 0xC0])
    body = desc(4, 0, 0, 1, 3, 1, 1, 0) + desc(0x21, 0x11, 1, 0, 1, 0x22, *u16(len(HID_REPORT))) + desc(5, 0x81, 3, 8, 0, 10)
    CONFIG = desc(2, *u16(9 + len(body)), 1, 1, 0, 0xA0, 50) + body
    DEVICE = desc(1, 0x10, 1, 0, 0, 0, 8, *u16(0x1209), *u16(5), 0, 1, 1, 2, 0, 1)
STRINGS = [None, 'MyNOS', 'MyNOS test device' + (' (high speed)' if HIGH else '')]

def say(*a): print('%.3f' % (time.time() - t0), *a, flush=True)
def epi(a): return (a & 0x80) >> 3 | a & 15

class Device:
    def __init__(self, s):
        self.s, self.buf = s, b''
        self.alt = {}
        self.mic = self.fb = None           # when the next packet is due
        self.n = 0                          # the microphone's count
        self.want = None; self.got = self.jumps = self.packets = self.empty = self.quiet = self.holes = 0
        self.sizes = {}; self.where = []; self.trips = []; self.fifo = []
        self.back = []; self.asked = False; self.hid = 0
        self.seq = 1
        self.head = '<III'
        self.keys = [k for c in 'echo lowkeys\n' for k in (44 if c == ' ' else 40 if c == '\n' else ord(c) - 93, 0)]; self.key_at = 0
        # (hub) each port's status and changes; its change bitmap not yet read
        self.ps = [0] * 5; self.pc = [0] * 5; self.bitmap = 0
        self.depth = None; self.in3 = [None, 'wait', 'dead', None, None]
        self.oc = [False] * 5; self.oc_at = None; self.oc_end = None; self.asked_power = [0] * 5
    def put(self, kind, body, ident=0):
        self.s.sendall(struct.pack('<III' if kind == HELLO else '<IIQ', kind, len(body), ident) + body)
    def hello(self):
        self.put(HELLO, b'fakedev'.ljust(64, b'\0') + struct.pack('<I', 1 << 1 | 7 << 4))    # (QEMU's xHCI wants all of these; 64-bit ids after the hellos)
    def tell(self):
        if LOWKBD:
            self.put(IFACES, struct.pack('<I', 1) + bytes(32) + bytes([3]).ljust(32, b'\0') + bytes([1]).ljust(32, b'\0') +
                     bytes([1]).ljust(32, b'\0'))
            t, iv, mps = [255] * 32, [0] * 32, [0] * 32
            t[0] = t[16] = 0; mps[0] = mps[16] = 8
            t[epi(0x81)], mps[epi(0x81)], iv[epi(0x81)] = 3, 8, 10
            self.put(EPS, bytes(t) + bytes(iv) + bytes(32) + struct.pack('<32H', *mps))
            return
        if HUB:
            self.put(IFACES, struct.pack('<I', 1) + bytes([0]).ljust(32, b'\0') + bytes([9]).ljust(32, b'\0') +
                     bytes(32) + bytes(32))
            t, iv, itf, mps = [255] * 32, [0] * 32, [0] * 32, [0] * 32
            t[0] = t[16] = 0; mps[0] = mps[16] = 512 if HUB3 else 64
            t[epi(0x81)], mps[epi(0x81)], iv[epi(0x81)] = (3, 2, 8) if HUB3 else (3, 1, 1)
            self.put(EPS, bytes(t) + bytes(iv) + bytes(itf) + struct.pack('<32H', *mps))
            return
        n = 4
        self.put(IFACES, struct.pack('<I', n) + bytes([0, 1, 2, 3]).ljust(32, b'\0') +
                 bytes([1, 1, 1, 3]).ljust(32, b'\0') + bytes([1, 2, 2, 0]).ljust(32, b'\0') + bytes(32))
        t, iv, itf, mps = [255] * 32, [0] * 32, [0] * 32, [0] * 32
        def ep(a, type_, i, m, v):
            t[epi(a)], itf[epi(a)], mps[epi(a)], iv[epi(a)] = type_, i, m, v
        ep(0, 0, 0, 64, 0); ep(0x80, 0, 0, 64, 0)
        ep(0x84, 3, 3, 64, 4); ep(0x04, 3, 3, 64, 4)
        n = 8 if HIGH else 1              # (QEMU's usb-redir takes it in microframes at high speed)
        if self.alt.get(1): ep(0x81, 1, 1, MIC_MPS, n)
        if self.alt.get(2): ep(0x02, 1, 2, 196, n); ep(0x83, 1, 2, 3, n)
        self.put(EPS, bytes(t) + bytes(iv) + bytes(itf) + struct.pack('<32H', *mps))
    def connect(self):
        self.tell()
        self.put(CONNECT, struct.pack('<BBBBHHH', 0 if LOWKBD else 3 if HUB3 else 2 if HIGH else 1, 0, 0, 0, 0x1209, 5 if LOWKBD else 4 if HUB3 else 2 if HIGH else 1, 0x100))
    def hub3_reset(self):                   # (as the BIOS, then the system, find it)
        if not HUB3: return
        say('hub3: reset')
        self.ps = [0] * 5; self.pc = [0] * 5; self.bitmap = 0; self.oc_at = self.oc_end = None
        self.depth = None; self.in3 = [None, 'wait', 'dead', None, None]
    def hub3_control(self, typ, req, val, idx, ln):
        """a USB 3 hub's class requests (USB 3.2, 10.16); None: refused"""
        if typ == 0xA0 and req == 6: return HUB_DESC if val == 0x2A00 else None
        if typ == 0xA0 and req == 0: return b'\0\0\0\0'
        if typ == 0x20 and req == 12:
            self.depth = val; say('hub3: depth %d' % val); return b''
        if typ == 0x20: return b''
        if self.depth is None or not 1 <= idx <= 4:
            say('hub3: port %d asked before the depth' % idx); return None
        if typ == 0xA3 and req == 0:                           # (power bit 9, the link's state bits 5-8)
            return struct.pack('<HH', self.ps[idx], self.pc[idx])
        if typ != 0x23: return None
        if req == 3 and val == 8:                              # PORT_POWER
            if self.ps[idx] & 0x200: return b''
            if self.in3[idx] == 'over': say('hub3: port %d powered again' % idx)
            self.ps[idx] = 0x200 | (6 << 5 if self.in3[idx] == 'dead' else 1 if self.in3[idx] == 'wait' else 5 << 5)
            if self.in3[idx] == 'wait': self.pc[idx] |= 1
            if self.oc_at is None and all(self.ps[k] & 0x200 for k in range(1, 5)): self.oc_at = time.time() + 6
        elif req == 3 and val in (4, 28):                      # PORT_RESET, BH_PORT_RESET
            warm = val == 28
            self.pc[idx] |= 0x20 | 0x10 if warm else 0x10
            if self.in3[idx] == 'dead' and warm: self.in3[idx] = 'wait'; self.pc[idx] |= 1 | 0x40
            if self.in3[idx] == 'wait': self.ps[idx] = 0x203
            say('hub3: port %d: %s reset%s' % (idx, 'warm' if warm else 'hot', ', enabled' if self.ps[idx] & 2 else ''))
        elif req == 1 and val in (16, 19, 20, 25, 26, 29):     # the changes USB 3 has
            self.pc[idx] &= ~{16: 1, 19: 8, 20: 0x10, 25: 0x40, 26: 0x80, 29: 0x20}[val]
        else:
            say('hub3: port %d: request %d of feature %d refused' % (idx, req, val)); return None
        return b''
    def due3(self, now):
        if self.oc_at is not None and now >= self.oc_at:
            self.oc_at = float('inf'); self.oc_end = now + 2.5; self.in3[3] = 'over'
            say('hub3: port 3: over-current, its power cut; port 4: a device')
            self.ps[3] = 8; self.pc[3] |= 8; self.notify(3)
            self.in3[4] = 'wait'; self.ps[4] = 0x201; self.pc[4] |= 1; self.notify(4)
        if self.oc_end is not None and now >= self.oc_end:
            self.oc_end = None; self.ps[3] &= ~8; self.pc[3] |= 8; self.notify(3)
    def hub_control(self, typ, req, val, idx, ln):
        """a hub's class requests (USB 2.0, 11.24): its descriptor, its
        ports' status, their power and changes"""
        if typ == 0xA0 and req == 6: return HUB_DESC
        if typ == 0xA0 and req == 0: return b'\0\0\0\0'
        if typ == 0x20: return b''
        if typ == 0xA3 and req == 0 and 1 <= idx <= 4: return struct.pack('<HH', self.ps[idx], self.pc[idx])
        if typ == 0x23 and 1 <= idx <= 4:
            if req == 3 and val == 8:                          # SET_FEATURE PORT_POWER
                if self.oc[idx]:
                    self.asked_power[idx] += 1
                    say('hub: port %d powered during its over-current (%d): cut again' % (idx, self.asked_power[idx]))
                    self.pc[idx] |= 8; self.notify(idx)
                else:
                    if not self.ps[idx] & 0x100 and self.oc_at is not None and idx in (2, 3): say('hub: port %d powered again' % idx)
                    self.ps[idx] |= 0x100
                    if self.oc_at is None and all(self.ps[k] & 0x100 for k in range(1, 5)): self.oc_at = time.time() + 6
            elif req == 3 and val == 4: self.pc[idx] |= 0x10                # (a reset: nothing there)
            elif req == 1 and val == 8: self.ps[idx] &= ~0x100
            elif req == 1 and 16 <= val <= 20: self.pc[idx] &= ~(1 << (val - 16))
            return b''
        return None
    def notify(self, n):
        self.bitmap |= 1 << n; self.hub_report()
    def hub_report(self):
        if self.asked and self.bitmap:
            b = struct.pack('<H', self.bitmap) if HUB3 else bytes([self.bitmap & 0xFF])
            self.put(INT, struct.pack('<BBH', 0x81, 0, len(b)) + b, self.seq); self.seq += 1
            self.bitmap = 0                 # (usbredir keeps the endpoint read: no new start awaited)
    def control(self, ident, h, data):
        ep, req, typ, st, val, idx, ln = h
        out, st = b'', 0
        hub = (self.hub3_control if HUB3 else self.hub_control)(typ, req, val, idx, ln) if HUB and typ & 0x60 == 0x20 else None
        if hub is not None: out = hub
        elif HUB3 and typ & 0x60 == 0x20: st = 4
        elif typ == 0x80 and req == 6:
            k, i = val >> 8, val & 255
            if k == 1: out = DEVICE
            elif k == 2: out = CONFIG
            elif k == 3: out = desc(3, 9, 4) if i == 0 else \
                (lambda b: bytes([len(b) + 2, 3]) + b)(STRINGS[i].encode('utf-16le')) if i < len(STRINGS) else b''
            if not out: st = 4                                          # stall
        elif typ == 0x81 and req == 6 and val >> 8 == 0x22: out = HID_REPORT
        elif typ & 0x60 == 0x20: out = bytes(ln) if typ & 0x80 else b''   # a class's: agreed to
        elif typ in (0x80, 0x81, 0x82) and req == 0: out = b'\0\0'
        elif typ in (0, 1, 2) and req in (1, 3): pass
        else: st = 4
        out = out[:ln]
        n = len(out) if typ & 0x80 else ln
        self.put(CONTROL, struct.pack('<BBBBHHH', ep, req, typ, st, val, idx, n) + out, ident)
    def played(self, d):
        self.packets += 1
        if not d: self.empty += 1
        elif self.mic is not None:          # (looped back by the host: how long its samples took)
            l = struct.unpack('<H', d[:2])[0]
            if l: self.trips.append((self.n - l) & 0xFFFF)
        if LOOP and self.mic is not None:   # (while the microphone runs: a cable has no memory)
            self.fifo.extend(l for l, _ in struct.iter_unpack('<HH', d[:len(d) & ~3]))
        for l, r in struct.iter_unpack('<HH', d[:len(d) & ~3]):
            if l == 0 and r == 0 and self.want != 0: self.quiet += 1; continue
            if self.want is not None: self.holes += self.quiet          # (silence before and after it: no hole)
            self.quiet = 0
            if self.want is not None and (l != self.want or r != l):
                self.jumps += 1
                self.sizes[(l - self.want) & 0xFFFF] = self.sizes.get((l - self.want) & 0xFFFF, 0) + 1
                if (l - self.want) & 0xFFFF == 0xFFFF and len(self.where) < 8: self.where.append((self.got, self.packets, len(d) // 4))
                if self.jumps < 6: say('speaker: jump: %d, wanted %d, at sample %d' % (l, self.want, self.got))
            self.want = l + 1 & 0xFFFF
            self.got += 1
    def trip_tally(self):                   # (the microphone stopped: its samples' way back)
        t = sorted(self.trips[len(self.trips) // 4:])        # (the first quarter: settling)
        if t: say('speaker: the microphone\'s samples back after %d / %d / %d samples (least, median, most)' %
                  (t[0], t[len(t) // 2], t[-1]))
        self.trips = []
    def tally(self):
        if self.packets:
            say('speaker: %d samples, %d jumps, %d of silence between; %d packets, %d empty' %
                (self.got, self.jumps, self.holes, self.packets, self.empty))
            if self.sizes:
                say('speaker: the jumps, by size: ' + ', '.join('%+d x %d' % (k if k < 32768 else k - 65536, v)
                    for k, v in sorted(self.sizes.items(), key=lambda kv: -kv[1])[:6]))
            if self.where: say('speaker: a sample again at (sample, packet, its frames): %s' % self.where)
        self.sizes = {}; self.where = []; self.trips = []
        self.want = None; self.got = self.jumps = self.packets = self.empty = self.quiet = self.holes = 0
    def message(self, kind, ident, b):
        if kind == HELLO: self.connect()
        elif kind == RESET: self.alt = {}; self.mic = self.fb = None; self.back = []; self.asked = False; self.hub3_reset()
        elif kind == SET_CONF:
            self.alt = {}; self.tell(); self.put(CONF_ST, bytes([0, b[0]]), ident)
        elif kind == GET_CONF: self.put(CONF_ST, bytes([0, 1]), ident)
        elif kind == SET_ALT:
            i, a = b
            if i == 2: self.tally()
            self.alt[i] = a; say('interface %d: setting %d' % (i, a))
            if i == 1 and a == 0: self.trip_tally()
            self.tell(); self.put(ALT_ST, bytes([0, i, a]), ident)
        elif kind == GET_ALT: self.put(ALT_ST, bytes([0, b[0], self.alt.get(b[0], 0)]), ident)
        elif kind == ISO_START:
            if b[0] == 0x81: self.mic = time.time()
            if b[0] == 0x83: self.fb = time.time()
            self.put(ISO_ST, bytes([0, b[0]]), ident)
        elif kind == ISO_STOP:
            if b[0] == 0x81: self.mic = None
            if b[0] == 0x83: self.fb = None
            self.put(ISO_ST, bytes([0, b[0]]), ident)
        elif kind in (INT_START, INT_STOP):
            self.put(INT_ST, bytes([0, b[0]]), ident)
            self.asked = kind == INT_START
            if HUB: self.hub_report()
            else: self.reports()
        elif kind == CONTROL: self.control(ident, struct.unpack('<BBBBHHH', b[:10]), b[10:])
        elif kind == ISO and b[0] == 0x02: self.played(b[4:])
        elif kind == INT and b[0] == 0x04:
            d = b[4:]
            self.hid += 1
            if self.hid in (1, 50): say('hid: report %d came (%d bytes)' % (self.hid, len(d)))
            self.put(INT, struct.pack('<BBH', 0x04, 0, len(d)), ident)
            self.back.append(bytes(x + 1 & 255 for x in d)); self.reports()
        elif kind == CANCEL: pass
    # the reports back, kept until the host reads the endpoint, as a device
    # does (QEMU drops one that comes before it has asked)
    def reports(self):
        while self.asked and self.back:
            d = self.back.pop(0)
            self.put(INT, struct.pack('<BBH', 0x84, 0, len(d)) + d, self.seq); self.seq += 1
    def due(self):
        now = time.time()
        if LOWKBD and self.asked and self.keys and now >= self.key_at and os.path.exists(sys.argv[1] + '.go'):
            self.key_at = now + 0.03
            self.put(INT, struct.pack('<BBH', 0x81, 0, 8) + bytes([0, 0, self.keys.pop(0), 0, 0, 0, 0, 0]), self.seq); self.seq += 1
            if not self.keys: say('lowkbd: typed')
        if HUB3: self.due3(now)
        elif HUB and self.oc_at is not None and now >= self.oc_at:
            self.oc_at = float('inf')
            for n in (2, 3):
                say('hub: port %d: over-current, its power cut' % n)
                self.oc[n] = True; self.ps[n] = (self.ps[n] & ~0x100) | 8; self.pc[n] |= 8; self.notify(n)
            self.oc_end = now + 2.5
        if HUB and not HUB3 and self.oc_end is not None and now >= self.oc_end:
            self.oc_end = None
            say('hub: port 2: the over-current over')
            self.oc[2] = False; self.ps[2] &= ~8; self.pc[2] |= 8; self.notify(2)
        while self.mic is not None and self.mic <= now:
            if LOOP:
                k = min(48, len(self.fifo))
                d = struct.pack('<48H', *(self.fifo[:k] + [0] * (48 - k))); del self.fifo[:k]
            elif QUIETMIC: d = struct.pack('<48h', *(int(1036 * math.sin(2 * math.pi * 440 * (self.n + i) / 48000)) for i in range(48)))
            elif STEREOMIC: d = struct.pack('<96H', *(v for i in range(48) for v in ((self.n + i) & 0xFFFF, -(self.n + i) & 0xFFFF)))
            else: d = struct.pack('<48H', *((self.n + i) & 0xFFFF for i in range(48)))
            self.n += 48; self.mic += 0.001
            self.put(ISO, struct.pack('<BBH', 0x81, 0, len(d)) + d, self.seq); self.seq += 1
        while self.fb is not None and self.fb <= now:
            self.fb += 0.004
            self.put(ISO, struct.pack('<BBH', 0x83, 0, 3) + (48 << 14).to_bytes(3, 'little'), self.seq); self.seq += 1
    def run(self, end):
        self.hello()
        while time.time() < end:
            busy = self.mic is not None or self.fb is not None
            if select.select([self.s], [], [], 0.001 if busy else 0.02 if LOWKBD else 0.2)[0]:
                b = self.s.recv(65536)
                if not b: return
                self.buf += b
                while len(self.buf) >= (h := struct.calcsize(self.head)):
                    k, n, i = struct.unpack(self.head, self.buf[:h])
                    if len(self.buf) < h + n: break
                    m, self.buf = self.buf[h:h + n], self.buf[h + n:]
                    if k == HELLO: self.head = '<IIQ'
                    self.message(k, i, m)
            self.due()

t0 = time.time()
end = t0 + float(sys.argv[2] if len(sys.argv) > 2 else 3600)
if '/' in sys.argv[1]: srv = socket.create_server(sys.argv[1], family=socket.AF_UNIX)
else: srv = socket.create_server(('127.0.0.1', int(sys.argv[1])))
srv.settimeout(max(1, end - time.time()))
c, _ = srv.accept()
if c.family == socket.AF_INET: c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
d = Device(c)
try: d.run(end)
except ConnectionError: pass         # (QEMU ended)
d.tally()
if HUB3: say('hub3: port 3 %s' % ('powered' if d.ps[3] & 0x200 else 'unpowered'))
elif HUB: say('hub: port 2 %s; port 3 powered %d times during its over-current' %
            ('powered' if d.ps[2] & 0x100 else 'unpowered', d.asked_power[3]))
