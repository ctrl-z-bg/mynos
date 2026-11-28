; Zeta's own runtime routines (the rest is msxdsl's: README.md).

;@@ zt_dbg_dec
;@deps rt_utoa
;@ram rv_numbuf 5
; print HL (unsigned decimal) on the debugdevice, without a newline
zt_dbg_dec:
    call rt_utoa
    ld a,0x63
    out (DBG_MODE),a
    ld hl,rv_numbuf
    ld b,4
.z: ld a,(hl)
    cp '0'
    jr nz,.p
    inc hl
    djnz .z
.p: inc b
.o: ld a,(hl)
    out (DBG_DATA),a
    inc hl
    djnz .o
    ret

;@@ zt_dbg_sdec
;@deps zt_dbg_dec
; print HL (signed decimal) on the debugdevice, without a newline
zt_dbg_sdec:
    bit 7,h
    jp z,zt_dbg_dec
    ld a,0x63
    out (DBG_MODE),a
    ld a,'-'
    out (DBG_DATA),a
    xor a
    sub l
    ld l,a
    sbc a,a
    sub h
    ld h,a
    jp zt_dbg_dec

;@@ zt_dbg_nl
; a newline on the debugdevice
zt_dbg_nl:
    ld a,0x63
    out (DBG_MODE),a
    ld a,10
    out (DBG_DATA),a
    ret

;@@ zt_fdiv8
;@deps rt_sdiv8
; A = A // E, H = A % E, signed, rounded down (SPEC §A3: as at build time):
; rt_sdiv8's truncation, corrected when the remainder and E differ in sign
zt_fdiv8:
    push de
    call rt_sdiv8
    pop de
    ld c,a
    ld a,h
    or a
    jr z,.d
    xor e
    jp p,.d
    dec c
    ld a,h
    add a,e
    ld h,a
.d: ld a,c
    ret

;@@ zt_fdiv16
;@deps rt_sdiv16
; HL = HL // DE, DE = HL % DE, signed, rounded down
zt_fdiv16:
    push de
    call rt_sdiv16
    pop bc
    ld a,d
    or e
    ret z
    ld a,d
    xor b
    ret p
    dec hl
    ex de,hl
    add hl,bc
    ex de,hl
    ret

;@@ zt_input_poll
;@deps rt_joy
;@ram zt_in_cur 1
;@ram zt_in_prev 1
; the default controls (SPEC §B4), read once a frame by wait frame: the
; cursors and joystick 1 (UP 1, DOWN 2, LEFT 4, RIGHT 8), fire (space,
; trigger A: 16), fire2 (trigger B: 32); the last frame's in zt_in_prev
zt_input_poll:
    ld a,(zt_in_cur)
    ld (zt_in_prev),a
    xor a
    call rt_joy
    ld (zt_in_cur),a
    ret
