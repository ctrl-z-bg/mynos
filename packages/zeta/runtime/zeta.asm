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
; room). zw_flags is page-aligned. Clobbers C, DE, HL.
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
    ld h,zw_flags >> 8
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
; A = px, D = y0, E = y1: the OR of the flags down column px from row y0 to
; row y1 (pixels, inclusive); y0 outside the room gives 0, y1 is clipped to
; the room (msxdsl's World.span_v). Clobbers BC, DE, HL.
zw_span_v:
    ld c,a
    ld a,d
    sub ZW_TOP8
    cp ZW_H8
    jr nc,.zero
    and 0xF8
    ld d,a              ; the first row, x 8
    ld a,e
    sub ZW_TOP8
    jr nc,.in
    ld a,255            ; y1 above the room: wrapped, to the bottom
.in:
    cp ZW_H8
    jr c,.ok
    ld a,ZW_H8 - 1
.ok:
    and 0xF8
    sub d
    jr c,.zero
    rrca
    rrca
    rrca
    inc a
    ld b,a              ; rows
    ld l,d
    ld h,0
    add hl,hl
    add hl,hl           ; row x 32
    ld a,c
    rrca
    rrca
    rrca
    and 31
    or l
    ld l,a
    ld de,zw_room
    add hl,de
    ex de,hl            ; DE = the cell
    ld h,zw_flags >> 8
    ld c,0
.row:
    ld a,(de)
    ld l,a
    ld a,c
    or (hl)
    ld c,a
    ld a,e
    add a,32
    ld e,a
    jr nc,.nc
    inc d
.nc:
    djnz .row
    ld a,c
    ret
.zero:
    xor a
    ret

;@@ zw_span_h
; A = py, D = x0, E = x1: the OR of the flags along row py from column x0
; to column x1 (pixels, inclusive; x1 < x0: to the right edge); 0 outside
; the room. Clobbers BC, DE, HL.
zw_span_h:
    sub ZW_TOP8
    cp ZW_H8
    jr nc,.zero
    and 0xF8
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl           ; row x 32
    ld a,d
    rrca
    rrca
    rrca
    and 31
    ld c,a              ; the first column
    or l
    ld l,a
    ld a,e
    cp d
    jr nc,.ok
    ld a,255
.ok:
    rrca
    rrca
    rrca
    and 31
    sub c
    inc a
    ld b,a              ; columns
    ld de,zw_room
    add hl,de
    ex de,hl
    ld h,zw_flags >> 8
    ld c,0
.col:
    ld a,(de)
    ld l,a
    ld a,c
    or (hl)
    ld c,a
    inc de
    djnz .col
    ld a,c
    ret
.zero:
    xor a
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
; A = the room's number: its cells from the ROM (in runs) into zw_room,
; the pickups taken there back to the empty tile (a byte of zw_taken at a time: most
; are 0)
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
.run:                       ; the room in runs: a count, a tile; 0 ends
    ld a,(hl)
    or a
    jr z,.end
    ld b,a
    inc hl
    ld a,(hl)
    inc hl
.put:
    ld (de),a
    inc de
    djnz .put
    jr .run
.end:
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
    or a
    jr nz,.bits
    ld a,e              ; none taken in these 8 cells
    add a,8
    ld e,a
    jr nc,.next
    inc d
    jr .next
.bits:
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
.next:
    inc hl
    dec c
    jr nz,.byte
    ret

;@@ zw_show
;@deps rt_vdp_blank
;@ram zw_pending 1
; a new room in the buffer: the display off now (no frame shows the old
; room with the new actors), the upload at the next frame's start
; (zw_present), msxdsl's room change in two frames
zw_show:
    ld a,1
    ld (zw_pending),a
    di
    xor a
    call rt_vdp_blank
    ei
    ret

;@@ zw_present
;@deps rt_vdp_blank rt_vram_wr zw_show
; the pending room's buffer to the name table, under the top rows, with
; the display off (otir's speed), then the display on
zw_present:
    ld a,(zw_pending)
    or a
    ret z
    xor a
    ld (zw_pending),a
    di
    ld hl,0x1800 + ZW_TOP8 * 4
    call rt_vram_wr
    ld hl,zw_room
    ld c,VDP_DATA
    ld a,ZW_SIZE >> 8
    or a
    jr z,.part
.page:
    ld b,0
    otir
    dec a
    jr nz,.page
.part:
    ld b,ZW_SIZE & 255
    inc b
    dec b
    jr z,.on
    otir
.on:
    ld a,1
    call rt_vdp_blank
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

;@@ zw_forget
; every pickup and door of every room back (level.start, a new game)
zw_forget:
    ld hl,zw_taken
    ld bc,ZW_TAKEN
.l: ld (hl),0
    inc hl
    dec bc
    ld a,b
    or c
    jr nz,.l
    ret

;@@ zw_anim
;@deps rt_vcopy3
; A = a tile of the world's tiles (its number in the sheet), HL = the
; animated tile's pattern address: that tile's 8 bytes there, in the three
; banks of screen 2
zw_anim:
    ex de,hl
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld bc,zw_tile_pat
    add hl,bc
    ld bc,8
    di
    call rt_vcopy3
    ei
    ret

;@@ zt_fill
;@deps rt_vfill
; HL = a VRAM address, A = the byte, D = how many (fill's rows)
zt_fill:
    ld e,a
    ld c,d
    ld b,0
    di
    call rt_vfill
    ei
    ret

;@@ zt_ink
;@deps rt_vfill
; HL = a third's colours of the font (characters 32 to 127), A = ink << 4 | paper
zt_ink:
    ld e,a
    ld bc,96 * 8
    di
    call rt_vfill
    ei
    ret
