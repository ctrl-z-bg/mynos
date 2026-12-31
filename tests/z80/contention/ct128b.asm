; ct128b: contention timing on the 128K (mynos-frmu, tests/z80/contention.ml), bank 0 at
; 0xC000: ct48's loops, at 0x6000, 0x80xx and 0xC000 too. Each test: synced to an interrupt,
; a loop counts in HL until the next one; the count shown as 16 attribute cells (white: 1).
        org 0x8000
start:  di
        ld sp,0x8FF0
        ld hl,0x9100
        ld (hl),0x92
        ld de,0x9101
        ld bc,256
        ldir
        ld a,0x91
        ld i,a
        im 2
        ld a,0x10+0          ; bank 0 at 0xC000, ROM 1
        ld bc,0x7ffd
        out (c),a
        ld a,1
        out (0xfe),a            ; border blue
        ld hl,0x5800            ; attributes: all red paper (unwritten rows)
        ld de,0x5801
        ld bc,767
        ld (hl),0x10
        ldir
        ld hl,0x4000            ; pixels clear
        ld de,0x4001
        ld bc,6143
        ld (hl),0
        ldir
        ld hl,loops             ; the loops into contended memory too
        ld de,0x6000
        ld bc,loops_end-loops
        ldir
        ld hl,loops             ; and at 0xC000
        ld de,0xC000
        ld bc,loops_end-loops
        ldir
        ld iy,tests
        ld ix,0x5800
next:   ld e,(iy+0)
        ld d,(iy+1)
        ld a,d
        or e
        jr z,done
        ld (entry),de
        xor a
        ld (phase),a
        ei
        halt
        ld hl,0
        ld de,(entry)
        push de
        ret
cont:   ld b,16                 ; HL's 16 bits into 16 cells
        push ix
        pop de
bits:   add hl,hl
        ld a,0x00
        jr nc,zero
        ld a,0x38
zero:   ld (de),a
        inc de
        djnz bits
        ld de,32
        add ix,de
        inc iy
        inc iy
        jr next
done:   di
        halt
entry:  dw 0
phase:  db 0
tests:  dw 0x6000, loops                    ; inc hl / jr: contended, not
        dw 0x6000+(l2-loops), l2, 0xC000+(l2-loops)            ; in a,(c) 0x00FE
        dw 0x6000+(l3-loops), l3, 0xC000+(l3-loops)            ; 0x40FE
        dw 0x6000+(l4-loops), l4, 0xC000+(l4-loops)            ; 0x40FF
        dw 0x6000+(l5-loops), l5, 0xC000+(l5-loops)            ; 0x00FF
        dw 0x6000+(l6-loops), l6, 0xC000+(l6-loops)            ; ld a,(0x4000) reads
        dw 0x6000+(l7-loops), l7, 0xC000+(l7-loops)            ; push/pop, the stack at 0x7000
        dw 0
loops:  inc hl
        jr loops
l2:     ld bc,0x00fe
l2l:    in a,(c)
        inc hl
        jr l2l
l3:     ld bc,0x40fe
l3l:    in a,(c)
        inc hl
        jr l3l
l4:     ld bc,0x40ff
l4l:    in a,(c)
        inc hl
        jr l4l
l5:     ld bc,0x00ff
l5l:    in a,(c)
        inc hl
        jr l5l
l6:     ld a,(0x4000)
        ld (0x5000),a
        inc hl
        jr l6
l7:     ld sp,0x7000
l7l:    push hl
        pop hl
        inc hl
        jr l7l
loops_end:
        ds 0x9292-$
handler: push af
        ld a,(phase)
        or a
        jr nz,rec
        inc a
        ld (phase),a
        pop af
        ei
        ret
rec:    pop af
        pop de
        ld sp,0x8FF0
        jp cont
