; msxcell.asm: the Spectrum's cells on the MSX's screen 2 (game … cells,
; mynos-4zav.77: Knossos on the MSX1): a game written for the Spectrum
; first keeps its screen as the Spectrum's, cells of 8 x 8 in a bitmap with
; an attribute each: screen 2 with its names 0 to 255 three times (as the
; BIOS leaves them), a cell (row r, column c) the patterns' 8 bytes at
; r * 256 + c * 8, its colours 0x2000 further, the same byte 8 times.
;
; The same memory as the Spectrum's, so that a game's assembly reads and
; writes it alike: zx_amap, each cell's attribute (the Spectrum's, FLASH
; BRIGHT PAPER INK; not zx_map, its character: none of a game's assembly on
; the MSX reads it, and the RAM is short: Knossos's duel and labyrinth
; together); the glyph
; pages ZX_GL (row k of code c at ZX_GL + 256 k + c: the characters 32-127,
; the BIOS's font or the game's, the tiles from 128) and ZX_AT (the tiles'
; attributes), at the top of the RAM (gen.ml keeps the program's under
; them). An attribute becomes the TMS9918's colours as it is written
; (zc_tms: the nearest, FLASH none). zx_ula_attr and zt_border are the
; Spectrum's own (D, E, A; A), for a game's assembly.
;
; gen.ml calls these for text, number, cls, color, border, screen, the
; font and a tiles' load (the rt_txt_* and zt_* of zx.asm, here zc_*),
; each inside di.

;@@ zc_vars
;@ram rv_txtx 1
;@ram rv_txty 1
;@ram rv_attr 1 7
;@ram rv_attr3 3 0x070707
;@ram zx_amap 768
; the cursor (column, row); the attribute text is written in, a third of
; the screen each (white on black: 7); what each cell shows
ZX_GL equ 0xE900            ; the glyph pages (8 of them)
ZX_AT equ 0xF100            ; the tiles' colours (codes 128 up)
ZC_PAT equ 0x0000           ; screen 2's patterns, its colours (the BIOS's)
ZC_COL equ 0x2000
ZC_NAM equ 0x1800
zc_vars:

;@@ zc_at
;@deps zc_vars
; E = column, C = row: the cursor
zc_at:
    ld a,e
    ld (rv_txtx),a
    ld a,c
    ld (rv_txty),a
    ret

;@@ zc_home
;@deps zc_vars
zc_home:
    xor a
    ld (rv_txtx),a
    ld (rv_txty),a
    ret

;@@ zc_cell
; D = row (0-23), E = column (0-31): HL = the cell's patterns in the VRAM
; (H the row, L the column * 8), DE kept
zc_cell:
    ld h,d
    ld a,e
    add a,a
    add a,a
    add a,a
    ld l,a
    ret

;@@ zc_putc
;@deps zc_vars zc_cell zc_glyph zc_glinit
; A = a character (32-127; 128 up: a tile) at the cursor, in its third's
; colour (a tile in its own); the cursor one column on
zc_putc:
    ld c,a
    ld a,(rv_txty)
    ld d,a
    ld a,(rv_txtx)
    ld e,a
    inc a
    ld (rv_txtx),a
    call zc_cell
    ld a,c
    jp zc_glyph

;@@ zc_glyph
;@deps zc_vars zc_draw
; A = a character or a tile, HL = its cell (zc_cell's): drawn, and
; remembered in zx_amap
zc_glyph:
    ld c,a
    cp 128
    jr nc,.tile
    ld a,h                  ; the third's colour
    rrca
    rrca
    rrca
    and 3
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
.tile:
    push hl                 ; its own: ZX_AT's
    ld h,ZX_AT >> 8
    ld l,c
    ld b,(hl)
    pop hl
.remember:
    push hl                 ; its place in the maps: row * 32 + column
    ld a,l
    rrca
    rrca
    rrca
    and 31
    ld e,a
    ld a,h
    rrca
    rrca
    rrca
    ld d,a
    and 0xE0
    or e
    ld e,a
    ld a,d
    and 3
    ld d,a
    ld hl,zx_amap
    add hl,de
    ld (hl),b
    pop hl
    ld a,c
    jp zc_draw

;@@ zc_draw
;@deps zc_vars zc_tms
;@if CELLFIG
;@deps zf_vars zf_tvars zf_dirty
;@endif
; A = a character or a tile, B = its attribute, HL = its cell (zc_cell's):
; drawn from the glyph pages (not remembered): its 8 patterns' bytes (43 T
; a byte: the TMS9918's 29 kept), its colours 8 times. HL kept
zc_draw:
    push hl                 ; (the attribute's colours: zc_tms)
    ld hl,zc_tms
    ld e,a
    ld a,b
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld b,(hl)
    pop hl
    ld d,ZX_GL >> 8
;@if CELLFIG
    ; (the large sprites' backdrop on, backdrop tiles: the glyph drawn in
    ; it, its cell marked for the next flush, figmsx.asm; its colour as ever)
    ld a,(zf_on)
    or a
    jr z,.vram
    push hl
    push de
    ld d,h                  ; (zf_dirty: D the row, E the column)
    ld a,l
    rrca
    rrca
    rrca
    and 31
    ld e,a
    call zf_dirty
    pop de
    ld a,h
    add a,zf_bg >> 8
    ld h,a
    ld c,8
.bg:
    ld a,(de)
    ld (hl),a
    inc l
    inc d
    dec c
    jr nz,.bg
    pop hl
    jr .col
.vram:
;@endif
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    or 0x40 | (ZC_PAT >> 8)
    out (VDP_CTRL),a
    ld c,8
.p: ld a,(de)
    out (VDP_DATA),a
    inc d
    dec c
    jr nz,.p
.col:
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    or 0x40 | (ZC_COL >> 8)
    out (VDP_CTRL),a
    ld a,b
    ld c,8
.c: out (VDP_DATA),a
    dec c
    jr nz,.c
    ret

;@@ zc_puts
;@deps zc_putc
; the zero-terminated string HL at the cursor
zc_puts:
    ld a,(hl)
    or a
    ret z
    push hl
    call zc_putc
    pop hl
    inc hl
    jr zc_puts

;@@ zc_write
;@deps zc_putc
; B (>= 1) characters from HL at the cursor
zc_write:
    ld a,(hl)
    push hl
    push bc
    call zc_putc
    pop bc
    pop hl
    inc hl
    djnz zc_write
    ret

;@@ zc_num
;@deps rt_utoa zc_write
;@ram rv_numbuf 5
; print HL (unsigned) in decimal; C = width (0 = no padding, 1..5 zero-padded)
zc_num:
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
    jp zc_write
.w: ld a,5
    sub c
    ld e,a
    ld d,0
    add hl,de
    ld b,c
    jp zc_write

;@@ zc_clear
;@deps zc_vars zc_home zc_tms rt_vram_wr rt_wrvdp rt_screen zc_flash
;@if CELLFIG
;@deps zf_tvars
;@endif
; cls: screen 2 (set if another is shown: the BIOS's names), the patterns
; 0, every colour rv_attr's (and so the maps: spaces in it); the cursor
; home. The display off while the VRAM
; is filled (the TMS9918 then takes a byte at any pace: 14 T a byte, not
; 29), on again after if it was
zc_clear:
;@if CELLFIG
    xor a                   ; (the large sprites' backdrop no more the screen)
    ld (zf_on),a
;@endif
    ld a,(SCRMOD)
    cp 2
    jr z,.s2
    ld a,2
    ei                      ; (CHGMOD waits for the frame)
    call rt_screen
    di
.s2:
    ld a,(RG1SAV)
    push af
    and 0xBF
    ld b,a
    ld c,1
    call rt_wrvdp
    ld b,20                 ; (the blanking taken at the line's end: a line's
    djnz $                  ; 228 T waited before the VRAM at any pace, openMSX's check)
    ld hl,ZC_PAT
    ld e,0
    call .fill
    ld hl,zc_tms            ; (rv_attr's colours)
    ld a,(rv_attr)
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld e,(hl)
    ld hl,ZC_COL
    call .fill
    pop af
    ld b,a
    ld c,1
    call rt_wrvdp
    jp zc_reset
.fill:                      ; 6144 bytes E from HL
    call rt_vram_wr
    ld a,e
    ld c,VDP_DATA
    ld b,24 * 8
.f: out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    out (c),a
    djnz .f
    ret
; (the names, the maps)
zc_reset:
    ld hl,ZC_NAM            ; the names: 0 to 255, three times
    call rt_vram_wr
    ld b,3
.n: xor a
.n1:
    out (VDP_DATA),a
    nop
    nop
    inc a
    jr nz,.n1
    djnz .n
zc_reset_maps:
    xor a                   ; (no cell flashing: zc_flash)
    ld (zcf_n),a
    ld a,(rv_attr)
    ld hl,zx_amap
    ld de,zx_amap + 1
    ld bc,767
    ld (hl),a
    ldir
    jp zc_home

;@@ zc_color
;@deps zc_vars zc_coltab
; A = ink, B = paper (colours of the game): the attribute text is written
; in (BRIGHT if the ink is a light one), as zx.asm's zt_color
zc_color:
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
    ld hl,zc_coltab
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld a,(hl)
    ret

;@@ zc_screen
;@deps zc_vars zc_clear rt_wrvdp
; A = 0: screen 2, white on black, a black border, cleared; 1 (screen
; keep): as it is, only the maps cleared (inside di)
zc_screen:
    or a
    jr nz,.keep
    ld a,7
    ld (rv_attr),a
    ld (rv_attr3),a
    ld (rv_attr3 + 1),a
    ld (rv_attr3 + 2),a
    ld a,15
    ld (FORCLR),a
    ld a,1
    ld (BAKCLR),a
    ld (BDRCLR),a
    ld a,(RG7SAV)
    and 0xF0
    or 1
    ld b,a
    ld c,7
    call rt_wrvdp
    jp zc_clear
.keep:
    jp zc_reset_maps

;@@ zc_coltab
; the colours of the game (the TMS9918's numbers) as the Spectrum's: ink
; 0-7, bit 3 BRIGHT (zx.asm's zx_coltab)
zc_coltab:
    db 0, 0, 4, 12, 1, 9, 2, 13, 10, 10, 6, 14, 4, 3, 7, 15

;@@ zc_tms
; a Spectrum's attribute (FLASH BRIGHT PAPER INK) as the TMS9918's colours
; (ink << 4 | paper, the nearest: the isometric worlds' ink and paper
; alike, check.ml; FLASH none)
zc_tms:
    db 0x11,0x41,0x61,0xD1,0xC1,0x71,0xA1,0xE1,0x14,0x44,0x64,0xD4,0xC4,0x74,0xA4,0xE4
    db 0x16,0x46,0x66,0xD6,0xC6,0x76,0xA6,0xE6,0x1D,0x4D,0x6D,0xDD,0xCD,0x7D,0xAD,0xED
    db 0x1C,0x4C,0x6C,0xDC,0xCC,0x7C,0xAC,0xEC,0x17,0x47,0x67,0xD7,0xC7,0x77,0xA7,0xE7
    db 0x1A,0x4A,0x6A,0xDA,0xCA,0x7A,0xAA,0xEA,0x1E,0x4E,0x6E,0xDE,0xCE,0x7E,0xAE,0xEE
    db 0x11,0x51,0x81,0xD1,0x31,0x71,0xB1,0xF1,0x15,0x55,0x85,0xD5,0x35,0x75,0xB5,0xF5
    db 0x18,0x58,0x88,0xD8,0x38,0x78,0xB8,0xF8,0x1D,0x5D,0x8D,0xDD,0x3D,0x7D,0xBD,0xFD
    db 0x13,0x53,0x83,0xD3,0x33,0x73,0xB3,0xF3,0x17,0x57,0x87,0xD7,0x37,0x77,0xB7,0xF7
    db 0x1B,0x5B,0x8B,0xDB,0x3B,0x7B,0xBB,0xFB,0x1F,0x5F,0x8F,0xDF,0x3F,0x7F,0xBF,0xFF
    db 0x11,0x41,0x61,0xD1,0xC1,0x71,0xA1,0xE1,0x14,0x44,0x64,0xD4,0xC4,0x74,0xA4,0xE4
    db 0x16,0x46,0x66,0xD6,0xC6,0x76,0xA6,0xE6,0x1D,0x4D,0x6D,0xDD,0xCD,0x7D,0xAD,0xED
    db 0x1C,0x4C,0x6C,0xDC,0xCC,0x7C,0xAC,0xEC,0x17,0x47,0x67,0xD7,0xC7,0x77,0xA7,0xE7
    db 0x1A,0x4A,0x6A,0xDA,0xCA,0x7A,0xAA,0xEA,0x1E,0x4E,0x6E,0xDE,0xCE,0x7E,0xAE,0xEE
    db 0x11,0x51,0x81,0xD1,0x31,0x71,0xB1,0xF1,0x15,0x55,0x85,0xD5,0x35,0x75,0xB5,0xF5
    db 0x18,0x58,0x88,0xD8,0x38,0x78,0xB8,0xF8,0x1D,0x5D,0x8D,0xDD,0x3D,0x7D,0xBD,0xFD
    db 0x13,0x53,0x83,0xD3,0x33,0x73,0xB3,0xF3,0x17,0x57,0x87,0xD7,0x37,0x77,0xB7,0xF7
    db 0x1B,0x5B,0x8B,0xDB,0x3B,0x7B,0xBB,0xFB,0x1F,0x5F,0x8F,0xDF,0x3F,0x7F,0xBF,0xFF

;@@ zx_ula_attr
;@deps zc_tms zc_vars zc_flash
; D = column, E = row, A = an attribute (the Spectrum's): the cell's
; colours written, and zx_amap's (the screen's attributes on the MSX,
; every writer keeps them: a game's assembly reads them there, its
; screen's behind a port); the Spectrum's routine, for a game's assembly;
; the interrupts as they were
zx_ula_attr:
    push af                 ; (zx_amap + 32 E + D)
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
    ld bc,zx_amap
    add hl,bc
    pop af
    ld (hl),a
    bit 7,a                 ; (FLASH: the cell flashed, zc_flash)
    jr z,.nf
    push de
    push af
    ld a,d                  ; (zc_flash_add: D the row, E the column)
    ld d,e
    ld e,a
    call zc_flash_add
    pop af
    pop de
.nf:
    ld hl,zc_tms
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld c,(hl)
    ld a,d                  ; 0x2000 + E * 256 + D * 8
    add a,a
    add a,a
    add a,a
    ld l,a
    ld a,e
    or 0x60
    ld h,a
    ld a,i                  ; (P/V: the interrupts were on; read again if off: an
    jp pe,.iff1             ; interrupt taken during it clears P/V on an NMOS Z80,
    ld a,i                  ; the MSX's, and the second read is true)
.iff1:
    di
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    out (VDP_CTRL),a
    ld a,c
    ld b,8
.c: out (VDP_DATA),a
    nop
    djnz .c
    ret po
    ei
    ret

;@@ zt_border
;@deps rt_wrvdp
; A = a colour (the game's): the border (the Spectrum's routine, for a
; game's assembly: the TMS9918's R#7; the interrupts as they were)
zt_border:
    and 15
    ld (BDRCLR),a
    ld b,a
    ld a,(RG7SAV)
    and 0xF0
    or b
    ld b,a
    ld c,7
    ld a,i                  ; (P/V: the interrupts were on; read again if off: an
    jp pe,.iff2             ; interrupt taken during it clears P/V on an NMOS Z80,
    ld a,i                  ; the MSX's, and the second read is true)
.iff2:
    di
    push af
    call rt_wrvdp
    pop af
    ret po
    ei
    ret

;@@ zc_glinit
;@deps zc_vars
; the glyph pages: the BIOS's characters 32-127 (CGTABL, in the main ROM)
zc_glinit:
    ld hl,(CGTABL)
    ld de,32 * 8
    add hl,de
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

;@@ zc_font
;@deps zc_glinit
; font T (SPEC B1): HL = a font's table (a character's code, its 8 rows
; ... 0) or 0 (none): the BIOS's characters again, then the font's
zc_font:
    push hl
    call zc_glinit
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

;@@ zc_tiles_load
;@deps zc_vars
; HL = the tiles' patterns (8 bytes each), DE = their colour bytes, C =
; the first code, B = how many: into the glyph pages and ZX_AT
zc_tiles_load:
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

;@@ zc_pic
;@deps zc_vars zc_tms rt_wrvdp zt_bank_vars
;@ram zcp_rc 2
;@ram zcp_dark 1
;@ram zcp_tint 2
;@ram zcp_home 1
;@ram zcp_am 2
; screen … picture (check.ml): HL = its data in bank A (its bytes cell by
; cell, a row of cells after another, then its attributes, the Spectrum's),
; B = its rows, C = its columns, D = its first columns not drawn (dark N:
; never shown, left as cleared): drawn centred, from the top, the display
; off meanwhile (18 T a byte), its attributes through zcp_tint's colours if
; set (tint T, forgotten after). Maps bank A in page 2 (gen.ml keeps this
; in page 1), the one there before put back
zc_pic:
    di
    ld (zcp_rc),bc
    ld e,a
    ld a,d
    ld (zcp_dark),a
    ld a,(rv_bank)
    ld (zcp_home),a
    ld a,e
    ld (rv_bank),a
    ld (0x77FF),a
    push hl
    ld a,(RG1SAV)           ; the display off
    push af
    and 0xBF
    ld b,a
    ld c,1
    call rt_wrvdp
    ld b,20                 ; (the blanking taken at the line's end: a line's
    djnz $                  ; 228 T waited before the VRAM at any pace, openMSX's check)
    pop af
    pop hl
    push af
    ld bc,(zcp_rc)
    ld a,32                 ; E: its first column drawn
    sub c
    srl a
    ld e,a
    ld a,(zcp_dark)
    add a,e
    ld e,a
    ld d,0                  ; D: the row
.prow:
    ei                      ; (the frame's interrupt let in between rows: the music on,
    nop                     ; as on the Spectrum; each row sets its address again)
    di
    push bc
    call .skip              ; (the dark columns' bytes)
    call .skip
    call .skip
    call .skip
    call .skip
    call .skip
    call .skip
    call .skip
    ld a,e
    add a,a
    add a,a
    add a,a
    out (VDP_CTRL),a
    ld a,d
    or 0x40
    out (VDP_CTRL),a
    ld a,(zcp_dark)
    neg
    add a,c
    add a,a
    add a,a
    add a,a
    ld b,a                  ; (columns - dark) x 8 (0: 256)
    ld c,VDP_DATA
.po:
    outi
    jp nz,.po
    pop bc
    inc d
    djnz .prow
    ld bc,(zcp_rc)          ; its attributes
    ld d,0
.arow:
    ei                      ; (the frame's interrupt let in between rows: the music on,
    nop                     ; as on the Spectrum; each row sets its address again)
    di
    push bc
    call .skip
    push hl                 ; (its attributes in zx_amap too: zx_amap + 32 D + E)
    ld l,d
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld a,l
    or e
    ld l,a
    ld bc,zx_amap
    add hl,bc
    ld (zcp_am),hl
    pop hl
    pop bc
    push bc
    ld a,e
    add a,a
    add a,a
    add a,a
    out (VDP_CTRL),a
    ld a,d
    or 0x60
    out (VDP_CTRL),a
    ld a,(zcp_dark)
    neg
    add a,c
    jr z,.anext
    ld b,a
.ac:
    ld a,(hl)
    inc hl
    call .tint
    push hl
    ld hl,(zcp_am)
    ld (hl),a
    inc hl
    ld (zcp_am),hl
    ld hl,zc_tms
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld a,(hl)
    pop hl
    ld c,8
.a8:
    out (VDP_DATA),a
    dec c
    jr nz,.a8
    djnz .ac
.anext:
    pop bc
    inc d
    djnz .arow
    ld hl,0                 ; (tint forgotten)
    ld (zcp_tint),hl
    pop af                  ; the display as it was
    ld b,a
    ld c,1
    call rt_wrvdp
    ld a,(zcp_home)
    ld (rv_bank),a
    ld (0x77FF),a
    ei
    ret
.skip:                      ; HL past the dark columns' bytes (dark N)
    ld a,(zcp_dark)
    add a,l
    ld l,a
    ret nc
    inc h
    ret
.tint:                      ; A = an attribute: its ink and paper through zcp_tint's 8
    push hl
    push bc
    ld c,a
    ld hl,(zcp_tint)
    ld a,h
    or l
    ld a,c
    jr z,.tn
    and 7
    call .map
    ld b,a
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
.tn:
    pop bc
    pop hl
    ret
.map:
    push hl
    ld hl,(zcp_tint)
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld a,(hl)
    pop hl
    ret

;@@ zc_pic_tint
;@deps zc_pic
; HL = a table of 8 colours (the Spectrum's): the next picture's
; attributes mapped through it (screen … picture … tint T)
zc_pic_tint:
    ld (zcp_tint),hl
    ret

;@@ zc_amap_at
;@deps zc_vars
; D = row, E = column: HL = its attribute in zx_amap (the screen's on the
; MSX: zx_ula_attr), DE kept
zc_amap_at:
    ld l,d
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld a,l
    or e
    ld l,a
    push de
    ld de,zx_amap
    add hl,de
    pop de
    ret

;@@ zc_attrs_show
;@deps zc_vars zc_tms zc_amap_at zc_flash
; D = row, E = column, B = rows, C = columns (1 on): their attributes in
; zx_amap shown (a game's assembly wrote them there: the Spectrum's
; writes to its screen); the interrupts as they were
zc_attrs_show:
    ld a,i                  ; (P/V: the interrupts were on; read again if off: an
    jp pe,.iff3             ; interrupt taken during it clears P/V on an NMOS Z80,
    ld a,i                  ; the MSX's, and the second read is true)
.iff3:
    push af
    di
.r: push bc
    push de
    call zc_amap_at
    ld a,e                  ; 0x2000 + D * 256 + E * 8
    add a,a
    add a,a
    add a,a
    out (VDP_CTRL),a
    ld a,d
    or 0x60
    out (VDP_CTRL),a
.c: push hl
    ld a,(hl)
    bit 7,a                 ; (FLASH: the cell flashed, zc_flash; E its column)
    jr z,.nf
    push af
    call zc_flash_add
    pop af
.nf:
    ld hl,zc_tms
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld a,(hl)
    pop hl
    inc hl
    ld b,8
.b: out (VDP_DATA),a
    nop
    djnz .b
    inc e                   ; (the next cell's column: E the row's again after)
    dec c
    jr nz,.c
    pop de
    pop bc
    inc d
    djnz .r
    pop af
    ret po
    ei
    ret

;@@ zc_or8
;@ram zc_or8_buf 8
; HL = 8 bytes, D = row, E = column: ORed into the cell's patterns (read
; from the VRAM, written back: the Spectrum's "or (hl)" down a cell); the
; interrupts as they were. Clobbers BC, DE, HL
zc_or8:
    ld a,i                  ; (P/V: the interrupts were on; read again if off: an
    jp pe,.iff4             ; interrupt taken during it clears P/V on an NMOS Z80,
    ld a,i                  ; the MSX's, and the second read is true)
.iff4:
    push af
    di
    ld a,e                  ; BC: the cell's patterns, D * 256 + E * 8
    add a,a
    add a,a
    add a,a
    ld c,a
    ld b,d
    ld de,zc_or8_buf
    out (VDP_CTRL),a        ; (to read)
    ld a,b
    out (VDP_CTRL),a
    push bc
    ld b,8
    nop
.i: in a,(VDP_DATA)         ; (56 T a byte: the TMS9918's 29 kept)
    or (hl)
    ld (de),a
    inc hl
    inc de
    djnz .i
    pop bc
    ld a,c                  ; (to write)
    out (VDP_CTRL),a
    ld a,b
    or 0x40
    out (VDP_CTRL),a
    ld hl,zc_or8_buf
    ld bc,0x0800 | VDP_DATA
.o: outi
    jp nz,.o
    pop af
    ret po
    ei
    ret

;@@ zt_map
;@deps zt_bank_vars
; A = a bank, mapped in page 2 (the 128K's trampolines' routine, for a
; game's assembly: Knossos's messages map their tables' bank 1 with it; on
; the MSX data N's tables are in the home, whose bank 1 is page 2's)
zt_map:
    ld (rv_bank),a
    ld (0x77FF),a
    ret

;@@ zc_backdrop
;@deps zf_vars zf_tvars zf_clean zf_show rt_vram_rd
; backdrop tiles with the cells (game … cells and large sprites: Knossos's
; duel): the screen already a bitmap, its patterns copied into the large
; sprites' backdrop (zf_bg: 6144 bytes read, 29 T each), the text from now
; on drawn there (zc_draw); again: the copy shown whole, no figure on it
; (figmsx.asm's zf_tiles, the screen of tiles its own)
zc_backdrop:
    ld a,(zf_on)
    or a
    jr nz,.again
    inc a
    ld (zf_on),a
    ld hl,0
    ld de,zf_bg
.p:
    di
    call rt_vram_rd
    ld b,0
.r:
    in a,(VDP_DATA)         ; (37 T a byte)
    ld (de),a
    inc de
    djnz .r
    ei
    inc h
    ld a,h
    cp 24
    jr c,.p
.again:
    call zf_clean
    jp zf_show


;@@ zt_color
;@deps zc_color
; A = ink, B = paper (colours of the game): the Spectrum's routine's name,
; for a game's assembly (Knossos's): zc_color's
zt_color:
    jp zc_color

;@@ zc_fig_get
;@deps zf_vars zt_bank_vars
; A = a large sprite's frame (figmsx.asm's: zf_frames, 8 bytes each): its
; columns copied out of its bank into zi_buf (the isometric world's
; buffer, free off its screen: Knossos's chamber card draws the
; Minotaur's shade from it, as the Spectrum's shade_copy): db its columns,
; its first line; then each column: db its first line with ink, how many;
; those bytes. HL = zi_buf. Maps the frame's bank in page 2 (gen.ml keeps
; this in page 1), the one there before put back
zc_fig_get:
    ld l,a                  ; its entry: zf_frames + 8 A
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zf_frames
    add hl,de
    ld a,(rv_bank)
    push af
    ld a,(hl)               ; its bank
    inc hl
    ld e,(hl)               ; its header
    inc hl
    ld d,(hl)
    inc hl
    ld b,(hl)               ; its columns
    inc hl
    inc hl
    inc hl
    ld c,(hl)               ; its first line
    ld (rv_bank),a
    ld (0x77FF),a
    ex de,hl                ; HL: the header (a column's db first, count; dw its bytes)
    ld de,zi_buf
    ld a,b
    ld (de),a
    inc de
    ld a,c
    ld (de),a
    inc de
.c: ld a,(hl)               ; its first line with ink
    ld (de),a
    inc hl
    inc de
    ld a,(hl)               ; how many
    ld (de),a
    inc hl
    inc de
    ld c,(hl)               ; its bytes
    inc hl
    push hl
    ld h,(hl)
    ld l,c
    ld c,a
    or a
    jr z,.n
    push bc
    ld b,0
    ldir
    pop bc
.n: pop hl
    inc hl
    djnz .c
    pop af
    ld (rv_bank),a
    ld (0x77FF),a
    ld hl,zi_buf
    ret

;@@ zc_orbyte
; A = a byte, D = a pixel line (0-191), E = a byte column (0-31): ORed
; into screen 2's bitmap there (read, then written: the cells' screen);
; the interrupts as they were. BC, DE, HL kept
zc_orbyte:
    push bc
    push hl
    ld c,a
    ld a,d                  ; D / 8 * 256 + E * 8 + D % 8
    and 7
    ld l,a
    ld a,e
    add a,a
    add a,a
    add a,a
    or l
    ld l,a
    ld a,d
    rrca
    rrca
    rrca
    and 31
    ld h,a
    ld a,i                  ; (read again if off: an NMOS Z80's, msxcell's others)
    jp pe,.on
    ld a,i
.on:
    push af
    di
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    out (VDP_CTRL),a
    ex (sp),hl              ; (the read's 29 T)
    ex (sp),hl
    in a,(VDP_DATA)
    or c
    ld c,a
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    or 0x40
    out (VDP_CTRL),a
    ld a,c
    out (VDP_DATA),a
    pop af
    pop hl
    pop bc
    ret po
    ei
    ret

;@@ zc_lines
;@deps zc_vars zc_puts
; lines of text from a table, HL: each its column, its row, its words and a
; 0; a 255 after the last (Knossos's txt_lines, the cells'). In page 1
; (gen.ml) and called straight from a bank, no trampoline: the table in
; its caller's bank read there. DI meanwhile, EI after
zc_lines:
    di
.l: ld a,(hl)
    inc hl
    ld (rv_txtx),a
    ld a,(hl)
    inc hl
    ld (rv_txty),a
    call zc_puts
    inc hl
    ld a,(hl)
    inc a
    jr nz,.l
    ei
    ret

;@@ zc_flash
;@deps zc_vars zc_tms zc_amap_at
;@ram zcf_n 1
;@ram zcf_cells 8
;@ram zcf_t 1 1
;@ram zcf_sw 1
; the Spectrum's FLASH (an attribute's bit 7: ink and paper swapped every
; 16 frames of its 50, 0.32 s; the MSX has none): the cells written with
; it (zc_attrs_show, zx_ula_attr: up to 4) swapped as often, called each
; frame by wait frame (gen.ml, the cells'), a cell dropped once its
; attribute in zx_amap has it no more; cls forgets them. Knossos's: the
; sword's glint among the bones
zc_flash:
    ld a,(zcf_n)
    or a
    ret z
    ld hl,zcf_t
    dec (hl)
    ret nz
    ld a,(0x002B)           ; the BIOS: bit 7, a machine at 50 Hz (16 frames, else 19)
    rlca
    ld a,19
    jr nc,.t
    ld a,16
.t: ld (hl),a
    ld a,(zcf_sw)
    xor 1
    ld (zcf_sw),a
    ld a,(zcf_n)
    ld b,a
    ld hl,zcf_cells
.c: push bc
    ld d,(hl)               ; its row, its column
    inc hl
    ld e,(hl)
    inc hl
    push hl
    call zc_amap_at
    ld a,(hl)
    bit 7,a
    jr z,.next              ; (FLASH no more: left as it is, dropped by the next cls)
    ld c,a
    ld a,(zcf_sw)
    or a
    ld a,c
    jr z,.col
    and 7                   ; ink and paper swapped
    rlca
    rlca
    rlca
    ld b,a
    ld a,c
    rrca
    rrca
    rrca
    and 7
    or b
    ld b,a
    ld a,c
    and 0xC0
    or b
.col:
    ld hl,zc_tms
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld c,(hl)
    ld a,e                  ; 0x2000 + D * 256 + E * 8
    add a,a
    add a,a
    add a,a
    di
    out (VDP_CTRL),a
    ld a,d
    or 0x60
    out (VDP_CTRL),a
    ld a,c
    ld b,8
.o: out (VDP_DATA),a
    nop
    djnz .o
    ei
.next:
    pop hl
    pop bc
    djnz .c
    ret

; D = a row, E = a column: flashed from now on (a cell already there, or
; 4 already: as it is). BC, DE, HL kept
zc_flash_add:
    push bc
    push hl
    ld hl,zcf_cells
    ld a,(zcf_n)
    or a
    jr z,.add
    ld b,a
.f: ld a,(hl)
    inc hl
    cp d
    ld a,(hl)
    inc hl
    jr nz,.nf
    cp e
    jr z,.done
.nf:
    djnz .f
    ld a,(zcf_n)
    cp 4
    jr nc,.done
.add:
    ld (hl),d
    inc hl
    ld (hl),e
    ld hl,zcf_n
    inc (hl)
.done:
    pop hl
    pop bc
    ret


;@@ zc_pix_flush
;@deps zc_pix_at
; (zc_pix_at's: its label in that routine)

;@@ zc_pix_at
;@ram zcx_buf 3
;@ram zcx_at 2
;@ram zcx_on 1
; D = a pixel line, E = a byte column: HL = 2 bytes in RAM, the bitmap's
; there and the next column's (the next by inc l, as the Spectrum's
; screen), read from the VRAM and written back at the next zc_pix_at or
; zc_pix_flush (a game's assembly drawing in the Spectrum's bitmap:
; Knossos's map, its thread and its marks). BC, DE kept; the interrupts as
; they were
zc_pix_at:
    call zc_pix_flush
    push bc
    ld a,d                  ; the VRAM: D / 8 * 256 + E * 8 + D % 8
    and 7
    ld l,a
    ld a,e
    add a,a
    add a,a
    add a,a
    or l
    ld l,a
    ld a,d
    rrca
    rrca
    rrca
    and 31
    ld h,a
    ld (zcx_at),hl
    ld a,1
    ld (zcx_on),a
    call .ptr               ; BC: the buffer
    call .rd
    ld (bc),a
    inc bc
    ld a,e
    cp 31
    ld a,0
    jr nc,.one
    push hl
    ld a,l
    add a,8
    ld l,a
    call .rd
    pop hl
.one:
    ld (bc),a
    call .ptr
    ld h,b
    ld l,c
    pop bc
    ret
.rd:                        ; A = the VRAM's byte at HL; BC, DE, HL kept
    push bc
    ld a,i                  ; (read again if off: an NMOS Z80's)
    jp pe,.on
    ld a,i
.on:
    push af
    di
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    out (VDP_CTRL),a
    ex (sp),hl              ; (the read's 29 T)
    ex (sp),hl
    in a,(VDP_DATA)
    ld c,a
    pop af
    ld a,c
    pop bc
    ret po
    ei
    ret
.ptr:                       ; BC: zcx_buf, or a byte on (inc l kept within its page)
    ld bc,zcx_buf
    ld a,c
    inc a
    ret nz
    inc bc
    ret

; the bytes zc_pix_at gave written back (if any). BC, DE, HL kept
zc_pix_flush:
    ld a,(zcx_on)
    or a
    ret z
    xor a
    ld (zcx_on),a
    push hl
    push bc
    call zc_pix_at.ptr
    ld hl,(zcx_at)
    call .wr
    ld a,l                  ; (the next column: 8 on; not past the 32nd)
    and 0xF8
    cp 0xF8
    jr z,.end
    ld a,l
    add a,8
    ld l,a
    inc bc
    call .wr
.end:
    pop bc
    pop hl
    ret
.wr:                        ; (BC) to the VRAM at HL
    ld a,i
    jp pe,.on
    ld a,i
.on:
    push af
    di
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    or 0x40
    out (VDP_CTRL),a
    ld a,(bc)
    out (VDP_DATA),a
    pop af
    ret po
    ei
    ret
