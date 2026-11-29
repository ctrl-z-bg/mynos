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

; ---- the world of rooms (SPEC §B5, LIBRARY §L1): the compiler gives
; zw_room (the room's cells, RAM), zw_flags (a tile's flags, 256 bytes),
; zw_rooms_addr (each room's cells in ROM), zw_taken (a bit per cell and
; room: pickups taken), zw_cur, and the equates ZW_TOP8 (the first pixel
; row), ZW_H8 (the room's height in pixels), ZW_SIZE (its cells), ZW_TB
; (ZW_SIZE / 8), ZW_EMPTY (the empty tile)

;@@ zw_flags_at
; A = px, L = py: A = the flags of the tile under that pixel (0 outside the
; room). Clobbers C, DE, HL.
zw_flags_at:
    ld c,a
    ld a,l
    sub ZW_TOP8
    cp ZW_H8
    jr nc,.zero
    and 0xF8
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    ld a,c
    rrca
    rrca
    rrca
    and 31
    or l
    ld l,a
    ld de,zw_room
    add hl,de
    ld l,(hl)
    ld h,0
    ld de,zw_flags
    add hl,de
    ld a,(hl)
    ret
.zero:
    xor a
    ret

;@@ zw_tile_at
; A = px, L = py: A = the tile under that pixel (0 outside), HL = its cell's
; index in the room (row * 32 + column)
zw_tile_at:
    ld c,a
    ld a,l
    sub ZW_TOP8
    cp ZW_H8
    jr nc,.zero
    and 0xF8
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    ld a,c
    rrca
    rrca
    rrca
    and 31
    or l
    ld l,a
    push hl
    ld de,zw_room
    add hl,de
    ld a,(hl)
    pop hl
    ret
.zero:
    xor a
    ld h,a
    ld l,a
    ret

;@@ zw_span_v
;@deps zw_flags_at
;@ram zw_t_a 1
;@ram zw_t_y 1
;@ram zw_t_y1 1
;@ram zw_t_acc 1
; A = px, D = y0, E = y1: the OR of the flags down column px from y0 to y1
zw_span_v:
    ld (zw_t_a),a
    ld a,d
    ld (zw_t_y),a
    ld a,e
    ld (zw_t_y1),a
    xor a
    ld (zw_t_acc),a
.l: ld a,(zw_t_y)
    ld l,a
    ld a,(zw_t_a)
    call zw_flags_at
    ld hl,zw_t_acc
    or (hl)
    ld (hl),a
    ld a,(zw_t_y1)
    ld hl,zw_t_y
    sub (hl)
    jr c,.done
    cp 8
    jr c,.last
    ld a,(hl)
    add a,8
    ld (hl),a
    jr .l
.last:
    or a
    jr z,.done
    ld a,(zw_t_y1)
    ld (hl),a
    jr .l
.done:
    ld a,(zw_t_acc)
    ret

;@@ zw_span_h
;@deps zw_flags_at
;@ram zw_t_a 1
;@ram zw_t_y 1
;@ram zw_t_y1 1
;@ram zw_t_acc 1
; A = py, D = x0, E = x1: the OR of the flags along row py from x0 to x1
zw_span_h:
    ld (zw_t_a),a
    ld a,d
    ld (zw_t_y),a
    ld a,e
    ld (zw_t_y1),a
    xor a
    ld (zw_t_acc),a
.l: ld a,(zw_t_a)
    ld l,a
    ld a,(zw_t_y)
    call zw_flags_at
    ld hl,zw_t_acc
    or (hl)
    ld (hl),a
    ld a,(zw_t_y1)
    ld hl,zw_t_y
    sub (hl)
    jr c,.done
    cp 8
    jr c,.last
    ld a,(hl)
    add a,8
    ld (hl),a
    jr .l
.last:
    or a
    jr z,.done
    ld a,(zw_t_y1)
    ld (hl),a
    jr .l
.done:
    ld a,(zw_t_acc)
    ret

;@@ zw_set_cell
;@deps rt_vram_wr
; HL = a cell's index, A = the tile: the room's buffer and the screen
zw_set_cell:
    ld b,a
    push hl
    ld de,zw_room
    add hl,de
    ld (hl),b
    pop hl
    ld de,0x1800 + ZW_TOP8 * 4
    add hl,de
    di
    call rt_vram_wr
    ld a,b
    out (VDP_DATA),a
    ei
    ret

;@@ zw_load
; A = the room's number: its cells from the ROM into zw_room, the pickups
; taken there back to the empty tile
zw_load:
    ld (zw_cur),a
    ld l,a
    ld h,0
    add hl,hl
    ld de,zw_rooms_addr
    add hl,de
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    ld de,zw_room
    ld bc,ZW_SIZE
    ldir
    ld a,(zw_cur)
    ld hl,zw_taken
    ld de,ZW_TB
    or a
    jr z,.at
    ld b,a
.m: add hl,de
    djnz .m
.at:
    ld de,zw_room
    ld c,ZW_TB
.byte:
    ld a,(hl)
    ld b,8
.bit:
    rrca
    jr nc,.no
    push af
    ld a,ZW_EMPTY
    ld (de),a
    pop af
.no:
    inc de
    djnz .bit
    inc hl
    dec c
    jr nz,.byte
    ret

;@@ zw_show
;@deps rt_vcopy
; the room's buffer to the name table, under the top rows
zw_show:
    ld hl,zw_room
    ld de,0x1800 + ZW_TOP8 * 4
    ld bc,ZW_SIZE
    di
    call rt_vcopy
    ei
    ret

;@@ zw_tiles
;@deps rt_vcopy3
; the world's tiles (from pattern 128): their patterns and colours in the
; three banks of screen 2
zw_tiles:
    ld hl,zw_tile_pat
    ld de,128 * 8
    ld bc,zw_tile_col - zw_tile_pat
    di
    call rt_vcopy3
    ld hl,zw_tile_col
    ld de,0x2000 + 128 * 8
    ld bc,zw_tile_col - zw_tile_pat
    call rt_vcopy3
    ei
    ret
