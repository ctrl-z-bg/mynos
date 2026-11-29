; Zeta's runtime for the ZX Spectrum (zx48, zx128): the routines of the MSX
; runtime's that a game calls, with the same names and the same registers
; (text.asm, sys.asm, zeta.asm), done with the Spectrum's screen (a bitmap
; and an attribute a cell), its keyboard and its debug port. The linker
; reads math.asm, zeta.asm and this file for a ZX target; a routine here
; replaces zeta.asm's of the same name. Equates: zx.inc.

;@@ rt_txt_vars
;@ram rv_txtx 1
;@ram rv_txty 1
;@ram rv_attr 1 7
;@ram rv_attr3 3 0x070707
;@ram zx_map 768
;@ram zx_amap 768
; the cursor (column, row); the attribute text is written in, a third of
; the screen each (white on black: 7; ink … third N sets one, color all
; three); what each cell shows, its character or tile and its attribute
; (a sprite's cells are drawn again from them)
rt_txt_vars:

;@@ rt_txt_at
;@deps rt_txt_vars
; E = column, C = row: the cursor
rt_txt_at:
    ld a,e
    ld (rv_txtx),a
    ld a,c
    ld (rv_txty),a
    ret

;@@ rt_txt_home
;@deps rt_txt_vars
rt_txt_home:
    xor a
    ld (rv_txtx),a
    ld (rv_txty),a
    ret

;@@ zx_cell
; D = row (0-23), E = column (0-31): HL = the cell's first bitmap byte,
; DE = its attribute
zx_cell:
    ld a,d
    rrca
    rrca
    rrca
    and 0xE0
    or e
    ld l,a
    ld a,d
    and 0x18
    or 0x40
    ld h,a
    ld a,d
    rrca
    rrca
    rrca
    and 3
    or 0x58
    ld d,a
    ld e,l
    ret

;@@ rt_txt_putc
;@deps rt_txt_vars zx_cell zx_glyph
; A = a character (32-127: the ROM's font; 128 up: a tile of the world's)
; at the cursor, in its cell's attribute; the cursor one column on
rt_txt_putc:
    ld c,a
    ld a,(rv_txty)
    ld d,a
    ld a,(rv_txtx)
    ld e,a
    inc a
    ld (rv_txtx),a
    call zx_cell
    ld a,c
    jp zx_glyph

;@@ zx_glyph
;@deps rt_txt_vars zx_draw
; A = a character (32-127: the ROM's font, in its third's text attribute;
; 128 up: a tile of the world's, in its own), HL = its cell's bitmap, DE =
; its attribute: the cell drawn, and remembered in zx_map, zx_amap
zx_glyph:
    ld c,a
;@if TILES
    cp 128
    jr nc,.tile
;@endif
    ld a,d                  ; the third: (DE - 0x5800) >> 8
    sub 0x58
    push hl
    ld hl,rv_attr3
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld b,(hl)
    pop hl
    jr .remember
;@if TILES
.tile:
    push hl
    sub 128
    ld l,a
    ld h,0
    ld a,c
    ld bc,zw_tile_attr
    add hl,bc
    ld c,a
    ld b,(hl)
    pop hl
;@endif
.remember:
    push hl
    push de
    ex de,hl
    ld de,zx_map - 0x5800           ; the attribute's address - 0x5800: its place in the map
    add hl,de
    ld (hl),c
    ld de,768
    add hl,de
    ld (hl),b
    pop de
    pop hl
    ld a,c
    jp zx_draw

;@@ zx_draw
; A = a character or a tile, B = its attribute, HL = its cell's bitmap, DE
; = its attribute's address: the cell drawn (not remembered)
zx_draw:
    ld c,a
    ld a,b
    ld (de),a
    push hl
    ld l,c
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
;@if TILES
    ld a,c
    cp 128
    jr nc,.tile
;@endif
    ld de,0x3C00
    jr .src
;@if TILES
.tile:
    ld de,zw_tile_pat - 128 * 8
;@endif
.src:
    add hl,de
    ex de,hl
    pop hl
    ld a,(de)               ; 8 rows, unrolled
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    ret

;@@ zx_restore
;@deps zx_cell zx_draw rt_txt_vars
; D = row, E = column: the cell drawn again from the maps (a sprite gone);
; outside the screen nothing
zx_restore:
    ld a,d
    cp 24
    ret nc
    ld a,e
    cp 32
    ret nc
    call zx_cell
    push hl
    ld h,d
    ld l,e
    ld bc,zx_map - 0x5800
    add hl,bc
    ld c,(hl)
    ld b,0
    push bc
    ld bc,768
    add hl,bc
    pop bc
    ld b,(hl)
    pop hl
    ld a,c
    jp zx_draw

;@@ rt_txt_puts
;@deps rt_txt_putc
; the zero-terminated string HL at the cursor
rt_txt_puts:
    ld a,(hl)
    or a
    ret z
    push hl
    call rt_txt_putc
    pop hl
    inc hl
    jr rt_txt_puts

;@@ rt_txt_write
;@deps rt_txt_putc
; B (>= 1) characters from HL at the cursor
rt_txt_write:
    ld a,(hl)
    push hl
    push bc
    call rt_txt_putc
    pop bc
    pop hl
    inc hl
    djnz rt_txt_write
    ret

;@@ rt_utoa
;@ram rv_numbuf 5
; HL (unsigned) -> 5 ASCII digits in rv_numbuf
rt_utoa:
    ld de,rv_numbuf
    ld bc,-10000
    call .dig
    ld bc,-1000
    call .dig
    ld bc,-100
    call .dig
    ld bc,-10
    call .dig
    ld a,l
    add a,'0'
    ld (de),a
    ret
.dig:
    ld a,'0'-1
.d1:
    inc a
    add hl,bc
    jr c,.d1
    sbc hl,bc
    ld (de),a
    inc de
    ret

;@@ rt_txt_num
;@deps rt_utoa rt_txt_write
;@ram rv_numbuf 5
; print HL (unsigned) in decimal; C = width (0 = no padding, 1..5 zero-padded)
rt_txt_num:
    push bc
    call rt_utoa
    pop bc
    ld hl,rv_numbuf
    ld a,c
    or a
    jr nz,.w
    ld b,4
.z: ld a,(hl)
    cp '0'
    jr nz,.p
    inc hl
    djnz .z
.p: inc b
    jp rt_txt_write
.w: ld a,5
    sub c
    ld e,a
    ld d,0
    add hl,de
    ld b,c
    jp rt_txt_write

;@@ rt_txt_clear
;@deps rt_txt_vars rt_txt_home
; the screen cleared: the bitmap to 0, every attribute rv_attr (and so the
; maps: spaces in it); the cursor home
rt_txt_clear:
    ld hl,0x4000
    ld de,0x4001
    ld bc,6143
    ld (hl),0
    ldir
    ld a,(rv_attr)
    ld hl,0x5800
    ld de,0x5801
    ld bc,767
    ld (hl),a
    ldir
    ld hl,zx_amap
    ld de,zx_amap + 1
    ld bc,767
    ld (hl),a
    ldir
    ld hl,zx_map
    ld de,zx_map + 1
    ld bc,767
    ld (hl),32
    ldir
    jp rt_txt_home

;@@ rt_screen
;@deps rt_txt_clear zt_border
; A = the mode (tiles, text: the same on the Spectrum): the screen cleared,
; a black border
rt_screen:
    ld a,1
    call zt_border
    jp rt_txt_clear

;@@ zx_coltab
; the colours of the game (the TMS9918's numbers, SPEC §A3) as the
; Spectrum's: ink 0-7, bit 3 BRIGHT (the light ones)
zx_coltab:
    db 0, 0, 4, 12, 1, 9, 2, 13, 10, 10, 6, 14, 4, 3, 7, 15

;@@ zt_border
;@deps zx_coltab
;@ram rv_border 1
; A = a colour: the border (kept: the beeper writes the same port)
zt_border:
    and 15
    ld hl,zx_coltab
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld a,(hl)
    and 7
    ld (rv_border),a
    out (0xFE),a
    ret

;@@ zt_color
;@deps zx_coltab rt_txt_vars
; A = ink, B = paper (colours of the game): the attribute text is written
; in (BRIGHT if the ink is a light one)
zt_color:
    ld c,a
    ld a,b
    call .map
    and 7
    rlca
    rlca
    rlca
    ld b,a
    ld a,c
    call .map
    bit 3,a
    jr z,.d
    or 0x40
.d: and 0x47
    or b
    ld (rv_attr),a
    ld (rv_attr3),a
    ld (rv_attr3 + 1),a
    ld (rv_attr3 + 2),a
    ret
.map:
    and 15
    ld hl,zx_coltab
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld a,(hl)
    ret

;@@ rt_rand
;@ram rv_seed 2 0xACE1
; xorshift16 (7,9,8); returns A = new high byte, HL = state
rt_rand:
    ld hl,(rv_seed)
    ld a,h
    rra
    ld a,l
    rra
    xor h
    ld h,a
    ld a,l
    rra
    ld a,h
    rra
    xor l
    ld l,a
    xor h
    ld h,a
    ld (rv_seed),hl
    ret

;@@ rt_dbg_str
; the zero-terminated string HL on the debug port (Zeta's tests: port 0x2F,
; ASCII; a Spectrum without one ignores it)
rt_dbg_str:
    ld a,(hl)
    or a
    ret z
    out (DBG_DATA),a
    inc hl
    jr rt_dbg_str

;@@ zt_dbg_dec
;@deps rt_utoa
;@ram rv_numbuf 5
; HL (unsigned decimal) on the debug port, without a newline
zt_dbg_dec:
    call rt_utoa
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
; HL (signed decimal) on the debug port, without a newline
zt_dbg_sdec:
    bit 7,h
    jp z,zt_dbg_dec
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
; a newline on the debug port
zt_dbg_nl:
    ld a,10
    out (DBG_DATA),a
    ret

;@@ zt_input_poll
;@ram zt_in_cur 1
;@ram zt_in_prev 1
; the default controls (SPEC §B4), read once a frame by wait frame: the
; cursor keys 7 6 5 8 and QAOP (UP 1, DOWN 2, LEFT 4, RIGHT 8), fire
; (space, 0: 16), fire2 (M: 32); the last frame's in zt_in_prev
zt_input_poll:
    ld a,(zt_in_cur)
    ld (zt_in_prev),a
    ld e,0
    ld bc,0xEFFE            ; 0 9 8 7 6
    in a,(c)
    cpl
    bit 3,a                 ; 7: up
    jr z,.n7
    set 0,e
.n7:
    bit 4,a                 ; 6: down
    jr z,.n6
    set 1,e
.n6:
    bit 2,a                 ; 8: right
    jr z,.n8
    set 3,e
.n8:
    bit 0,a                 ; 0: fire
    jr z,.n0
    set 4,e
.n0:
    ld b,0xF7               ; 1 2 3 4 5
    in a,(c)
    bit 4,a                 ; 5: left
    jr nz,.n5
    set 2,e
.n5:
    ld b,0xFB               ; Q W E R T
    in a,(c)
    rra
    jr c,.nq
    set 0,e
.nq:
    ld b,0xFD               ; A S D F G
    in a,(c)
    rra
    jr c,.na
    set 1,e
.na:
    ld b,0xDF               ; P O I U Y
    in a,(c)
    rra
    jr c,.np
    set 3,e
.np:
    rra
    jr c,.no
    set 2,e
.no:
    ld b,0x7F               ; SPACE SS M N B
    in a,(c)
    rra
    jr c,.ns
    set 4,e
.ns:
    rra
    rra
    jr c,.nm
    set 5,e
.nm:
    ld a,e
    ld (zt_in_cur),a
    ret

; ---- sprites in software (SPEC §B2): the display list is the MSX's
; (draw appends y - 1, x, pattern, colour; rt_dl_swap publishes it); the
; flush erases the entries drawn last time by drawing their cells again
; from the maps, then draws the new ones over the bitmap, ORed (16 x 16,
; shifted to the pixel, clipped at the right and the bottom)

;@@ rt_dl_vars
;@ram rv_dl 128
;@ram rv_dlb 128
;@ram rv_dl_ptr 2
;@ram rv_dl_base 2
;@ram rv_dl_end 1
;@ram rv_dl_front 2
;@ram rv_dl_len 1
rt_dl_vars:

;@@ rt_dl_reset
;@deps rt_dl_vars
rt_dl_reset:
    ld hl,rv_dl
    ld (rv_dl_ptr),hl
    ld (rv_dl_base),hl
    ld a,l
    add a,128
    ld (rv_dl_end),a
    ld hl,rv_dlb
    ld (rv_dl_front),hl
    xor a
    ld (rv_dl_len),a
    ret

;@@ rt_dl_swap
;@deps rt_dl_vars
rt_dl_swap:
    ld hl,(rv_dl_ptr)
    ld de,(rv_dl_base)
    or a
    sbc hl,de
    ld a,l
    ld (rv_dl_len),a
    ld (rv_dl_front),de
    ld hl,0xFFFF & (rv_dl + rv_dlb)
    or a
    sbc hl,de
    ld (rv_dl_base),hl
    ld (rv_dl_ptr),hl
    ld a,l
    add a,128
    ld (rv_dl_end),a
    ret

;@@ rt_dl_mux
;@deps rt_dl_vars zx_erase zx_spr
;@ram zs_drawn 1
; the flush: right after rt_dl_swap the list drawn the frame before is the
; new back list's buffer (rv_dl_base), still whole: its cells drawn again;
; then the front list drawn
rt_dl_mux:
    ld a,(zs_drawn)
    rrca
    rrca
    and 63
    jr z,.draw
    ld b,a
    ld hl,(rv_dl_base)
.er:
    push bc
    push hl
    ld a,(hl)
    inc a                   ; y
    ld d,a
    inc hl
    ld e,(hl)               ; x
    call zx_erase
    pop hl
    pop bc
    inc hl
    inc hl
    inc hl
    inc hl
    djnz .er
.draw:
    ld a,(rv_dl_len)
    ld (zs_drawn),a
    rrca
    rrca
    and 63
    ret z
    ld b,a
    ld hl,(rv_dl_front)
.dr:
    push bc
    push hl
    ld a,(hl)
    inc a                   ; y
    inc hl
    ld e,(hl)               ; x
    inc hl
    ld c,(hl)               ; pattern
    inc hl
    ld b,(hl)               ; colour
    push af
    push bc
    ld a,c                  ; the frame: pattern / 4, 384 bytes each
    rrca
    rrca
    and 63
    ld h,a
    ld l,0
    srl h
    rr l                    ; frame * 128
    add a,h
    ld h,a                  ; + frame * 256
    ld bc,spr_zx
    add hl,bc
    pop bc
    pop af
    call zx_spr
    pop hl
    pop bc
    inc hl
    inc hl
    inc hl
    inc hl
    djnz .dr
    ret

;@@ zx_erase
;@deps zx_cell rt_txt_vars
;@ram ze_r 1
;@ram ze_r1 1
;@ram ze_c 1
;@ram ze_n 1
;@ram ze_k 1
;@ram ze_map 2
; D = y, E = x of a sprite gone: the cells it covered drawn again from the
; maps, a row of cells at a time (their addresses advanced, not computed)
zx_erase:
    ld a,d
    cp 192
    ret nc
    rrca
    rrca
    rrca
    and 31
    ld (ze_r),a
    ld a,d
    add a,15
    jr c,.yb
    cp 192
    jr c,.y1
.yb:
    ld a,191
.y1:
    rrca
    rrca
    rrca
    and 31
    ld (ze_r1),a
    ld a,e
    rrca
    rrca
    rrca
    and 31
    ld (ze_c),a
    ld b,a
    ld a,e
    add a,15
    jr nc,.x1
    ld a,255
.x1:
    rrca
    rrca
    rrca
    and 31
    sub b
    inc a
    ld (ze_n),a             ; columns
.row:
    ld a,(ze_r)
    ld d,a
    ld a,(ze_c)
    ld e,a
    call zx_cell            ; HL bitmap, DE attribute of the row's first cell
    push hl
    ld h,d
    ld l,e
    ld bc,zx_map - 0x5800
    add hl,bc
    ld (ze_map),hl
    pop hl
    ld a,(ze_n)
    ld (ze_k),a
.cell:
    push hl
    push de
    ld bc,(ze_map)
    ld a,(bc)               ; the code
    push af
    ld hl,768
    add hl,bc
    ld a,(hl)               ; the attribute
    ld (de),a
    inc bc
    ld (ze_map),bc
    pop af
    ld l,a                  ; its glyph: the ROM's font, or a tile's pattern
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
;@if TILES
    cp 128
    jr nc,.tile
;@endif
    ld bc,0x3C00
    jr .src
;@if TILES
.tile:
    ld bc,zw_tile_pat - 128 * 8
;@endif
.src:
    add hl,bc
    ex de,hl                ; DE = the glyph
    pop bc                  ; the attribute's address, kept
    pop hl                  ; the bitmap
    push hl
    push bc
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    inc de
    inc h
    ld a,(de)
    ld (hl),a
    pop de
    pop hl
    inc l                   ; the next cell along the row
    inc e
    ld a,(ze_k)
    dec a
    ld (ze_k),a
    jp nz,.cell
    ld a,(ze_r1)
    ld b,a
    ld a,(ze_r)
    cp b
    ret z
    inc a
    ld (ze_r),a
    jp .row

;@@ zx_spr
;@ram zs_y 1
;@ram zs_rows 1
;@ram zs_ink 1
;@deps zx_clash
; A = y, E = x, HL = the frame's pre-shifted data (8 shifts of 16 rows of
; 3 bytes), B = its colour: ORed into the bitmap (clipped at the right and
; at the bottom); with sprites clash its ink into the cells it covers
zx_spr:
    ld (zs_y),a
    ld a,b
    ld (zs_ink),a
;@if CLASH
    push hl
    push de
    call zx_clash
    pop de
    pop hl
;@endif
    ld a,e                  ; the shift's data: + (x & 7) * 48
    and 7
    push hl
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld b,h
    ld c,l
    add hl,hl
    add hl,bc
    pop bc
    add hl,bc
    push hl                 ; the source
    ld a,e
    rrca
    rrca
    rrca
    and 31
    ld b,a                  ; the first column
    ld a,(zs_y)
    cp 192
    jr c,.on
    pop hl
    ret
.on:
    ld c,a                  ; the pixel row's address
    and 7
    ld h,a
    ld a,c
    and 0xC0
    rrca
    rrca
    rrca
    or h
    or 0x40
    ld h,a
    ld a,c
    and 0x38
    rlca
    rlca
    or b
    ld l,a
    ld a,192                ; rows: 16, fewer at the bottom
    sub c
    cp 16
    jr c,.r
    ld a,16
.r: ld (zs_rows),a
    pop de                  ; DE = the source
    ld a,b                  ; columns: 3, fewer at the right
    cp 30
    jr c,.w3
    jr z,.w2
.w1:
    ld a,(de)
    or (hl)
    ld (hl),a
    inc de
    inc de
    inc de
    call .down
    jr nz,.w1
    ret
.w2:
    ld a,(de)
    or (hl)
    ld (hl),a
    inc de
    inc l
    ld a,(de)
    or (hl)
    ld (hl),a
    dec l
    inc de
    inc de
    call .down
    jr nz,.w2
    ret
.w3:
    ld a,(de)
    or (hl)
    ld (hl),a
    inc de
    inc l
    ld a,(de)
    or (hl)
    ld (hl),a
    inc de
    inc l
    ld a,(de)
    or (hl)
    ld (hl),a
    inc de
    dec l
    dec l
    call .down
    jr nz,.w3
    ret
; the next pixel row, and the rows left (Z: none)
.down:
    inc h
    ld a,h
    and 7
    jr nz,.ok
    ld a,l
    add a,32
    ld l,a
    jr c,.ok
    ld a,h
    sub 8
    ld h,a
.ok:
    ld a,(zs_rows)
    dec a
    ld (zs_rows),a
    ret

;@@ zx_clash
;@deps zx_coltab
;@ram zc_r 1
;@ram zc_n 1
; sprites clash: the sprite's ink (zs_ink, a colour of the game) into the
; attributes of the cells it covers (zs_y, E = x); their paper kept. The
; cells' maps keep the old attribute, so the erase puts it back.
zx_clash:
    ld a,(zs_ink)
    and 15
    ld hl,zx_coltab
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld a,(hl)
    and 7
    ld c,a                  ; the ink
    ld a,(zs_y)
    cp 192
    ret nc
    ld d,a
    and 7
    ld b,3                  ; rows of cells: 2, or 3 when not aligned
    jr nz,.r3
    dec b
.r3:
    ld a,d
    rrca
    rrca
    rrca
    and 31
    ld (zc_r),a
    ld a,b
    ld (zc_n),a
    ld a,e
    and 7
    ld b,3                  ; columns likewise
    jr nz,.c3
    dec b
.c3:
    ld a,e
    rrca
    rrca
    rrca
    and 31
    ld e,a
.row:
    ld a,(zc_r)
    cp 24
    ret nc
    ld l,a                  ; 0x5800 + row * 32 + column
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld a,l
    or e
    ld l,a
    ld a,h
    or 0x58
    ld h,a
    push bc
    push de
.col:
    ld a,e
    cp 32
    jr nc,.done
    ld a,(hl)
    and 0xF8
    or c
    ld (hl),a
    inc hl
    inc e
    djnz .col
.done:
    pop de
    pop bc
    ld a,(zc_r)
    inc a
    ld (zc_r),a
    ld a,(zc_n)
    dec a
    ld (zc_n),a
    jr nz,.row
    ret

; ---- the world on the Spectrum: the room's cells drawn in the bitmap
; (zw_tile_pat, zw_tile_attr), remembered in the maps

;@@ zw_tiles
; the tiles' patterns, a working copy of their sources (an animation
; changes the copy)
zw_tiles:
    ld hl,zw_tile_src
    ld de,zw_tile_pat
    ld bc,ZW_NT * 8
    ldir
    ret

;@@ zw_show
;@ram zw_pending 1
; a new room in the buffer: drawn at the next frame's start (zw_present)
zw_show:
    ld a,1
    ld (zw_pending),a
    ret

;@@ zw_present
;@deps zw_show zx_cell zx_glyph
; the pending room drawn, cell by cell (about 250 T a cell)
zw_present:
    ld a,(zw_pending)
    or a
    ret z
    xor a
    ld (zw_pending),a
    ld hl,zw_room
    ld d,ZW_TOP8 / 8
    ld e,0
.l: ld a,(hl)
    push hl
    push de
    ld b,a
    call zx_cell
    ld a,b
    call zx_glyph
    pop de
    pop hl
    inc hl
    inc e
    ld a,e
    cp 32
    jr nz,.l
    ld e,0
    inc d
    ld a,d
    cp (ZW_TOP8 + ZW_H8) / 8
    jr nz,.l
    ret

;@@ zw_set_cell
;@deps zx_cell zx_glyph
; HL = a cell's index, A = the tile: the room's buffer and the screen
zw_set_cell:
    ld b,a
    push hl
    ld de,zw_room
    add hl,de
    ld (hl),b
    pop hl
    ld a,l
    and 31
    ld e,a
    add hl,hl
    add hl,hl
    add hl,hl
    ld a,h
    add a,ZW_TOP8 / 8
    ld d,a
    push bc
    call zx_cell
    pop bc
    ld a,b
    jp zx_glyph

;@@ zw_anim
;@deps zx_cell zx_glyph
; A = a tile of the sheet (a frame), HL = the animated tile's code * 8:
; the frame's pattern into the animated tile's working copy, and the
; room's cells of that tile drawn again
zw_anim:
    ld b,l
    ld c,h
    srl c
    rr b
    srl c
    rr b
    srl c
    rr b                    ; B = the animated tile's code
    push bc
    ld de,zw_tile_pat - 1024
    add hl,de
    ex de,hl                ; DE = its working pattern
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld bc,zw_tile_src
    add hl,bc
    ld bc,8
    ldir
    pop bc
    ld hl,zw_room
    ld d,ZW_TOP8 / 8
    ld e,0
.s: ld a,(hl)
    cp b
    jr nz,.n
    push hl
    push de
    push bc
    call zx_cell
    pop bc
    push bc
    ld a,b
    call zx_glyph
    pop bc
    pop de
    pop hl
.n: inc hl
    inc e
    ld a,e
    cp 32
    jr nz,.s
    ld e,0
    inc d
    ld a,d
    cp (ZW_TOP8 + ZW_H8) / 8
    jr nz,.s
    ret

;@@ zt_fill
;@deps zx_cell zx_glyph
; HL = 0x1800 + row * 32 + column (the MSX's name table's address), A =
; the tile, D = how many cells along the row
zt_fill:
    ld c,a
    ld b,d
    ld de,-0x1800
    add hl,de
    ld a,l
    and 31
    ld e,a
    add hl,hl
    add hl,hl
    add hl,hl
    ld d,h
.l: push bc
    push de
    call zx_cell
    pop de
    pop bc
    push bc
    push de
    ld a,c
    call zx_glyph
    pop de
    pop bc
    inc e
    djnz .l
    ret

;@@ zt_ink
;@deps zx_coltab rt_txt_vars
; HL = the MSX's colour table of a third (0x2000 + third * 0x800 + 256), A
; = ink << 4 | paper (colours of the game): the attribute text is written
; in, in that third
zt_ink:
    ld c,a
    ld a,h
    sub 0x20
    rrca
    rrca
    rrca
    and 3
    ld e,a                  ; the third
    ld a,c
    and 15
    call .map
    and 7
    rlca
    rlca
    rlca
    ld b,a                  ; paper
    ld a,c
    rrca
    rrca
    rrca
    rrca
    and 15
    call .map
    bit 3,a
    jr z,.d
    or 0x40
.d: and 0x47
    or b
    ld hl,rv_attr3
    ld d,0
    add hl,de
    ld (hl),a
    ret
.map:
    ld hl,zx_coltab
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld a,(hl)
    ret

; ---- the beeper (ZX 48K, and a beep anywhere: SPEC §B3): an effect a step a frame, played in
; the frame interrupt for the step's milliseconds (data: Mml.beep)

;@@ rt_beep_vars
;@ram rv_beep_on 1
;@ram rv_beep_ptr 2
;@ram rv_beep_prio 1
;@ram rv_beep_noise 1
;@ram rv_border 1
rt_beep_vars:

;@@ rt_beep_play
;@deps rt_beep_vars
; HL = an effect, B = its priority (C, the channel, is the AY's): it
; replaces the one playing if B >= that one's priority
rt_beep_play:
    ld a,(rv_beep_on)
    or a
    jr z,.go
    ld a,(rv_beep_prio)
    ld d,a
    ld a,b
    cp d
    ret c
.go:
    ld a,b
    ld (rv_beep_prio),a
    ld a,(hl)
    inc hl
    ld (rv_beep_noise),a
    ld (rv_beep_ptr),hl
    ld a,1
    ld (rv_beep_on),a
    ret

;@@ rt_beep_update
;@deps rt_beep_vars
; a frame of the effect (the frame interrupt): its step's half periods,
; each a delay of DE iterations (26 T) long; noise: the delays varied
rt_beep_update:
    ld a,(rv_beep_on)
    or a
    ret z
    ld hl,(rv_beep_ptr)
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld a,d
    or e
    jr nz,.step
    xor a
    ld (rv_beep_on),a
    ret
.step:
    ld c,(hl)
    inc hl
    ld b,(hl)
    inc hl
    ld (rv_beep_ptr),hl
    ld a,b
    or c
    ret z
    ld a,(rv_border)
    ld l,a
.hp:
    ld a,l
    xor 0x10
    ld l,a
    out (0xFE),a
    push de
    ld a,(rv_beep_noise)
    or a
    jr z,.d
    ld a,r
    and 0x3F
    add a,e
    ld e,a
.d: dec de
    ld a,d
    or e
    jr nz,.d
    pop de
    dec bc
    ld a,b
    or c
    jr nz,.hp
    ld a,(rv_border)
    out (0xFE),a
    ret

; ---- the AY of a 128K: its ports are 16-bit (0xFFFD: the register,
; read; 0xBFFD: written). The MSX's players (music.asm, sfx.asm) call
; these where they had out (PSG_ADDR),a / out (PSG_WR),a / in a,(PSG_RD):
; every register but A kept, and the flags

;@@ zx_ay
zx_ay_sel:
    push bc
    ld bc,0xFFFD
    out (c),a
    pop bc
    ret
zx_ay_wr:
    push bc
    ld bc,0xBFFD
    out (c),a
    pop bc
    ret
zx_ay_rd:
    push bc
    push hl
    push af
    ld bc,0xFFFD
    in h,(c)
    pop af
    ld a,h
    pop hl
    pop bc
    ret
