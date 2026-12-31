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
;@if SHADOW
;@ram zx_hm5 768
;@ram zx_hm7 768
;@else
;@if SCROLL2
;@ram zx_hm5 768
;@ram zx_hm7 768
;@endif
;@endif
; the cursor (column, row); the attribute text is written in, a third of
; the screen each (white on black: 7; ink … third N sets one, color all
; three); what each cell shows, its character or tile and its attribute
; (a sprite's cells are drawn again from them); with the shadow screen,
; the codes each screen shows while hidden (zx_map + 1536, + 2304)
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
    or 0x40                 ;@scr 1
    ld h,a
    ld a,d
    rrca
    rrca
    rrca
    and 3
    or 0x58                 ;@scr 1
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
;@if KEEP
;@deps zs_touch
;@endif
; A = a character (32-127: the ROM's font, in its third's text attribute;
; 128 up: a tile of the world's, in its own), HL = its cell's bitmap, DE =
; its attribute: the cell drawn, and remembered in zx_map, zx_amap
zx_glyph:
;@if KEEP
    push af
    push hl
    push bc
    call zs_touch
    pop bc
    pop hl
    pop af
;@endif
    ld c,a
;@if TILES
    cp 128
    jr nc,.tile
;@endif
    ld a,d                  ; the third: (DE - 0x5800) >> 8
    sub 0x58                ;@scr 1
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
    ld h,ZX_AT >> 8         ; its attribute: the page of the tiles' attributes
    ld l,c
    ld b,(hl)
    pop hl
;@endif
.remember:
    push hl
    push de
    ex de,hl
    ld de,zx_map - 0x5800   ;@scr 2 the attribute's address - 0x5800: its place in the map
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
;@deps zx_glinit
; A = a character or a tile, B = its attribute, HL = its cell's bitmap, DE
; = its attribute's address: the cell drawn (not remembered), from the
; glyph pages; HL left on the cell's last line, DE changed
zx_draw:
    ld c,a
    ld a,b
    ld (de),a
    ld e,c
    ld d,ZX_GL >> 8
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    ret

;@@ zx_glinit
; the glyph pages (ZX_GL: row k of code c at ZX_GL + 256 k + c, so that a
; cell is drawn without an address computed): the ROM's characters 32-127
; (the tiles' from 128: zw_tiles). At the boot.
zx_glinit:
    ld hl,ROMFONT + 32 * 8
    ld e,32
.c: ld d,ZX_GL >> 8
    ld b,8
.k: ld a,(hl)
    ld (de),a
    inc hl
    inc d
    djnz .k
    inc e
    bit 7,e
    jr z,.c
    ret

;@@ zx_font
;@deps zx_glinit
; font T (SPEC B1): HL = a font's table (a character's code, its 8 rows
; ... 0) or 0 (none): the ROM's characters again in the glyph pages, then
; the font's over them. At a scene's enter
zx_font:
    push hl
    call zx_glinit
    pop hl
    ld a,h
    or l
    ret z
.c: ld a,(hl)
    or a
    ret z
    inc hl
    ld e,a
    ld d,ZX_GL >> 8
    ld b,8
.k: ld a,(hl)
    ld (de),a
    inc hl
    inc d
    djnz .k
    jr .c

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
    ld bc,zx_map - 0x5800   ;@scr 2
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
;@if KEEP
;@deps zs_dirtyv
;@endif
; the screen cleared: the bitmap to 0, every attribute rv_attr (and so the
; maps: spaces in it); the cursor home
rt_txt_clear:
    ld hl,0x4000            ;@scr 2
    ld de,0x4001            ;@scr 2
    ld bc,6143
    ld (hl),0
    ldir
    ld a,(rv_attr)
    ld hl,0x5800            ;@scr 2
    ld de,0x5801            ;@scr 2
    ld bc,767
    ld (hl),a
    ldir
rt_txt_maps:                ; A = rv_attr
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
;@if KEEP
    ld hl,zs_dirty
    ld de,zs_dirty + 1
    ld bc,23
    ld (hl),0xFF
    ldir
;@endif
    jp rt_txt_home

;@@ rt_screen
;@deps rt_txt_clear zt_border
; A = the mode (tiles, text: the same on the Spectrum): the screen cleared,
; a black border
rt_screen:
    ld a,1
    call zt_border
    jp rt_txt_clear

;@@ rt_screen_keep
;@deps rt_txt_clear zt_border
; the loading screen kept (game … loading): only the maps cleared
rt_screen_keep:
    ld a,1
    call zt_border
    ld a,(rv_attr)
    jp rt_txt_maps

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

;@@ zt_palette
;@deps zt_palette_off
; palette P (ULAplus, mynos-4zav.10): HL = its 64 entries (G3 R3 B2), each
; written to its register (port 0xBF3B the register, 0xFF3B the value),
; then the palette on (the mode register's bit 0). A Spectrum without
; ULAplus ignores both ports: its own colours stay. Clobbers A, BC, E, HL.
zt_palette:
    ld e,0
.l: ld bc,0xBF3B
    out (c),e
    ld b,0xFF
    ld a,(hl)
    out (c),a
    inc hl
    inc e
    bit 6,e
    jr z,.l
    ld a,1
    jp zt_palette_mode

;@@ zt_palette_off
; palette off: ULAplus's palette off, the Spectrum's colours again;
; zt_palette_mode: A = the mode register's value. Clobbers BC, E.
zt_palette_off:
    xor a
zt_palette_mode:
    ld bc,0xBF3B
    ld e,0x40               ; (group 01: the mode)
    out (c),e
    ld b,0xFF
    out (c),a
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

;@if KEEP
;@@ rt_dl_mux
;@deps rt_dl_vars zx_erase_rects zx_erase zx_spr zs_dirtyv zs_same zs_rect zs_mark zs_hit
;@ram zs_nold 1
;@ram zs_n 1
;@ram zs_keep 32
; the flush, keeping what did not change (SPEC §B2): an entry the same as
; the frame before's at its index is neither erased nor drawn, unless a
; cell under it was drawn again (an erase, a text, a tile: zs_dirty, a
; bit a group of 4 columns a row); the others' old rectangles erased
; (marking their cells), then the changed entries drawn, each one's
; rectangle at its index (zs_rects + 4 i)
rt_dl_mux:
    ld a,(rv_dl_len)
    rrca
    rrca
    and 63
    ld (zs_n),a
    ; zs_keep[i]: 1 when entry i is the same in both lists, once
    ld hl,zs_keep
    ld b,32
    xor a
.k0:ld (hl),a
    inc hl
    djnz .k0
    ld a,(zs_n)
    ld b,a
    ld a,(zs_nold)
    cp b
    jr nc,.m
    ld b,a
.m: ld a,b
    or a
    jr z,.kd
    ld hl,(rv_dl_base)
    ld de,(rv_dl_front)
    ld c,0
.k: ld a,(de)
    cp (hl)
    jr nz,.n4
    inc de
    inc hl
    ld a,(de)
    cp (hl)
    jr nz,.n3
    inc de
    inc hl
    ld a,(de)
    cp (hl)
    jr nz,.n2
    inc de
    inc hl
    ld a,(de)
    cp (hl)
    jr nz,.n1
    inc de
    inc hl
    push hl
    ld hl,zs_keep
    ld a,l
    add a,c
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld (hl),1
    pop hl
    jr .kx
.n4:inc de
    inc hl
.n3:inc de
    inc hl
.n2:inc de
    inc hl
.n1:inc de
    inc hl
.kx:inc c
    djnz .k
.kd:
    ld a,(zs_nold)
    or a
    jr z,.draw
    ld b,a
    ld c,0
.e: push bc
    ld a,c
    call zs_same
    jr z,.en
    ld a,c
    call zs_rect
    inc hl
    ld a,(hl)
    dec hl
    or a
    jr z,.en
    call zs_mark
    ld a,(hl)
    ld (ze_r),a
    inc hl
    add a,(hl)
    dec a
    ld (ze_r1),a
    inc hl
    ld a,(hl)
    ld (ze_c),a
    inc hl
    ld a,(hl)
    ld (ze_n),a
    call zx_erase
.en: pop bc
    inc c
    djnz .e
.draw:
    ld a,(zs_n)
    or a
    jr z,.done
    ld b,a
    ld c,0
.d: push bc
    ld a,c
    call zs_same
    jr nz,.re
    ld a,c
    call zs_rect
    inc hl
    ld a,(hl)
    dec hl
    or a
    jr z,.dn
    call zs_hit
    jr z,.dn
.re:
    pop bc
    push bc
    ld a,c
    call zs_rect
    ld (zs_rp),hl
    inc hl
    ld (hl),0               ; empty until zx_spr records one
    pop bc
    push bc
    ld a,c
    add a,a
    add a,a
    ld l,a
    ld h,0
    ld de,(rv_dl_front)
    add hl,de
    ld a,(hl)
    inc a                   ; y
    inc hl
    ld e,(hl)               ; x
    inc hl
    ld c,(hl)               ; pattern
    inc hl
    ld b,(hl)               ; colour
    call zx_spr
.dn: pop bc
    inc c
    djnz .d
.done:
    ld a,(zs_n)
    ld (zs_nold),a
    ld hl,zs_dirty          ; the dirty cells, for the next frame's
    ld b,24
    xor a
.c: ld (hl),a
    inc hl
    djnz .c
    ret

;@@ zs_rect
;@deps zx_erase_rects
; A = an index: HL = its rectangle (zs_rects + 4 A); DE changed
zs_rect:
    add a,a
    add a,a
    ld l,a
    ld h,0
    ld de,zs_rects
    add hl,de
    ret

;@@ zs_same
;@deps rt_dl_vars
; A = an index: Z when its entry is kept (zs_keep, rt_dl_mux's first
; pass: the same 4 bytes in this list and the last); HL changed
zs_same:
    ld hl,zs_keep
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld a,(hl)
    dec a
    ret

;@@ zs_maskof
; HL -> a rectangle (row, rows, column, columns): A = its columns' groups
; of 4 as bits; HL kept, BC DE changed
zs_maskof:
    inc hl
    inc hl
    ld a,(hl)
    ld c,a
    inc hl
    add a,(hl)
    dec a
    dec hl
    dec hl
    dec hl
    rrca
    rrca
    and 7
    ld e,a
    ld a,c
    rrca
    rrca
    and 7
    ld d,a
    push hl
    ld hl,zs_bits + 1
    ld a,l
    add a,e
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld b,(hl)
    ld hl,zs_bits
    ld a,l
    add a,d
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld a,b
    sub (hl)                ; (2 << last) - (1 << first)
    pop hl
    ret
zs_bits:
    db 1,2,4,8,16,32,64,128,0

;@@ zs_mark
;@deps zs_maskof zs_dirtyv
; HL -> a rectangle: its rows' groups marked dirty; HL kept
zs_mark:
    push hl
    call zs_maskof
    ld c,a
    ld a,(hl)
    inc hl
    ld b,(hl)
    ld e,a
    ld d,0
    ld hl,zs_dirty
    add hl,de
.l: ld a,(hl)
    or c
    ld (hl),a
    inc hl
    djnz .l
    pop hl
    ret

;@@ zs_hit
;@deps zs_maskof zs_dirtyv
; HL -> a rectangle: NZ when a cell of it is dirty; HL kept
zs_hit:
    push hl
    call zs_maskof
    ld c,a
    ld a,(hl)
    inc hl
    ld b,(hl)
    ld e,a
    ld d,0
    ld hl,zs_dirty
    add hl,de
.l: ld a,(hl)
    and c
    jr nz,.x
    inc hl
    djnz .l
.x: pop hl
    ret

;@@ zs_dirtyv
;@ram zs_dirty 24
; a bit a group of 4 columns, a byte a row: cells drawn again this frame
zs_dirtyv:

;@@ zs_touch
;@deps zs_dirtyv
; DE = a cell's attribute's address: its row's group marked dirty; AF BC
; HL changed
zs_touch:
    ld a,d
    sub 0x58
    add a,a
    add a,a
    add a,a
    ld b,a
    ld a,e
    rlca
    rlca
    rlca
    and 7
    or b
    ld c,a
    ld b,0
    ld hl,zs_dirty
    add hl,bc
    ld a,e
    rrca
    rrca
    and 7
    ld b,a
    ld a,1
    jr z,.s
.l: add a,a
    djnz .l
.s: or (hl)
    ld (hl),a
    ret
;@else
;@@ rt_dl_mux
;@deps rt_dl_vars zx_erase_rects zx_spr
; the flush: the cells the sprites covered the frame before drawn again
; (zx_spr recorded them), then the front list drawn
rt_dl_mux:
    call zx_erase_rects
    ld a,(rv_dl_len)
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
    call zx_spr
    pop hl
    pop bc
    inc hl
    inc hl
    inc hl
    inc hl
    djnz .dr
    ret

;@endif

;@@ zx_erase_rects
;@deps zx_erase
;@ram zs_rects 128
;@ram zs_nrect 1
;@ram zs_rp 2
; the rectangles of cells the sprites drawn cover (zx_spr records one a
; sprite: first row, rows, first column, columns) drawn again from the
; maps; the list emptied for the next drawing
zx_erase_rects:
    ld hl,zs_rects
    ld (zs_rp),hl
    ld a,(zs_nrect)
    or a
    ret z
    ld b,a
    xor a
    ld (zs_nrect),a
.l: push bc
    ld a,(hl)
    ld (ze_r),a
    inc hl
    add a,(hl)
    dec a
    ld (ze_r1),a
    inc hl
    ld a,(hl)
    ld (ze_c),a
    inc hl
    ld a,(hl)
    ld (ze_n),a
    inc hl
    push hl
    call zx_erase
    pop hl
    pop bc
    djnz .l
    ret

;@@ zx_erase
;@deps zx_cell rt_txt_vars zx_glinit
;@ram ze_r 1
;@ram ze_r1 1
;@ram ze_c 1
;@ram ze_n 1
;@ram ze_k 1
; the cells of rows ze_r to ze_r1, columns ze_c on ze_n of them, drawn
; again from the maps, a row of cells at a time (their addresses
; advanced, not computed)
zx_erase:
.row:
    ld a,(ze_r)
    ld d,a
    ld a,(ze_c)
    ld e,a
    call zx_cell            ; HL bitmap, DE attribute of the row's first cell
    push hl
    ld h,d
    ld l,e
    ld bc,zx_map - 0x5800   ;@scr 2
    add hl,bc
    ld b,h
    ld c,l                  ; BC = its place in the map
    pop hl
    ld a,(ze_n)
    ld (ze_k),a
.cell:
    inc b                   ; the attribute map: 768 on
    inc b
    inc b
    ld a,(bc)
    ld (de),a
    dec b
    dec b
    dec b
    ld a,(bc)               ; the code: its glyph's rows
    inc bc
    push de
    ld e,a
    ld d,ZX_GL >> 8
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    pop de
    ld a,h
    sub 7
    ld h,a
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
;@deps zx_erase_rects
;@if CLASH
;@deps zx_clash
;@endif
; A = y, E = x, C = the pattern, B = the colour (a display list's entry):
; the rows of its frame's box (spr_zx_box) and the bytes its pixels touch
; at this shift (spr_zx_desc: where, the first, how many) ORed into the
; bitmap, clipped at the right and at the bottom; its rectangle of cells
; recorded for the erase; with sprites clash its ink into those cells
zx_spr:
    ld d,a
    ld a,b
    ld (zs_ink),a
    ld a,c                  ; the frame
    rrca
    rrca
    and 63
    ld c,a
    ld l,a                  ; its box: spr_zx_box + frame * 4
    ld h,0
    add hl,hl
    add hl,hl
    push hl
    ld a,l
    add a,spr_zx_box & 255
    ld l,a
    ld a,h
    adc a,spr_zx_box >> 8
    ld h,a
    ld a,(hl)               ; the first row
    add a,d
    pop hl
    ret c
    cp 192
    ret nc
    ld (zs_y),a             ; the box's top
    ld d,a
    push hl
    ld a,l
    add a,(spr_zx_box + 1) & 255
    ld l,a
    ld a,h
    adc a,(spr_zx_box + 1) >> 8
    ld h,a
    ld a,(hl)               ; rows - 1 (255: an empty frame)
    pop hl
    inc a
    ret z
    ld b,a
    ld a,192
    sub d                   ; rows to the bottom
    cp b
    jr nc,.r
    ld b,a
.r: ld a,b
    ld (zs_rows),a
    add hl,hl               ; the shift's descriptor: spr_zx_desc + frame * 32 + (x & 7) * 4
    add hl,hl
    add hl,hl
    ld a,e
    and 7
    add a,a
    add a,a
    add a,l
    ld l,a
    ld bc,spr_zx_desc
    add hl,bc
    ld c,(hl)               ; the source
    inc hl
    ld b,(hl)
    inc hl
    ld a,e
    rrca
    rrca
    rrca
    and 31
    add a,(hl)              ; + its first byte: the first column
    cp 32
    ret nc
    inc hl
    ld e,(hl)               ; the bytes
    ld h,b
    ld l,c
    ld c,a
    ld b,e
    ld a,32                 ; at most to the right edge
    sub c
    cp b
    jr nc,.wok
    ld b,a
.wok:
    push hl
    push bc                 ; its rectangle of cells, for the erase (and the clash)
    ld hl,(zs_rp)
    ld a,(zs_y)
    rrca
    rrca
    rrca
    and 31
    ld (hl),a               ; the first row
    ld d,a
    ld a,(zs_rows)
    dec a
    ld e,a
    ld a,(zs_y)
    add a,e
    rrca
    rrca
    rrca
    and 31
    sub d
    inc a
    inc hl
    ld (hl),a               ; rows
    inc hl
    ld (hl),c               ; the first column
    inc hl
    ld (hl),b               ; columns
    inc hl
    ld (zs_rp),hl
    ld hl,zs_nrect
    inc (hl)
;@if CLASH
    ld (zc_n),a
    ld a,d
    ld (zc_r),a
    call zx_clash
;@endif
    pop bc
    ld a,(zs_y)             ; the pixel row's address
    ld e,a
    and 7
    ld h,a
    ld a,e
    and 0xC0
    rrca
    rrca
    rrca
    or h
    or 0x40                 ;@scr 1
    ld h,a
    ld a,e
    and 0x38
    rlca
    rlca
    or c
    ld l,a
    pop de                  ; DE = the source
    ld a,b
    ld b,0
    ld c,a
    ld a,(zs_rows)
    ld b,a                  ; B = the rows
    ld a,c
    cp 2
    jr c,.w1
    jr z,.w2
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
    inc h
    ld a,h
    and 7
    jr z,.x3
.n3:
    djnz .w3
    ret
.x3:
    ld a,l
    add a,32
    ld l,a
    jr c,.n3
    ld a,h
    sub 8
    ld h,a
    jr .n3
.w2:
    ld a,(de)
    or (hl)
    ld (hl),a
    inc de
    inc l
    ld a,(de)
    or (hl)
    ld (hl),a
    inc de
    inc de
    dec l
    inc h
    ld a,h
    and 7
    jr z,.x2
.n2:
    djnz .w2
    ret
.x2:
    ld a,l
    add a,32
    ld l,a
    jr c,.n2
    ld a,h
    sub 8
    ld h,a
    jr .n2
.w1:
    ld a,(de)
    or (hl)
    ld (hl),a
    inc de
    inc de
    inc de
    inc h
    ld a,h
    and 7
    jr z,.x1
.n1:
    djnz .w1
    ret
.x1:
    ld a,l
    add a,32
    ld l,a
    jr c,.n1
    ld a,h
    sub 8
    ld h,a
    jr .n1

;@@ zx_clash
;@deps zx_coltab
;@ram zc_r 1
;@ram zc_n 1
; sprites clash: the sprite's ink (zs_ink, a colour of the game) into the
; attributes of the cells its box covers (zc_r, zc_n rows; C = the first
; column, B = the columns); their paper kept. The cells' maps keep the old
; attribute, so the erase puts it back.
zx_clash:
    push bc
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
    pop bc
    ld e,c
    ld c,a                  ; the ink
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
    or 0x58                 ;@scr 1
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
; (the glyph pages, the attribute page), remembered in the maps

;@@ zw_tiles
;@deps zx_glinit
; the tiles' patterns into the glyph pages (codes 128 up), their
; attributes into their page (an animation changes the pages)
zw_tiles:
    ld hl,zw_tile_src
    ld e,128
    ld c,ZW_NT
.t: ld d,ZX_GL >> 8
    ld b,8
.k: ld a,(hl)
    ld (de),a
    inc hl
    inc d
    djnz .k
    inc e
    dec c
    jr nz,.t
    ld hl,zw_tile_attr
    ld de,ZX_AT + 128
    ld bc,ZW_NT
    ldir
    ret

;@@ zw_show
;@ram zw_pending 1
; a new room in the buffer: drawn at the next frame's start (zw_present)
zw_show:
    ld a,1
    ld (zw_pending),a
    ret

;@@ zw_rows
;@deps zx_cell zx_glinit rt_txt_vars
; the room's rows from its buffer: the maps, the bitmap, the attributes
; (on the screen with the shadow screen; else in a scratch row, the
; attribute page's first 32 bytes, zw_present putting them after), a
; row of cells at a time, its pointers advanced (~315 T a cell; on the
; 48K a cell whose tile does not change ~70)
zw_rows:
    ld bc,zw_room
    exx
    ld hl,zx_map + ZW_TOP8 * 4
    exx
    ld d,ZW_TOP8 / 8
.row:
    push de
    ld e,0
    call zx_cell            ; HL bitmap, DE attribute
;@if SHADOW
    push de
    exx
    pop de
    exx
;@else
;@if SCROLL
    push de                 ; a scroller's view: its attributes on the screen
    exx
    pop de
    exx
;@else
    exx
    ld de,ZX_AT
    exx
;@endif
;@endif
.cell:
    ld a,(bc)               ; the tile
    inc bc
    ld e,a
    exx
;@if SHADOW
    ld c,a                  ; the same tile as the hidden screen shows: its cell as it is
    ld b,h
    ld a,h
.zh: add a,9                ; the hidden screen's map: 6 pages on (screen 5's) or 9 (7's)
    ld h,a
    ld a,c
    cp (hl)
    ld h,b
    jr z,.same
;@else
    cp (hl)                 ; the 48K: the same tile as the old room's, its cell as it is
    jr z,.same              ; (a sprite's trace there goes at the next erase)
;@endif
    ld (hl),a               ; the map
    ld c,a
    ld b,ZX_AT >> 8
    ld a,(bc)               ; its attribute
    ld (de),a
    inc e
    inc h
    inc h
    inc h
    ld (hl),a               ; the attribute map
    dec h
    dec h
    dec h
    inc hl
    exx
    ld d,ZX_GL >> 8
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    ld a,h
    sub 7
    ld h,a
    inc l
    ld a,l
    and 31
    jp nz,.cell
    pop de
    inc d
    ld a,d
    cp (ZW_TOP8 + ZW_H8) / 8
    jp nz,.row
    ret
.same:
;@if SHADOW
    ld (hl),a               ; the map and the attribute map still (the old room's)
    ld c,a
    ld b,ZX_AT >> 8
    ld a,(bc)
    inc h
    inc h
    inc h
    ld (hl),a
    dec h
    dec h
    dec h
;@endif
    inc hl
    inc e
    exx
    inc l
    ld a,l
    and 31
    jp nz,.cell
    pop de
    inc d
    ld a,d
    cp (ZW_TOP8 + ZW_H8) / 8
    jp nz,.row
    ret

;@@ zw_present
;@deps zw_show zw_rows
;@if SHADOW
;@deps zx_flip zx_redraw zx_unsprite
;@endif
; the pending room drawn (LIBRARY D12). The 48K: the world's attributes
; black, the room drawn, the attributes back: no frame shows a room half
; drawn. The 128K: the whole screen drawn on the hidden one (bank 7 or 5),
; shown at the next frame's start
zw_present:
    ld a,(zw_pending)
    or a
    ret z
    xor a
    ld (zw_pending),a
;@if SHADOW
    call zx_unsprite        ; the shown screen as its maps say: its codes kept
    ld a,(rv_shadow)
    or a
    ld hl,zx_map + ZW_TOP8 * 4
    ld de,zx_hm5 + ZW_TOP8 * 4
    ld a,9                  ; screen 5 shown: 7 drawn, its map 9 pages on
    jr z,.s5
    ld de,zx_hm7 + ZW_TOP8 * 4
    ld a,6
.s5:
    ld (zw_rows.zh + 1),a
    ld bc,ZW_SIZE
    ldir
    call zx_flip            ; the routines draw on the hidden screen
    ld d,0
    ld c,ZW_TOP8 / 8
    call zx_redraw          ; the rows above the world, from the maps
    call zw_rows
    ld d,(ZW_TOP8 + ZW_H8) / 8
    ld a,24
    sub d
    ld c,a
    call zx_redraw          ; the rows below
    halt
    ld a,(rv_shadow)
    xor 8
    ld (rv_shadow),a
    or 0x17                 ; bank 7 at 0xC000, the 48 BASIC's ROM, the screen
    ld bc,0x7FFD
    out (c),a
;@else
    ld hl,ATTRS + ZW_TOP8 * 4       ;@scr 2
    ld de,ATTRS + ZW_TOP8 * 4 + 1   ;@scr 2
    ld bc,ZW_SIZE - 1
    ld (hl),0
    ldir
    call zw_rows
    ld hl,zx_amap + ZW_TOP8 * 4
    ld de,ATTRS + ZW_TOP8 * 4       ;@scr 2
    ld bc,ZW_SIZE
    ldir
;@endif
    ret

;@@ zx_redraw
;@deps zx_cell zx_glinit rt_txt_vars
; C rows from row D drawn again from the maps (C = 0: none)
zx_redraw:
    ld a,c
    or a
    ret z
.row:
    push bc
    push de
    ld e,0
    call zx_cell
    push hl
    ld h,d
    ld l,e
    ld bc,zx_map - 0x5800   ;@scr 2
    add hl,bc
    ld b,h
    ld c,l
    pop hl
.cell:
    inc b
    inc b
    inc b
    ld a,(bc)
    ld (de),a
    dec b
    dec b
    dec b
    ld a,(bc)
    inc bc
    push de
    ld e,a
    ld d,ZX_GL >> 8
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ld a,(de)
    ld (hl),a
    pop de
    ld a,h
    sub 7
    ld h,a
    inc e
    inc l
    ld a,l
    and 31
    jp nz,.cell
    pop de
    pop bc
    inc d
    dec c
    jp nz,.row
    ret

;@@ zx_unsprite
;@deps zx_erase_rects
; the sprites drawn at the last flush erased: the screen shown as its
; maps say
zx_unsprite:
    jp zx_erase_rects

;@@ zx_flip
;@ram rv_shadow 1
; the screen the routines draw on, 5 or 7: every instruction marked ;@scr
; in them (their addresses in zx_scr_tab, made by the compiler) has the
; screen's high byte, its bit 7 flipped (0x40/0xC0, 0x58/0xD8)
zx_flip:
    ld hl,zx_scr_tab
.l: ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld a,d
    or e
    ret z
    ld a,(de)
    xor 0x80
    ld (de),a
    jr .l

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
; the frame's pattern into the animated tile's glyph rows, and the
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
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zw_tile_src
    add hl,de               ; HL = the frame's pattern
    ld e,b
    ld d,ZX_GL >> 8         ; into the animated tile's rows of the glyph pages
    ld b,8
.k: ld a,(hl)
    ld (de),a
    inc hl
    inc d
    djnz .k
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

;@@ zt_tiles_load
;@deps zx_glinit
; T.load() on the Spectrum: HL = the patterns (8 bytes a tile), DE = the
; attributes (a byte a tile), C = the first code, B = how many: into the
; glyph pages and the attributes' page (as zw_tiles does a world's)
zt_tiles_load:
    push bc
    push de
    ld e,c
.t: ld d,ZX_GL >> 8
    push bc
    ld b,8
.k: ld a,(hl)
    ld (de),a
    inc hl
    inc d
    djnz .k
    pop bc
    inc e
    djnz .t
    pop hl
    pop bc
    ld e,c
    ld d,ZX_AT >> 8
    ld c,b
    ld b,0
    ldir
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
.l: push de                 ; row, column
    push bc
    call zx_cell            ; HL its bitmap, DE its attribute: zx_glyph's
    pop bc
    push bc
    ld a,c
    call zx_glyph
    pop bc
    pop de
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

; ---- the 48K's songs on the beeper (Mml.beeper_song, mynos-3rsx.53.3.3):
; two voices, each a 16-bit phase accumulator whose bit 12 is its square
; wave, put out in turn (the speaker averages them: pulse interleaving),
; 125 T-states a turn (28,000 a second). A song plays while the loop
; waits for the frame interrupt (zbs_halt instead of halt): the frame's
; work is silent, the interrupt a click; the border black meanwhile.

;@@ zbs_vars
;@ram zbs_song 2
;@ram zbs_ptr 2
;@ram zbs_left 2
;@ram zbs_fa 2
;@ram zbs_fb 2
;@ram zbs_pa 2
;@ram zbs_pb 2
zbs_vars:

;@@ zbs_play
;@deps zbs_vars
; HL = a beeper song: played from its start by zbs_halt
zbs_play:
    ld (zbs_song),hl
    inc hl
    ld (zbs_ptr),hl
    ld hl,0
    ld (zbs_left),hl
    ld (zbs_fa),hl
    ld (zbs_fb),hl
    ret

;@@ zbs_stop
;@deps zbs_vars
zbs_stop:
    ld hl,0
    ld (zbs_song),hl
    ret

;@@ zbs_halt
;@deps zbs_vars
; the loop's wait for the frame interrupt: a halt, or while a song plays,
; the song played until the interrupt has come (sys_frame changed); its
; place and phases kept for the next wait
zbs_halt:
    ld hl,(zbs_song)
    ld a,h
    or l
    jr nz,.go
    halt
    ret
.go:
    ld a,(sys_frame)
    ld (.cp + 1),a
    ld hl,(zbs_pb)
    ld de,(zbs_fb)
    exx
    ld hl,(zbs_pa)
    ld de,(zbs_fa)
    ld bc,(zbs_left)
    ld a,b
    or c
    jr z,.next
.t: add hl,de                   ; voice a
    ld a,h
    and 0x10
    out (0xFE),a
    exx
    add hl,de                   ; voice b
    ld a,h
    and 0x10
    out (0xFE),a
    exx
    dec bc
    ld a,(sys_frame)
.cp:cp 0                        ; patched: the frame at the start
    jr nz,.done
    ld a,b
    or c
    jp nz,.t
.next:
    ; the next segment: its turns, voice a's step, voice b's
    push hl
    ld hl,(zbs_ptr)
.rd:ld c,(hl)
    inc hl
    ld b,(hl)
    inc hl
    ld a,b
    or c
    jr z,.end
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld a,(hl)
    inc hl
    exx
    ld e,a
    exx
    ld a,(hl)
    inc hl
    exx
    ld d,a
    exx
    ld (zbs_ptr),hl
    pop hl
    jp .t
.end:
    ld hl,(zbs_song)            ; its end: again from the start, or stopped
    ld a,(hl)
    inc hl
    or a
    jr nz,.rd
    pop hl
    ld hl,0
    ld (zbs_song),hl
    xor a
    out (0xFE),a
    halt
    ret
.done:
    ld (zbs_left),bc
    ld (zbs_pa),hl
    ld (zbs_fa),de
    exx
    ld (zbs_pb),hl
    ld (zbs_fb),de
    exx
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

; ---------------------------------------------------------------- ula.*
; LIBRARY L24c: the Spectrum's hardware from the game's code

;@@ zx_ula_border
;@ram rv_border 1
; A = a colour of the Spectrum's (0-7): the border (kept for the beeper)
zx_ula_border:
    and 7
    ld (rv_border),a
    out (0xFE),a
    ret

;@@ zx_ula_aaddr
; D = column (0-31), E = row (0-23): HL = the cell's attribute
zx_ula_aaddr:
    ld l,e
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld a,l
    or d
    ld l,a
    ld a,h
    or 0x58                 ;@scr 1
    ld h,a
    ret

;@@ zx_ula_attr
;@deps zx_ula_aaddr
; D = column, E = row, A = an attribute: written
zx_ula_attr:
    ld c,a
    call zx_ula_aaddr
    ld (hl),c
    ret

;@@ zx_ula_attr_at
;@deps zx_ula_aaddr
; D = column, E = row: A = its attribute
zx_ula_attr_at:
    call zx_ula_aaddr
    ld a,(hl)
    ret

;@@ zx_ula_addr
; A = column (0-31), E = pixel line (0-191): HL = the bitmap's byte
zx_ula_addr:
    ld d,a
    ld a,e
    and 7
    ld h,a
    ld a,e
    rra
    rra
    rra
    and 0x18
    or h
    or 0x40                 ;@scr 1
    ld h,a
    ld a,e
    rla
    rla
    and 0xE0
    or d
    ld l,a
    ret

;@@ zx_ula_beep
;@ram rv_border 1
; HL = half periods, DE = each one's delay, in iterations of 26 T: the
; beeper, blocking (the border kept)
zx_ula_beep:
    ld a,(rv_border)
    ld c,a
.half:
    ld a,c
    xor 0x10
    ld c,a
    out (0xFE),a
    push de
.wait:
    dec de
    ld a,d
    or e
    jr nz,.wait
    pop de
    dec hl
    ld a,h
    or l
    jr nz,.half
    ld a,(rv_border)
    out (0xFE),a
    ret

;@@ zx_ula_keys
; A = a half-row's port high byte (0xFE: CAPS SHIFT..V, ..., 0x7F:
; SPACE..B): A = its five keys (bits 0-4, 0 = held)
zx_ula_keys:
    in a,(0xFE)
    ret

;@@ zx_dzx0
; screen … picture: HL = its data, ZX0 (src/zx0.ml), DE = where it goes
; (the screen: its lines from 0x4000, its attributes from 0x5800).
; Einar Saukas and Urusergi's ZX0 decoder, its "standard" version (68
; bytes), github.com/einar-saukas/ZX0: (c) 2021 Einar Saukas, BSD 3-clause
; licence (doc/ZX0-LICENSE)
zx_dzx0:
    ld bc,0xFFFF            ; the default offset 1 kept
    push bc
    inc bc
    ld a,0x80
.literals:
    call .elias             ; the length
    ldir                    ; the literals
    add a,a                 ; from the last offset, or a new one?
    jr c,.new_offset
    call .elias             ; the length
.copy:
    ex (sp),hl              ; the source kept, the offset back
    push hl                 ; the offset kept
    add hl,de               ; the destination - the offset
    ldir                    ; copied from there
    pop hl                  ; the offset back
    ex (sp),hl              ; the offset kept, the source back
    add a,a                 ; literals next, or a new offset?
    jr nc,.literals
.new_offset:
    pop bc                  ; the last offset dropped
    ld c,0xFE               ; a negative offset
    call .elias_loop        ; its high part
    inc c
    ret z                   ; the end marker
    ld b,c
    ld c,(hl)               ; its low part
    inc hl
    rr b                    ; its last bit the length's first
    rr c
    push bc                 ; the new offset kept
    ld bc,1                 ; the length
    call nc,.elias_backtrack
    inc bc
    jr .copy
.elias:
    inc c                   ; interlaced Elias gamma
.elias_loop:
    add a,a
    jr nz,.elias_skip
    ld a,(hl)               ; 8 more bits
    inc hl
    rla
.elias_skip:
    ret c
.elias_backtrack:
    add a,a
    rl c
    rl b
    jr .elias_loop

;@@ zx_dzx0_far
;@deps zx_dzx0 zt_bank_vars
; screen … picture … data N: HL = its data in bank A (the 128K's own
; number), DE = where it goes; that bank mapped in page 2 while it is
; decompressed (rv_bank first, as the trampolines), the caller's back after
zx_dzx0_far:
    ld c,a
    ld a,(rv_bank)
    push af
    ld a,c
    call .map
    call zx_dzx0
    pop af
.map:
    ld (rv_bank),a
    or 0x10
    ld bc,0x7FFD
    out (c),a
    ret

;@@ zx_pic_cells
;@deps zx_dzx0_far zx_dzx0 zx_cell
;@ram zpc_rc 2
;@ram zpc_dark 1
;@ram zpc_tint 2
; screen … picture … cells: HL = its data (its bytes cell by cell, then its
; attributes), A = its bank (0: in reach as it is), B = its rows, C = its
; columns (the top half, 2048 bytes at most); zx_pic_cells_d: D = its
; first columns not drawn (dark N: a part hidden, never shown a frame, its
; colours black): decompressed into the bottom third (its colours black
; meanwhile), its cells copied into place (centred, from the top), its
; attributes, the third cleared
zx_pic_cells:
    ld d,0
zx_pic_cells_e:
    ld (zpc_rc),bc
    ld e,a
    ld a,d
    ld (zpc_dark),a
    ld a,e
    push af
    push hl
    ld hl,0x5A00            ;@scr 2 the bottom third's attributes black
    ld de,0x5A01            ;@scr 2
    ld bc,255
    ld (hl),b
    ldir
    pop hl
    pop af
    ld de,0x5000            ;@scr 2
    or a
    jr z,.near
    call zx_dzx0_far
    jr .copy
.near:
    call zx_dzx0
.copy:
    ; (tint T: its attributes mapped through T's 8 colours while hidden,
    ; ink and paper each; T forgotten after)
    ld hl,(zpc_tint)
    ld a,h
    or l
    jr z,.notint
    ex de,hl
    ld hl,0
    ld (zpc_tint),hl
    ld bc,(zpc_rc)
    xor a
.mu:
    add a,c
    djnz .mu
    ld b,a
    ld l,a
    add hl,hl
    add hl,hl
    add hl,hl
    ld a,h
    add a,0x50              ;@scr 1
    ld h,a                  ; HL: its attributes, B: how many
.ti:
    push bc
    ld c,(hl)
    ld a,c
    and 7
    call .map
    ld b,a                  ; its ink
    ld a,c
    rrca
    rrca
    rrca
    and 7
    call .map
    rlca
    rlca
    rlca
    or b
    ld b,a
    ld a,c
    and 0xC0
    or b
    ld (hl),a
    inc hl
    pop bc
    djnz .ti
    jr .notint
.map:
    push hl
    ld l,a
    ld h,0
    add hl,de
    ld a,(hl)
    pop hl
    ret
.notint:
    ld hl,0x5000            ;@scr 2
    ld bc,(zpc_rc)
    ld a,32
    sub c
    srl a
    ld e,a                  ; E: its first column
    ld d,0                  ; D: the row
.row:
    push bc
    push de
    ld b,c
    ld a,(zpc_dark)         ; (its first columns skipped: past their bytes)
    or a
    jr z,.cell
    ld b,a
    add a,e
    ld e,a
    ld a,b
    add a,a
    add a,a
    add a,a
    add a,l
    ld l,a
    jr nc,.nc
    inc h
.nc:
    ld a,c
    sub b
    ld b,a
.cell:
    push bc
    push de
    push hl
    call zx_cell            ; HL: the cell's first line
    ex de,hl
    pop hl
    ld b,8
.ln:
    ld a,(hl)
    ld (de),a
    inc hl
    inc d
    djnz .ln
    pop de
    pop bc
    inc e
    djnz .cell
    pop de
    pop bc
    inc d
    ld a,d
    cp b
    jr c,.row
    ; its attributes: C a row, B rows, from 0x5800 + its first column
    ld a,32
    sub c
    srl a
    ld e,a
    ld d,0x58               ;@scr 1
.arow:
    push bc
    push de
    ld a,(zpc_dark)
    or a
    jr z,.acp
    ld b,a
.az:
    xor a
    ld (de),a
    inc de
    inc hl
    dec c
    djnz .az
.acp:
    ld b,0
    ldir
    pop de
    ex de,hl
    ld bc,32
    add hl,bc
    ex de,hl
    pop bc
    djnz .arow
    ld hl,0x5000            ;@scr 2
    ld de,0x5001            ;@scr 2
    ld bc,2047
    ld (hl),0
    ldir
    ret

;@@ zx_pic_tint
;@deps zx_pic_cells
; … picture … cells tint T: HL = T (8 colours), for the picture drawn next
zx_pic_tint:
    ld (zpc_tint),hl
    ret

;@@ zx_pic_cells_d
;@deps zx_pic_cells
; zx_pic_cells with D (dark N): its first D columns not drawn
zx_pic_cells_d:
    jp zx_pic_cells_e

;@@ zx_ula_kempston
; A = the Kempston joystick (port 0x1F: right, left, down, up, fire)
zx_ula_kempston:
    in a,(0x1F)
    ret

; ---------------------------------------------------------------- Scroller cells
; LIBRARY L5 on the Spectrum: one screen. The steps count the bytes of
; the MSX's table behind (ZS_CHUNK a frame, the same frames on every
; machine); at the swap the new view goes into zw_room and zw_rows
; redraws its cells that changed, bitmap and attributes, on the screen
; shown (~315 T a cell changed, ~70 one not)

;@@ zs_vars
;@ram zs_top 2
;@ram zs_atop 2
;@ram zs_from 2
;@ram zs_state 1
;@ram zs_dir 1
;@ram zs_done 2
zs_vars:

;@@ zs_draw
;@deps zs_vars zw_rows
; the view from map row zs_top: into zw_room, its changed cells drawn
zs_draw:
    ld hl,(zs_top)
;@if CROAD
    ld a,l
    and 31
    ld l,a
    ld h,0
;@endif
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zs_map
    add hl,de
    ld de,zw_room
    ld bc,ZW_SIZE
    ldir
    jp zw_rows

;@@ zs_show
;@deps zs_draw
;@if SCROLL2
;@deps zs2_sync
;@endif
;@if CROAD
;@deps zs_gen_view
;@endif
; HL = a row of the map: the view from it, drawn
zs_show:
;@if CROAD
    push hl
    call zs_gen_view
    pop hl
;@endif
    ld (zs_top),hl
    ld (zs_atop),hl
    ld (zs_from),hl
    xor a
    ld (zs_state),a
;@if SCROLL2
    call zs_draw
    jp zs2_sync
;@else
    jp zs_draw
;@endif

;@@ zs_start
;@deps zs_show zw_tiles
; the tiles in the glyph pages, the view at the map's bottom
zs_start:
    call zw_tiles
    ld hl,ZS_LAST
    jp zs_show

;@@ zs_step
;@deps zs_vars zs_draw
;@if SCROLL2
;@deps zs2_begin zs2_rows zs2_swap
;@endif
;@if CROAD
;@deps zs_gen_next
;@endif
; A = the direction (-1 up the map, +1 down, 0 none): A = 2 the view
; moved a row (redrawn now), 1 the step complete (the MSX's table behind
; full), 0 otherwise
zs_step:
    ld c,a
    ld b,0
    ld a,(zs_state)
    cp 2
    jr nz,.moving
    push bc
    ld a,(zs_dir)
    ld e,a
    rla
    sbc a,a
    ld d,a
    ld hl,(zs_top)
    add hl,de
    ld (zs_top),hl
    xor a
    ld (zs_state),a
;@if SCROLL2
    call zs2_swap
;@else
    call zs_draw
;@endif
    pop bc
    ld b,2
;@if SCROLL2
    ld a,b                  ; the swap's frame (~35 kT): the next step
    ret                     ; begins at the next call
;@endif
.moving:
    ld a,c
    or a
    jr z,.ret
    bit 7,a
    jr z,.down
    ld hl,(zs_top)
    ld a,h
    or l
    jr z,.stop
    jr .go
.down:
    ld hl,(zs_top)
    ld de,ZS_LAST
    or a
    sbc hl,de
    jr nc,.stop
.go:
    ld a,(zs_state)
    or a
    jr z,.begin
    ld a,(zs_dir)
    cp c
    jr z,.fill
.begin:
;@if CROAD
    push bc
    ld a,c
    call zs_gen_next
    pop bc
;@endif
    ld a,c
    ld (zs_dir),a
    ld hl,0
    ld (zs_done),hl
    ld a,1
    ld (zs_state),a
;@if SCROLL2
    push bc
    call zs2_begin
    pop bc
;@endif
.fill:
;@if SCROLL2
    push bc
    ld a,ZS2_K
    call zs2_rows
    pop bc
;@endif
    ld hl,(zs_done)
    ld de,ZS_CHUNK
    add hl,de
    ld (zs_done),hl
    ld de,ZS_VIEW
    or a
    sbc hl,de
    jr c,.ret
    ld a,2
    ld (zs_state),a
    ld a,(zs_dir)
    ld e,a
    rla
    sbc a,a
    ld d,a
    ld hl,(zs_top)
    add hl,de
    ld (zs_atop),hl
    ld b,1
    jr .ret
.stop:
    xor a
    ld (zs_state),a
.ret:
    ld a,b
    ret


;@@ zx_ula_cell
;@deps zx_cell
; ula.cell(x, y, T, a): HL = 8 pattern bytes, B = column, C = row, A =
; the attribute: the cell's bitmap and attribute (~250 T)
zx_ula_cell:
    push af
    push hl
    ld d,c
    ld e,b
    call zx_cell
    pop bc
    push de
    ex de,hl
    ld h,b
    ld l,c
    ld b,8
.l: ld a,(hl)
    ld (de),a
    inc hl
    inc d
    djnz .l
    pop hl
    pop af
    ld (hl),a
    ret

;@@ zx_7ffd_vars
;@ram rv_7ffd 1 0x10
; the 128K's last write to port 0x7FFD (it cannot be read back)
zx_7ffd_vars:

;@@ zx_ula_shadow
;@deps zx_7ffd_vars
; ula.shadow on/off (128K): A = 8 shows the screen of bank 7, 0 that of
; bank 5 (port 0x7FFD bit 3; the bank at 0xC000 and the ROM kept)
zx_ula_shadow:
    ld b,a
    ld a,(rv_7ffd)
    and 0xF7
    or b
    ld (rv_7ffd),a
    ld bc,0x7FFD
    out (c),a
    ret

;@@ zx_ula_bank
;@deps zx_ula_shadow
; ula.bank(A) (128K): bank A at 0xC000 (port 0x7FFD bits 0-2; the screen
; shown and the ROM kept)
zx_ula_bank:
    and 7
    ld b,a
    ld a,(rv_7ffd)
    and 0xF8
    or b
    ld (rv_7ffd),a
    ld bc,0x7FFD
    out (c),a
    ret

; ---- Scroller cells, axis x, on the Spectrum (LIBRARY L5): hscroll.asm's
; state machine and frames (the MSX's rows a frame, counted), the view
; drawn on the screen shown at the swap from the map's columns, only its
; cells that changed (zw_rows), as the vertical scroller's zs_draw; the
; rest of hscroll.asm (the tiles under, flags, spans, progress) as is

;@@ zsx_draw
;@deps zsx_vars zw_rows
; HL = a map column: the view's 32 columns of each row into zw_room, drawn
zsx_draw:
    ld de,zs_map
    add hl,de
    ld de,zw_room
    ld a,ZSX_ROWS
.r: push hl
    ld bc,32
    ldir
    pop hl
    ld bc,ZSX_W
    add hl,bc
    dec a
    jr nz,.r
    jp zw_rows

;@@ zsx_show
;@deps zsx_vars zsx_aim zsx_draw
;@if SCROLL2
;@deps zs2_sync
;@endif
; HL = a map column: the view from it, drawn
zsx_show:
    ld (zsx_left),hl
    ld (zsx_start),hl
    push hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld (zsx_world_x),hl
    pop hl
    push hl
    call zsx_aim
    xor a
    ld (zsx_shift),a
    ld (zs_state),a
    pop hl
;@if SCROLL2
    call zsx_draw
    jp zs2_sync
;@else
    jp zsx_draw
;@endif

;@@ zsx_begin
;@deps zsx_show zw_tiles
; the tiles in the glyph pages, the view at the map's first column
zsx_begin:
    call zw_tiles
    ld hl,0
    jp zsx_show

;@@ zsx_step
;@deps zsx_vars zsx_aim zsx_draw
;@if SCROLL2
;@deps zsx2_begin zs2_rows zs2_swap
;@endif
; A = dx (+1 right in the map, -1 left, 0 holds), first thing in a frame:
; A = 2 the view moved a column (redrawn now), 1 the step complete (the
; MSX's table behind full: zsx_shift), 0 otherwise
zsx_step:
    ld c,a
    xor a
    ld (zsx_shift),a
    ld b,0
    ld a,(zs_state)
    cp 2
    jr nz,.moving
    push bc
    ld hl,(zsx_tleft)
    ld (zsx_left),hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld (zsx_world_x),hl
    xor a
    ld (zs_state),a
;@if SCROLL2
    call zs2_swap           ; (the next view on the hidden screen: shown)
;@else
    ld hl,(zsx_tleft)
    call zsx_draw
;@endif
    pop bc
    ld b,2
.moving:
    ld a,c
    or a
    jr z,.ret
    ld hl,(zsx_left)
    jp p,.right
    ld a,h
    or l
    jr z,.stop
    jr .go
.right:
    ld de,ZSX_LAST
    or a
    sbc hl,de
    jr nc,.stop
.go:
    ld a,(zs_state)
    or a
    jr z,.new
    ld a,(zs_dir)
    cp c
    jr z,.fill
.new:
    ld a,c
    ld (zs_dir),a
    ld hl,(zsx_left)
    inc hl
    or a
    jp p,.t
    dec hl
    dec hl
.t:
    ld (zsx_tleft),hl
    xor a
    ld (zs_done),a
    inc a
    ld (zs_state),a
;@if SCROLL2
    push bc
    call zsx2_begin
    pop bc
;@endif
.fill:
;@if SCROLL2
    push bc
    ld a,ZS2_K
    call zs2_rows
    pop bc
;@endif
    ld a,(zs_done)
    add a,ZSX_RPF
    ld (zs_done),a
    cp ZSX_ROWS
    jr c,.ret
    ld a,2
    ld (zs_state),a
    ld hl,(zsx_tleft)
    call zsx_aim
    ld a,c
    or a
    ld a,-8
    jp p,.sh
    ld a,8
.sh:
    ld (zsx_shift),a
    ld b,1
.ret:
    ld a,b
    ret
.stop:
    xor a
    ld (zs_state),a
    ld a,b
    ret

; ---- the 128K's two screens from Zeta (LIBRARY L24c, L9): bank 7 kept at
; 0xC000 from the boot (the program under 0xC000), its screen at 0xC000
; and bank 5's at 0x4000 both writable

;@@ zx_ula_draw_to
;@deps zx_flip
;@ram rv_drawto 1 5
; ula.draw_to(A = 5 or 7): the screen the runtime's routines draw on
; (text, tiles, sprites): their marked instructions moved to it (zx_flip)
zx_ula_draw_to:
    ld hl,rv_drawto
    cp (hl)
    ret z
    ld (hl),a
    jp zx_flip

;@@ zc_vars
;@ram zc_src 2
;@ram zc_msk 2
;@ram zc_x 1
;@ram zc_y 1
;@ram zc_w 1
;@ram zc_h 1
;@ram zc_t 1
;@ram zc_row 1
;@ram zc_c 1
; Canvas on the Spectrum (LIBRARY L9, D20): pages 5 (0x4000) and 7
; (0xC000); g_zc_front the page shown, g_zc_back the one drawn on
zc_vars:

;@@ zc_base
;@deps zc_vars
; A = the high byte of a page's screen: B = the page (7: 0xC0, else 0x40)
zc_base:
    ld a,b
    cp 7
    ld a,0x40
    ret nz
    ld a,0xC0
    ret

;@@ zc_addr
;@deps zc_base
; D = a character column, E = a pixel line, B = the page: HL = the byte
zc_addr:
    call zc_base
    ld h,a
    ld a,e
    and 0xC0
    rrca
    rrca
    rrca
    or h
    ld h,a
    ld a,e
    and 7
    or h
    ld h,a
    ld a,e
    and 0x38
    rlca
    rlca
    or d
    ld l,a
    ret

;@@ zc_aaddr
;@deps zc_base
; D = a character column, E = a character row, B = the page: HL = its
; attribute
zc_aaddr:
    call zc_base
    or 0x18
    ld h,a
    ld a,e
    rrca
    rrca
    rrca
    and 3
    add a,h
    ld h,a
    ld a,e
    and 7
    rrca
    rrca
    rrca
    or d
    ld l,a
    ret

;@@ zc_blit
;@deps zc_vars zc_addr zc_aaddr
; a cell of an image onto the back page: zc_src its bytes (zc_h rows of
; zc_w bytes, then its mask's, then its attributes' rows), zc_x its
; character column, zc_y its first line; zc_t 0: opaque, the attributes
; too; 1: through the mask (the background where the image is
; transparent), the attributes kept. The lines past 191 left out.
; In: HL = the cell, D = the column, E = the line, B = w, C = h, A = t
zc_blit:
    ld (zc_src),hl
    ld (zc_t),a
    ld a,d
    ld (zc_x),a
    ld a,e
    ld (zc_y),a
    ld a,b
    ld (zc_w),a
    ld a,c
    ld (zc_h),a
    ld hl,(zc_src)
    ld a,(zc_h)
    ld b,a
    ld a,(zc_w)
    ld e,a
    ld d,0
    push hl
.mw:
    add hl,de
    djnz .mw
    ld (zc_msk),hl
    pop hl
    ld a,(zc_y)
    ld (zc_row),a
    ld a,(zc_h)
    ld c,a
.row:
    ld a,(zc_row)
    cp 192
    jr nc,.rows_done
    push bc
    push hl
    ld e,a
    ld a,(zc_x)
    ld d,a
    ld a,(g_zc_back)
    ld b,a
    call zc_addr
    ex de,hl
    pop hl
    ld a,(zc_w)
    ld b,a
    ld a,(zc_t)
    or a
    jr nz,.masked
.op:
    ld a,(hl)
    ld (de),a
    inc hl
    inc e
    djnz .op
    jr .next
.masked:
    ld ix,(zc_msk)
.mk:
    ld a,(de)
    and (ix+0)
    or (hl)
    ld (de),a
    inc hl
    inc ix
    inc e
    djnz .mk
    ld (zc_msk),ix
.next:
    ld a,(zc_row)
    inc a
    ld (zc_row),a
    pop bc
    dec c
    jr nz,.row
.rows_done:
    ld a,(zc_t)
    or a
    ret nz
    ; the attributes: after the mask
    ld hl,(zc_src)
    ld a,(zc_h)
    add a,a
    ld b,a
    ld a,(zc_w)
    ld e,a
    ld d,0
.aw:
    add hl,de
    djnz .aw
    ld a,(zc_h)
    add a,7
    rrca
    rrca
    rrca
    and 31
    ld c,a
    ld a,(zc_y)
    rrca
    rrca
    rrca
    and 31
    ld (zc_row),a
.arow:
    ld a,(zc_row)
    cp 24
    ret nc
    push bc
    push hl
    ld e,a
    ld a,(zc_x)
    ld d,a
    ld a,(g_zc_back)
    ld b,a
    call zc_aaddr
    ex de,hl
    pop hl
    ld a,(zc_w)
    ld c,a
    ld b,0
    ldir
    ld a,(zc_row)
    inc a
    ld (zc_row),a
    pop bc
    dec c
    jr nz,.arow
    ret

;@@ zc_fill
;@deps zc_vars zc_addr zc_aaddr
; a rectangle of the back page in a colour: zc_x, zc_w in character
; columns, zc_y, zc_h in lines, zc_c the colour (0..7, 8..15 bright): its
; pixels off, the attributes of its cells paper and ink the colour.
; In: D = the column, E = the line, B = w, C = h, A = the colour
zc_fill:
    ld (zc_c),a
    ld a,d
    ld (zc_x),a
    ld a,e
    ld (zc_y),a
    ld a,b
    ld (zc_w),a
    ld a,c
    ld (zc_h),a
    ld a,(zc_y)
    ld (zc_row),a
    ld a,(zc_h)
    ld c,a
.row:
    ld a,(zc_row)
    cp 192
    jr nc,.attrs
    ld e,a
    ld a,(zc_x)
    ld d,a
    ld a,(g_zc_back)
    ld b,a
    call zc_addr
    ld a,(zc_w)
    ld b,a
.px:
    ld (hl),0
    inc l
    djnz .px
    ld a,(zc_row)
    inc a
    ld (zc_row),a
    dec c
    jr nz,.row
.attrs:
    ld a,(zc_c)
    ld b,a
    and 7
    ld c,a
    rlca
    rlca
    rlca
    or c
    bit 3,b
    jr z,.nb
    or 0x40
.nb:
    ld (zc_t),a             ; the attribute
    ld a,(zc_y)
    rrca
    rrca
    rrca
    and 31
    ld (zc_row),a
    ld a,(zc_y)
    ld c,a
    ld a,(zc_h)
    add a,c
    dec a
    rrca
    rrca
    rrca
    and 31
    ld c,a
    ld a,(zc_row)
    neg
    add a,c
    inc a
    ld c,a                  ; the character rows touched
.arow:
    ld a,(zc_row)
    cp 24
    ret nc
    ld e,a
    ld a,(zc_x)
    ld d,a
    ld a,(g_zc_back)
    ld b,a
    call zc_aaddr
    ld a,(zc_w)
    ld b,a
    ld a,(zc_t)
.ac:
    ld (hl),a
    inc l
    djnz .ac
    ld a,(zc_row)
    inc a
    ld (zc_row),a
    dec c
    jr nz,.arow
    ret

;@@ zc_copy
;@deps zc_vars zc_addr zc_aaddr
; a rectangle from page zc_t to the back page, the same place: zc_x, zc_w
; in character columns, zc_y, zc_h in lines; the attributes of the
; character rows it touches too (restore, copy_page).
; In: D = the column, E = the line, B = w, C = h, A = the page from
zc_copy:
    ld (zc_t),a
    ld a,d
    ld (zc_x),a
    ld a,e
    ld (zc_y),a
    ld a,b
    ld (zc_w),a
    ld a,c
    ld (zc_h),a
    ld a,(zc_y)
    ld (zc_row),a
    ld a,(zc_h)
    ld c,a
.row:
    ld a,(zc_row)
    cp 192
    jr nc,.attrs
    push bc
    ld e,a
    ld a,(zc_x)
    ld d,a
    ld a,(g_zc_back)
    ld b,a
    push de
    call zc_addr
    pop de
    push hl
    ld a,(zc_t)
    ld b,a
    call zc_addr
    pop de
    ld a,(zc_w)
    ld c,a
    ld b,0
    ldir
    ld a,(zc_row)
    inc a
    ld (zc_row),a
    pop bc
    dec c
    jr nz,.row
.attrs:
    ld a,(zc_y)
    rrca
    rrca
    rrca
    and 31
    ld (zc_row),a
    ld a,(zc_y)
    ld c,a
    ld a,(zc_h)
    add a,c
    dec a
    rrca
    rrca
    rrca
    and 31
    ld c,a
    ld a,(zc_row)
    neg
    add a,c
    inc a
    ld c,a
.arow:
    ld a,(zc_row)
    cp 24
    ret nc
    push bc
    ld e,a
    ld a,(zc_x)
    ld d,a
    ld a,(g_zc_back)
    ld b,a
    push de
    call zc_aaddr
    pop de
    push hl
    ld a,(zc_t)
    ld b,a
    call zc_aaddr
    pop de
    ld a,(zc_w)
    ld c,a
    ld b,0
    ldir
    ld a,(zc_row)
    inc a
    ld (zc_row),a
    pop bc
    dec c
    jr nz,.arow
    ret

;@@ zc_show
;@deps zc_vars
;@if ZX128
;@deps zx_7ffd_vars
;@endif
; the front page shown (128K: port 0x7FFD's bit 3, bank 7 kept at 0xC000)
zc_show:
;@if ZX128
    ld a,(g_zc_front)
    cp 7
    ld a,0x17
    jr nz,.s
    ld a,0x1F
.s:
    ld (rv_7ffd),a
    ld bc,0x7FFD
    out (c),a
;@endif
    ret

;@@ zt_canvas_vblank
;@deps zc_show
; Canvas, the frame interrupt's half: a page posted by present() swapped
; with the front one and shown
zt_canvas_vblank:
    ld a,(g_zc_posted)
    or a
    ret z
    xor a
    ld (g_zc_posted),a
    ld a,(g_zc_back)
    ld b,a
    ld a,(g_zc_front)
    ld (g_zc_back),a
    ld a,b
    ld (g_zc_front),a
    jp zc_show

; ---- the 128K's second screen for a vertical scroller (LIBRARY L5, D62):
; the next view drawn on the hidden screen ZS2_K rows a frame while the
; step fills (its cells compared with what that screen shows, zx_hm5 or
; zx_hm7), then at the swap the rest, the shown screen's sprites erased,
; the rows outside the view copied across, the maps moved over (zx_map
; and zx_amap: the screen shown), the routines moved to it (zx_flip) and
; the screen shown at the next frame's interrupt (zs2_vblank)

;@@ zs2_vars
;@deps zs_vars zx_flip zc_vars
;@ram zs2_row 1
;@ram zs2_post 1
;@ram zs2_bm 2
;@ram zs2_at 2
;@ram zs2_src 2
;@ram zs2_srcp 2
zs2_vars:

;@@ zs2_hid
;@deps zs2_vars
; B = the hidden page (5 or 7), HL = its map (zx_hm5, zx_hm7)
zs2_hid:
    ld a,(rv_shadow)
    or a
    ld b,7
    ld hl,zx_hm7
    ret z
    ld b,5
    ld hl,zx_hm5
    ret

;@@ zs2_pages
;@deps zs2_vars
; B = the shown page, C = the hidden one
zs2_pages:
    ld a,(rv_shadow)
    or a
    ld bc,0x0507
    ret z
    ld bc,0x0705
    ret

;@@ zs2_sync
;@deps zs2_hid
; after a view drawn on the shown screen: its map is zx_map, the hidden
; screen's unknown (0: every cell drawn again)
zs2_sync:
    call zs2_hid
    push hl
    ld a,(rv_shadow)
    or a
    ld de,zx_hm5
    jr z,.s
    ld de,zx_hm7
.s: ld hl,zx_map
    ld bc,768
    ldir
    pop hl
    ld d,h
    ld e,l
    inc de
    ld (hl),0
    ld bc,767
    ldir
    xor a
    ld (zs2_row),a
    ld (zs2_post),a
    ret

;@@ zs2_begin
;@deps zs2_vars
; a step begun: the view one row on (zs_dir), from the map, none drawn yet
zs2_begin:
    ld a,(zs_dir)
    ld e,a
    rla
    sbc a,a
    ld d,a
    ld hl,(zs_top)
    add hl,de
;@if CROAD
    ld a,l
    and 31
    ld l,a
    ld h,0
;@endif
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zs_map
    add hl,de
    ld (zs2_src),hl         ; the next view's first row in the map
    ld (zs2_srcp),hl        ; (the row to draw next: ZS2_STRIDE a row)
    xor a
    ld (zs2_row),a
    ret

;@@ zsx2_begin
;@deps zs2_vars zsx_vars
; a step along x begun: the next view from map column zsx_tleft (its
; rows ZSX_W apart), none drawn yet
zsx2_begin:
    ld hl,(zsx_tleft)
    ld de,zs_map
    add hl,de
    ld (zs2_src),hl
    ld (zs2_srcp),hl
    xor a
    ld (zs2_row),a
    ret

;@@ zs2_rows
;@deps zs2_hid zc_addr zc_aaddr
; A = rows: the next ones of the next view drawn on the hidden screen,
; the cells its map says differ; each row's of zx_map (the shown screen)
; into the shown screen's history, for its next turn hidden
zs2_rows:
    ld c,a
.row:
    ld a,(zs2_row)
    cp ZS_ROWS
    ret nc
    push bc
    ld l,a                  ; the view's row in the map
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl               ; the row * 32: zx_map's row to the history
    ld de,(zs2_srcp)        ; the row's tiles in the map, the next one's
    push de                 ; ZS2_STRIDE on (32 down the map, ZSX_W along x)
    push hl
    ex de,hl
    ld de,ZS2_STRIDE
    add hl,de
    ld (zs2_srcp),hl
    pop hl
    ld de,zx_map + ZS_ROW0 * 32
    add hl,de
    ld a,(rv_shadow)
    or a
    ld de,zx_hm5 - zx_map
    jr z,.hs
    ld de,zx_hm7 - zx_map
.hs:
    ex de,hl
    add hl,de
    ex de,hl                ; DE = the shown screen's history row
    REPT 32
    ldi
    ENDR
    pop de                  ; DE = the tiles
    call zs2_hid            ; B = the hidden page, HL = its map
    ld a,(zs2_row)
    add a,ZS_ROW0
    ld (zc_y),a             ; the character row
    push bc
    ld c,a
    ld b,0
    ex de,hl                ; HL = the tiles, DE = the map
    push hl
    ld l,c
    ld h,b
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,de
    ex de,hl                ; DE = the map's row
    pop hl                  ; HL = the tiles
    pop bc                  ; B = the hidden page
    push hl
    push de
    ld d,0                  ; the row's first attribute and first line
    ld a,(zc_y)
    ld e,a
    push de
    call zc_aaddr
    ld (zs2_at),hl
    pop de
    ld a,e
    add a,a
    add a,a
    add a,a
    ld e,a
    call zc_addr
    ld (zs2_bm),hl
    pop de
    pop hl
    xor a
    ld (zc_x),a
.cell:
    ld a,(de)
    cp (hl)
    jr z,.same
    ld a,(hl)
    ld (de),a               ; the hidden screen's map
    push hl
    push de
    ld c,a                  ; the tile
    ld hl,(zs2_at)
    ld a,(zc_x)
    or l
    ld l,a
    ld b,ZX_AT >> 8
    ld a,(bc)
    ld (hl),a               ; its attribute
    ld hl,(zs2_bm)
    ld a,(zc_x)
    or l
    ld l,a
    ld e,c
    ld d,ZX_GL >> 8
    REPT 7
    ld a,(de)
    ld (hl),a
    inc d
    inc h
    ENDR
    ld a,(de)
    ld (hl),a
    pop de
    pop hl
.same:
    inc hl
    inc de
    ld a,(zc_x)
    inc a
    ld (zc_x),a
    cp 32
    jr nz,.cell
    ld a,(zs2_row)
    inc a
    ld (zs2_row),a
    pop bc
    dec c
    jp nz,.row
    ret

;@@ zs2_swap
;@deps zs2_rows zs2_pages zs2_copy zx_unsprite zx_flip zc_addr zc_aaddr
; the step's end: the view's last rows, the sprites off the shown screen,
; the rows outside the view copied from it, the maps over, the routines
; to the other screen, shown at the next interrupt
zs2_swap:
    ld a,ZS_ROWS
    call zs2_rows
    call zx_unsprite
    IF ZS_HUDN
    ld hl,zs_hudrows        ; the HUD's rows: shown -> hidden, lines and attributes
    ld b,ZS_HUDN
.hud:
    push bc
    ld a,(hl)
    inc hl
    push hl
    ld (zc_y),a
    add a,a
    add a,a
    add a,a
    ld (zc_row),a
    ld c,8
.ln:
    push bc
    call zs2_pages
    ld a,(zc_row)
    ld e,a
    ld d,0
    push bc
    call zc_addr
    pop bc
    push hl
    ld b,c
    call zc_addr
    ex de,hl
    pop hl
    ld bc,32
    ldir
    ld a,(zc_row)
    inc a
    ld (zc_row),a
    pop bc
    dec c
    jr nz,.ln
    call zs2_pages
    ld a,(zc_y)
    ld e,a
    ld d,0
    push bc
    call zc_aaddr
    pop bc
    push hl
    ld b,c
    call zc_aaddr
    ex de,hl
    pop hl
    ld bc,32
    ldir
    pop hl
    pop bc
    djnz .hud
    ENDIF
    ld a,(rv_shadow)        ; the hidden screen's map into zx_map (the
    or a                    ; shown one's went to its history at the step's begin)
    ld hl,zx_hm7 + ZS_ROW0 * 32
    ld b,7
    jr z,.m
    ld hl,zx_hm5 + ZS_ROW0 * 32
    ld b,5
.m: push bc
    ld de,zx_map + ZS_ROW0 * 32
    call zs2_copy
    pop bc                  ; the attributes' map: the hidden screen's own
    ld d,0
    ld e,ZS_ROW0
    call zc_aaddr
    ld de,zx_amap + ZS_ROW0 * 32
    call zs2_copy
    call zx_flip            ; the routines on the other screen
    ld a,(rv_shadow)
    xor 8
    ld (rv_shadow),a
    ld a,1
    ld (zs2_post),a
    ret

;@@ zs2_copy
; ZS_ROWS rows of 32 bytes from HL to DE (ldi: 16 T a byte)
zs2_copy:
    ld a,ZS_ROWS
.r:
    REPT 32
    ldi
    ENDR
    dec a
    jp nz,.r
    ret

;@@ zs2_vblank
;@if SCROLL2
;@deps zs2_vars
;@endif
; the frame interrupt's half: the screen a swap made the shown one
zs2_vblank:
;@if SCROLL2
    ld a,(zs2_post)
    or a
    ret z
    xor a
    ld (zs2_post),a
    ld a,(rv_shadow)
    or 0x17
    ld bc,0x7FFD
    out (c),a
;@endif
    ret
