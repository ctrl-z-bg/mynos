; The V9938's frames, fields, command flags and Graphics 6/7's VRAM, at
; RESULTS (mynos-ccb.2, .3): the polls of S#2 from a vertical blank's
; start to the next (40 T a poll), a word each: NTSC and PAL, 212 lines
; and 192; then bytes: S#2's EO from one frame to the next (xor), three
; times; S#2's TR, BD, CE (and 91h) at rest, during and after commands;
; Graphics 7's bytes as Graphics 4 sees them and the other way round; a
; pixel LMMV put in Graphics 7, seen in Graphics 4.
; check: 4 words, 22 bytes (the words within 1% of openMSX's)
        output "vdp.rom"
        include "lib.inc"

; A: R9; the polls of one frame (a word)
frame:  ld e, 9
        call wreg
        call vrise
        call vrise
        ld hl, 0
.a:     inc hl
        in a, (99h)
        and 40h
        jr nz, .a
.b:     inc hl
        in a, (99h)
        and 40h
        jr z, .b
        jp put16

; S#2's command flags
flags:  in a, (99h)
        and 91h
        jp put8

; HL: 15 bytes for registers 32-46
cmd:    ld a, 32
        ld e, 17
        call wreg
        ld bc, 0F9Bh
        otir
        ret

; the command's end
idle:   in a, (99h)
        rrca
        jr c, idle
        ret

start:  di
        ld sp, 0F000h
        ld ix, RESULTS
        ld hl, scr5
        call regs
        call s2
        ld a, 80h          ; 212 lines, NTSC
        call frame
        ld a, 82h          ; PAL
        call frame
        ld a, 02h          ; 192, PAL
        call frame
        ld a, 00h          ; 192, NTSC
        call frame
        ld a, 80h
        ld e, 9
        call wreg
        ; EO, three changes
        call vrise
        in a, (99h)
        ld c, a
        ld b, 3
.eo:    push bc
        call vrise
        pop bc
        in a, (99h)
        ld d, a
        xor c
        and 2
        call put8
        ld c, d
        djnz .eo
        ; the command flags: at rest, after HMMV, during and after an
        ; HMMC of 2 bytes, after LMCM of 2 pixels read, SRCH found, not
        call flags
        ld hl, c_hmmv
        call cmd
        call idle
        call flags
        ld hl, c_hmmc
        call cmd
        call flags
        ld a, 34h
        ld e, 44
        call wreg
        call flags
        ld hl, c_lmcm
        call cmd
        call flags
        ld a, 7
        ld e, 15
        call wreg
        in a, (99h)
        in a, (99h)
        call s2
        call flags
        ld hl, c_srch1
        call cmd
        call idle
        call flags
        ld hl, c_srch0
        call cmd
        call idle
        call flags
        ; SCREEN 8: 11h 22h 33h 44h at 0-3
        ld hl, scr8
        call regs
        xor a
        ld hl, 0
        call vwrite
        ld a, 11h
        out (98h), a
        ld a, 22h
        out (98h), a
        ld a, 33h
        out (98h), a
        ld a, 44h
        out (98h), a
        ; SCREEN 5: 0, 1, 10000h, 10001h read
        ld hl, scr5
        call regs
        xor a
        ld hl, 0
        call vread
        in a, (98h)
        call put8
        in a, (98h)
        call put8
        ld a, 1
        ld hl, 0
        call vread
        in a, (98h)
        call put8
        in a, (98h)
        call put8
        ; SCREEN 5: 55h 66h at 0, 77h at 10000h; SCREEN 8: 0-3 read
        xor a
        ld hl, 0
        call vwrite
        ld a, 55h
        out (98h), a
        ld a, 66h
        out (98h), a
        ld a, 1
        ld hl, 0
        call vwrite
        ld a, 77h
        out (98h), a
        ld hl, scr8
        call regs
        xor a
        ld hl, 0
        call vread
        in a, (98h)
        call put8
        in a, (98h)
        call put8
        in a, (98h)
        call put8
        in a, (98h)
        call put8
        ; SCREEN 8: LMMV of a pixel 5Ah at (3, 0); SCREEN 5: 10001h read
        ld hl, c_pix
        call cmd
        call idle
        ld hl, scr5
        call regs
        ld a, 1
        ld hl, 1
        call vread
        in a, (98h)
        call put8
        ; LMMV in SCREEN 5 at (2, 0): 0 and 1 read
        ld hl, c_pix5
        call cmd
        call idle
        xor a
        ld hl, 0
        call vread
        in a, (98h)
        call put8
        in a, (98h)
        call put8
        jp finish

scr5:   db 0, 06h, 1, 40h, 2, 1Fh, 5, 0EFh, 11, 0, 6, 0Fh, 8, 0Ah, 9, 80h, 10, 0, 7, 0, 23, 0, 18, 0, 0FFh
scr8:   db 0, 0Eh, 0FFh

;       SX, SY, DX, DY, NX, NY                    CLR ARG CMD
c_hmmv: dw 0, 0, 0, 0, 256, 2
        db 77h, 0, 0C0h                           ; rows 0-1: colour 7
c_hmmc: dw 0, 0, 0, 10, 4, 1
        db 12h, 0, 0F0h
c_lmcm: dw 0, 10, 0, 0, 2, 1
        db 0, 0, 0A0h
c_srch1: dw 0, 0, 0, 0, 0, 0
        db 7, 0, 60h                              ; colour 7: at x=0
c_srch0: dw 0, 0, 0, 0, 0, 0
        db 9, 0, 60h                              ; colour 9: none
c_pix:  dw 0, 0, 3, 0, 1, 1
        db 5Ah, 0, 80h
c_pix5: dw 0, 0, 2, 0, 1, 1
        db 0Ch, 0, 80h
        db 0FFh

        ds 8000h - $, 0FFh
