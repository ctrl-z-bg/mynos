; The test ROMs' common code (tests/msx/rom): a cartridge of 16 KB at
; 0x4000; RESULTS where a ROM puts its results, 0xA5 at DONE once they
; are all there (openmsx.sh and msxtest.ml wait for it).
RESULTS equ 0C000h
DONE    equ 0C0FEh

        org 4000h
        db "AB"
        dw start
        ds 12, 0

; register E := A
wreg:   out (99h), a
        ld a, e
        or 80h
        out (99h), a
        ret

; HL: a list of (register, value), 0FFh ends it
regs:   ld a, (hl)
        cp 0FFh
        ret z
        ld e, a
        inc hl
        ld a, (hl)
        inc hl
        call wreg
        jr regs

; S#2 read from now on (R15 = 2)
s2:     ld a, 2
        ld e, 15
        jr wreg

; the vertical blank begins (S#2's VR: 0, then 1); S#2 read
vrise:  in a, (99h)
        and 40h
        jr nz, vrise
.on:    in a, (99h)
        and 40h
        jr z, .on
        ret

; the picture begins (VR: 1, then 0)
vfall:  call vrise
.off:   in a, (99h)
        and 40h
        jr nz, .off
        ret

; the VRAM address for writing: AHL (A: bits 16-14 into R14)
vwrite: push hl
        ld b, h
        rl b
        rla
        rl b
        rla
        and 7
        ld e, 14
        call wreg
        pop hl
        ld a, l
        out (99h), a
        ld a, h
        and 3Fh
        or 40h
        out (99h), a
        ret

; the same for reading
vread:  push hl
        ld b, h
        rl b
        rla
        rl b
        rla
        and 7
        ld e, 14
        call wreg
        pop hl
        ld a, l
        out (99h), a
        ld a, h
        and 3Fh
        out (99h), a
        ret

; A at IX, IX on
put8:   ld (ix+0), a
        inc ix
        ret

; HL at IX, IX on
put16:  ld (ix+0), l
        ld (ix+1), h
        inc ix
        inc ix
        ret

; the end: DONE, then waits
finish: ld a, 0A5h
        ld (DONE), a
.end:   jr .end
