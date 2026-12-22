# make.py: linktest.gb, a Game Boy test ROM for the link cable (mynos-wsnk,
# tests/emu/emutest_gblink.ml): it waits for 0xC001 not 0 (the test pokes
# it), then by 0xC000 drives the clock (not 0: SB 0x42, SC 0x81) or waits
# on the other's (0: SB 0x99, SC 0x80); the transfer done (SC's bit 7
# clear), the byte it received at 0xC002, and 1 at 0xC003. Interrupts off
# (the serial one only requested).  python3 tests/emu/gblink/make.py
import os
code = bytes([
    0xF3,                    # di
    0x31, 0xFE, 0xFF,        # ld sp,0xFFFE
    0xFA, 0x01, 0xC0,        # .start: ld a,(0xC001)
    0xB7,                    # or a
    0x28, 0xFA,              # jr z,.start
    0xFA, 0x00, 0xC0,        # ld a,(0xC000)
    0xB7,                    # or a
    0x28, 0x0A,              # jr z,.slave
    0x3E, 0x42, 0xE0, 0x01,  # ld a,0x42 / ldh (SB),a
    0x3E, 0x81, 0xE0, 0x02,  # ld a,0x81 / ldh (SC),a: our clock
    0x18, 0x08,              # jr .wait
    0x3E, 0x99, 0xE0, 0x01,  # .slave: ld a,0x99 / ldh (SB),a
    0x3E, 0x80, 0xE0, 0x02,  # ld a,0x80 / ldh (SC),a: theirs
    0xF0, 0x02,              # .wait: ldh a,(SC)
    0xE6, 0x80,              # and 0x80
    0x20, 0xFA,              # jr nz,.wait
    0xF0, 0x01,              # ldh a,(SB)
    0xEA, 0x02, 0xC0,        # ld (0xC002),a
    0x3E, 0x01,              # ld a,1
    0xEA, 0x03, 0xC0,        # ld (0xC003),a
    0x18, 0xFE,              # .done: jr .done
])
rom = bytearray(32768)
rom[0x100:0x104] = bytes([0x00, 0xC3, 0x50, 0x01])        # nop; jp 0x0150
rom[0x134:0x134 + 8] = b'LINKTEST'
rom[0x147] = 0x00                                          # ROM only
rom[0x148] = 0x00                                          # 32 KB
rom[0x149] = 0x00                                          # no RAM
rom[0x14D] = (-sum(rom[0x134:0x14D]) - (0x14D - 0x134)) & 0xFF   # the header's check
rom[0x150:0x150 + len(code)] = code
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'linktest.gb')
open(out, 'wb').write(rom)
print(out, len(code), 'bytes of code')
