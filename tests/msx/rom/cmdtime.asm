; The V9938's commands timed (mynos-ccb.1), SCREEN 5: each started at the
; picture's start (the display off: at the vertical blank's), then S#2's
; CE polled, 37 T a poll; the polls counted, a word each at RESULTS: the
; display off, then on with the sprites off, then on with them on.
; check: 33 words, 0 bytes (the words within 3% of openMSX's)
        output "cmdtime.rom"
        include "lib.inc"

ACTIVE  equ 0C0FDh

; HL: 15 bytes for registers 32-46 (46 starts the command)
run:    push hl
        ld a, (ACTIVE)
        or a
        jr z, .vb
        call vfall
        jr .go
.vb:    call vrise
.go:    pop hl
        ld a, 32
        ld e, 17
        call wreg
        ld bc, 0F9Bh
        otir
        ld hl, 0
.poll:  inc hl
        in a, (99h)
        rrca
        jr c, .poll
        jp put16

; IY: commands (15 bytes each), 0FFh ends them
runall: ld a, (iy+0)
        cp 0FFh
        ret z
        push iy
        pop hl
        call run
        ld de, 15
        add iy, de
        jr runall

start:  di
        ld sp, 0F000h
        xor a
        ld (ACTIVE), a
        ld ix, RESULTS
        ld hl, scr5
        call regs
        call s2
        ld iy, cmds
        call runall
        ld a, 1
        ld (ACTIVE), a
        ld hl, on_nospr
        call regs
        ld iy, cmds
        call runall
        ld hl, on_spr
        call regs
        ld iy, cmds
        call runall
        jp finish

scr5:   db 0, 06h, 1, 00h, 2, 1Fh, 5, 0EFh, 11, 0, 6, 0Fh, 8, 0Ah, 9, 80h, 10, 0, 7, 0, 23, 0, 18, 0, 0FFh
on_nospr: db 1, 40h, 8, 0Ah, 0FFh
on_spr: db 1, 40h, 8, 08h, 0FFh

;       SX, SY, DX, DY, NX, NY                    CLR ARG CMD
cmds:   dw 0, 0, 0, 0, 64, 32
        db 11h, 0, 0C0h                           ; HMMV 32 bytes x 32
        dw 0, 0, 0, 0, 256, 8
        db 11h, 0, 0C0h                           ; HMMV 128 bytes x 8
        dw 0, 0, 0, 0, 16, 128
        db 11h, 0, 0C0h                           ; HMMV 8 bytes x 128
        dw 0, 0, 0, 0, 32, 32
        db 2, 0, 80h                              ; LMMV 32x32
        dw 0, 0, 128, 64, 64, 32
        db 0, 0, 0D0h                             ; HMMM 32 bytes x 32
        dw 0, 0, 64, 128, 32, 32
        db 0, 0, 90h                              ; LMMM 32x32
        dw 0, 0, 192, 100, 0, 32
        db 0, 0, 0E0h                             ; YMMM 32 bytes x 32
        dw 0, 0, 0, 0, 255, 100
        db 3, 0, 70h                              ; LINE, 256 pixels
        dw 0, 150, 0, 0, 0, 0
        db 7, 0, 60h                              ; SRCH, 256 pixels
        dw 0, 0, 0, 0, 32, 32
        db 2, 0, 88h                              ; LMMV 32x32, TIMP
        dw 0, 0, 0, 0, 256, 212
        db 0, 0, 0C0h                             ; HMMV, the whole page
        db 0FFh

        ds 8000h - $, 0FFh
