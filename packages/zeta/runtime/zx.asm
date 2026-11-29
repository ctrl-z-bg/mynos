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
; the cursor (column, row) and the attribute text is written in (white
; on black: 7)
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
;@deps rt_txt_vars
; A = a character, HL = its cell's bitmap, DE = its attribute: the cell
; drawn. 32-127 from the ROM's font in rv_attr; 128 up the world's tiles
; (zw_tile_pat, their attribute zw_tile_attr) when the game has them
zx_glyph:
    ld c,a
;@if TILES
    cp 128
    jr nc,.tile
;@endif
    ld a,(rv_attr)
    ld (de),a
    push hl
    ld l,c
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,0x3C00
    add hl,de
    ex de,hl
    pop hl
.copy:
    ld b,8
.l: ld a,(de)
    ld (hl),a
    inc de
    inc h
    djnz .l
    ret
;@if TILES
.tile:
    sub 128
    push hl
    ld l,a
    ld h,0
    push hl
    ld bc,zw_tile_attr
    add hl,bc
    ld a,(hl)
    ld (de),a
    pop hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zw_tile_pat
    add hl,de
    ex de,hl
    pop hl
    jr .copy
;@endif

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
; the screen cleared: the bitmap to 0, every attribute rv_attr; the cursor
; home
rt_txt_clear:
    ld hl,0x4000
    ld de,0x4001
    ld bc,6143
    ld (hl),0
    ldir
    ld hl,0x5800
    ld de,0x5801
    ld bc,767
    ld a,(rv_attr)
    ld (hl),a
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
; A = a colour: the border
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
