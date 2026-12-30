;@@ rt_txt_home
;@ram rv_txtpos 2
; text cursor = start of the name table
rt_txt_home:
    ld hl,(NAMBAS)
    ld (rv_txtpos),hl
    ret

;@@ rt_txt_at
;@ram rv_txtpos 2
; text cursor = NAMBAS + y*W + x, E=x C=y; W=40 in screen 0, else 32
rt_txt_at:
    ld a,(SCRMOD)
    ld l,c
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl           ; y*8
    or a
    jr nz,.w32
    ld b,h
    ld c,l
    add hl,hl
    add hl,hl           ; y*32
    add hl,bc           ; y*40
    jr .x
.w32:
    add hl,hl
    add hl,hl           ; y*32
.x: ld d,0
    add hl,de
    ld de,(NAMBAS)
    add hl,de
    ld (rv_txtpos),hl
    ret

;@@ rt_txt_putc
;@deps rt_vram_wr
;@ram rv_txtpos 2
; write char A at the cursor, advance
;@if FIGTEXT
;@deps zf_tvars zf_putc
;@endif
rt_txt_putc:
    ld c,a
;@if FIGTEXT
    ld a,(zf_on)            ; (over the large sprites' backdrop tiles: figmsx.asm)
    or a
    ld a,c
    jp nz,zf_putc
;@endif
    ld hl,(rv_txtpos)
    call rt_vram_wr
    inc hl
    ld (rv_txtpos),hl
    ld a,c
    out (VDP_DATA),a
    ret

;@@ rt_txt_puts
;@deps rt_vram_wr
;@ram rv_txtpos 2
; write zero-terminated string HL at the cursor, advance
;@if FIGTEXT
;@deps zf_tvars zf_putc
;@endif
rt_txt_puts:
;@if FIGTEXT
    ld a,(zf_on)
    or a
    jr z,.names
.z:
    ld a,(hl)
    or a
    ret z
    call zf_putc
    inc hl
    jr .z
.names:
;@endif
    ex de,hl
    ld hl,(rv_txtpos)
    call rt_vram_wr
    ex de,hl
.l: ld a,(hl)
    or a
    jr z,.e
    out (VDP_DATA),a
    inc hl
    inc de
    jr .l
.e: ld (rv_txtpos),de
    ret

;@@ rt_txt_write
;@deps rt_vram_wr
;@ram rv_txtpos 2
; write B (>=1) bytes from HL at the cursor, advance
;@if FIGTEXT
;@deps zf_tvars zf_putc
;@endif
rt_txt_write:
;@if FIGTEXT
    ld a,(zf_on)
    or a
    jr z,.names
.z:
    ld a,(hl)
    call zf_putc
    inc hl
    djnz .z
    ret
.names:
;@endif
    push hl
    ld hl,(rv_txtpos)
    call rt_vram_wr
    ld e,b
    ld d,0
    add hl,de
    ld (rv_txtpos),hl
    pop hl
.l: ld a,(hl)
    out (VDP_DATA),a
    inc hl
    djnz .l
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

;@@ rt_txt_hex8
;@deps rt_txt_putc
; print A as 2 hex digits
rt_txt_hex8:
    push af
    rrca
    rrca
    rrca
    rrca
    call .nib
    pop af
.nib:
    and 0x0F
    add a,0x90
    daa
    adc a,0x40
    daa
    jp rt_txt_putc

;@@ rt_txt_hex16
;@deps rt_txt_hex8
; print HL as 4 hex digits
rt_txt_hex16:
    push hl
    ld a,h
    call rt_txt_hex8
    pop hl
    ld a,l
    jp rt_txt_hex8

;@@ rt_txt_clear
;@deps rt_vfill rt_txt_home
; fill the name table with spaces, cursor home
;@if FIGTEXT
;@deps zf_tvars zf_black
;@endif
rt_txt_clear:
;@if FIGTEXT
    ld a,(zf_on)
    or a
    jp nz,zf_black
;@endif
    ld a,(SCRMOD)
    or a
    ld bc,960
    jr z,.f
    ld bc,768
.f: ld hl,(NAMBAS)
    ld e,' '
    call rt_vfill
    jp rt_txt_home

;@@ rt_txt_fill
;@deps rt_vram_wr
;@ram rv_txtpos 2
; fill a w x h rectangle of the name table with char A, from the cursor
; (rt_txt_at): B = h, D = w. Row stride 40 in screen 0, else 32. 32 T per byte.
rt_txt_fill:
    ld e,a
    ld a,b
    or a
    ret z
    ld a,d
    or a
    ret z
    ld hl,(rv_txtpos)
.row:
    push bc
    call rt_vram_wr
    ld b,d
.c: ld a,e
    nop
    out (VDP_DATA),a
    djnz .c
    ld a,(SCRMOD)
    ld bc,32
    or a
    jr nz,.s
    ld c,40
.s: add hl,bc
    pop bc
    djnz .row
    ret

;@@ rt_txt_colorb
;@deps rt_txt_color rt_vfill
; text colour A = fg << 4 | bg in screen 2 (or 4) bank B (0..2) only: the colour
; rows of characters 32..127 of that third (text.color(fg, bg, bank)); other
; modes have no thirds: rt_txt_color
rt_txt_colorb:
    ld e,a
    ld a,(SCRMOD)
;@if MSX2
    cp 4                    ; screen 4: the screen 2 tables (msxdsl-u94)
    jr z,.g
;@endif
    cp 2
    ld a,e
    jp nz,rt_txt_color
.g: ld hl,(GRPCOL)
    ld a,b
    add a,a
    add a,a
    add a,a
    add a,h
    ld h,a                  ; + bank * 0x800
    ld bc,32 * 8
    add hl,bc
    ld bc,96 * 8
    jp rt_vfill

;@@ rt_txt_color
;@deps rt_vfill rt_wrvdp
; text colour A = fg << 4 | bg. Screen 2 (and 4): the colour rows of
; characters 32..127 in the three banks; screen 1: colour entries 4..15
; (chars 32..127); screen 0: register 7 (text and backdrop).
rt_txt_color:
    ld e,a
    ld a,(SCRMOD)
;@if MSX2
    cp 4                    ; screen 4: the screen 2 tables (msxdsl-u94)
    jr z,.g2
;@endif
    cp 2
    jr z,.g2
    cp 1
    jr z,.g1
    ld b,e
    ld c,7
    jp rt_wrvdp
.g1:
    ld hl,(T32COL)
    ld bc,4
    add hl,bc
    ld bc,12
    jp rt_vfill
.g2:
    ld hl,(GRPCOL)
    ld bc,32 * 8
    add hl,bc
    ld d,3
.b: push hl
    push de
    ld bc,96 * 8
    call rt_vfill
    pop de
    pop hl
    ld bc,0x800
    add hl,bc
    dec d
    jr nz,.b
    ret
;@if MSX2

; ---- text in screen 5 (msxdsl-dun): 8x8 glyphs of the BIOS font (CGTABL,
; read in the main ROM, page 0) drawn by the CPU into the draw page
; (rv_draw_page), 4 bytes a glyph line, the colours from a 16-entry table
; (a nibble of the font -> the 2 bytes of its 4 pixels) built by
; text.color. Linked only when the program uses screen 5; every entry
; point checks SCRMOD and jumps to the name-table routine in other modes.
; The cursor rv_txtpos is (pixel x, pixel line) in screen 5. Interrupts
; are off for one glyph (~2.2 kT) and on between glyphs when rv_t5ei != 0
; (the main world outside sys.atomic, the handler not using text.*).

;@@ rt_t5_vars
;@ram rv_t5tab 63
;@ram rv_t5set 1
;@ram rv_t5ei 1
; rv_t5tab: the colour table at T5TAB (32 bytes, 32-aligned inside the 63);
; rv_t5set: 1 once the table is built; rv_t5ei: enable interrupts between
; glyphs
T5TAB equ (rv_t5tab + 31) & 0xFFE0
rt_t5_vars:

;@@ rt_t5_at
;@deps rt_txt_at rt_t5_vars
; text.at: E = x, C = y (8-pixel cells) -> cursor (x * 8, y * 8)
rt_t5_at:
    ld a,(SCRMOD)
    cp 5
    jp nz,rt_txt_at
    ld a,e
    add a,a
    add a,a
    add a,a
    ld l,a
    ld a,c
    add a,a
    add a,a
    add a,a
    ld h,a
    ld (rv_txtpos),hl
    ret

;@@ rt_t5_color
;@deps rt_txt_color rt_t5_tab
; text.color: A = fg << 4 | bg; screen 5: the glyph colour table
rt_t5_color:
    ld e,a
    ld a,(SCRMOD)
    cp 5
    ld a,e
    jp nz,rt_txt_color
    jp rt_t5_tab

;@@ rt_t5_tab
;@deps rt_t5_vars
; the colour table for A = fg << 4 | bg: entry n (2 bytes at T5TAB + 2n)
; = the 4 pixels of nibble n (bit 3 the leftmost) in fg/bg. ~2 kT.
; Clobbers A, BC, DE, HL.
rt_t5_tab:
    ld c,a
    and 0x0F
    ld b,a                  ; bg
    ld a,c
    rrca
    rrca
    rrca
    rrca
    and 0x0F
    ld c,a                  ; fg
    ld a,1
    ld (rv_t5set),a
    ld hl,T5TAB
    ld e,0
.n: ld a,e
    rrca
    rrca
    call .pair              ; bits 3, 2
    ld a,e
    call .pair              ; bits 1, 0
    inc e
    bit 4,e
    jr z,.n
    ret
.pair:                      ; A bits 1, 0 -> (hl)++
    ld d,b
    rra
    jr nc,.p0
    ld d,c                  ; the right pixel
.p0:rra
    ld a,b
    jr nc,.p1
    ld a,c                  ; the left pixel
.p1:add a,a
    add a,a
    add a,a
    add a,a
    or d
    ld (hl),a
    inc hl
    ret

;@@ rt_t5_font
;@ram rv_t5fp 2
;@ram rv_t5ff 2
; a custom font for text in screen 5 (vdp.load_font(font), rt_load_fontc):
; rv_t5fp = its glyphs - first * 8, rv_t5ff = first, rv_t5ff + 1 = count
; (0 until the font is loaded: the BIOS font)
rt_t5_font:

;@@ rt_t5_gl
;@deps rt_t5_tab rt_s5_vars rt_t5_vars
;@if FONT
;@deps rt_t5_font
;@endif
; glyph A at the cursor of the draw page, the cursor 8 pixels on (the next
; row after x = 248). Screen 5 only. Interrupts off for the glyph, on after
; it when rv_t5ei != 0. 4 bytes a line at >= 27 T (SPEC §6).
; Clobbers A, BC, DE, HL, BC', HL'.
rt_t5_gl:
;@if SC678
;@deps rt_tb_gl
    jp rt_tb_gl             ; screens 6..8 among the modes: one routine for 5..8
;@else
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,(CGTABL)
;@if FONT
    ld bc,(rv_t5ff)         ; C = the custom font's first character, B = count
    sub c
    cp b
    jr nc,.f                ; not in it: the BIOS glyph
    ld de,(rv_t5fp)
.f:
;@endif
    add hl,de
    ex de,hl                ; DE = the glyph (8 bytes, top line first)
    ld a,(rv_t5set)
    or a
    jr nz,.c
    push de                 ; first glyph without text.color: FORCLR/BAKCLR
    ld a,(FORCLR)
    add a,a
    add a,a
    add a,a
    add a,a
    ld b,a
    ld a,(BAKCLR)
    and 0x0F
    or b
    call rt_t5_tab
    pop de
.c: ld hl,(rv_txtpos)       ; L = x, H = line
    di
    ld a,(rv_draw_page)
    add a,a
    bit 7,h
    jr z,.p
    inc a                   ; lines 128..255: A14
.p: out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a        ; R#14 = A16..A14
    ld a,h
    rrca                    ; bit 7 = line bit 0, bits 6..0 = line bits 7..1
    ld b,a
    and 0x80
    ld c,a
    ld a,l
    rrca
    and 0x7F                ; x / 2
    or c
    ld c,a                  ; A7..A0
    ld a,b
    and 0x3F
    or 0x40
    ld b,a                  ; A13..A8 | write
    push bc
    exx
    pop hl                  ; HL' = the address of the glyph's first line
    ld bc,0x0800 + VDP_CTRL ; B' = 8 lines, C' = the control port
    exx
    ld c,VDP_DATA
    ld h,T5TAB >> 8
.ln:exx
    out (c),l
    out (c),h               ; the line's address
    ld a,l
    xor 0x80
    ld l,a
    jp m,.s
    inc h                   ; the next line
.s: exx
    ld a,(de)
    rrca
    rrca
    rrca
    and 0x1E
    or T5TAB & 0xFF
    ld l,a
    ld a,(hl)
    out (c),a
    inc l
    ld a,(hl)
    out (c),a
    ld a,(de)
    inc de
    add a,a
    and 0x1E
    or T5TAB & 0xFF
    ld l,a
    ld a,(hl)
    out (c),a
    inc l
    ld a,(hl)
    out (c),a
    exx
    dec b
    exx
    jr nz,.ln
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld a,(rv_t5ei)
    or a
    jr z,.k
    ei
.k: ld hl,(rv_txtpos)
    ld a,l
    add a,8
    ld l,a
    jr nc,.x
    ld a,h
    add a,8
    ld h,a
.x: ld (rv_txtpos),hl
    ret
;@endif

;@@ rt_t5_putc
;@deps rt_txt_putc rt_t5_gl
; text.char: A at the cursor (screen 5: a glyph)
rt_t5_putc:
    ld c,a
    ld a,(SCRMOD)
    cp 5
    ld a,c
;@if SC678
    jp c,rt_txt_putc
;@else
    jp nz,rt_txt_putc
;@endif
    jp rt_t5_gl

;@@ rt_t5_puts
;@deps rt_txt_puts rt_t5_gl
; text.put: the zero-terminated string HL
rt_t5_puts:
    ld a,(SCRMOD)
    cp 5
;@if SC678
    jp c,rt_txt_puts
;@else
    jp nz,rt_txt_puts
;@endif
.l: ld a,(hl)
    or a
    ret z
    inc hl
    push hl
    call rt_t5_gl
    pop hl
    jr .l

;@@ rt_t5_write
;@deps rt_txt_write rt_t5_gl
; B (>= 1) bytes from HL
rt_t5_write:
    ld a,(SCRMOD)
    cp 5
;@if SC678
    jp c,rt_txt_write
;@else
    jp nz,rt_txt_write
;@endif
.l: ld a,(hl)
    inc hl
    push hl
    push bc
    call rt_t5_gl
    pop bc
    pop hl
    djnz .l
    ret

;@@ rt_t5_num
;@deps rt_utoa rt_t5_write
;@ram rv_numbuf 5
; rt_txt_num through rt_t5_write: HL (unsigned) in decimal, C = width
rt_t5_num:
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
    jp rt_t5_write
.w: ld a,5
    sub c
    ld e,a
    ld d,0
    add hl,de
    ld b,c
    jp rt_t5_write

;@@ rt_t5_hex8
;@deps rt_t5_putc
; A as 2 hex digits
rt_t5_hex8:
    push af
    rrca
    rrca
    rrca
    rrca
    call .nib
    pop af
.nib:
    and 0x0F
    add a,0x90
    daa
    adc a,0x40
    daa
    jp rt_t5_putc

;@@ rt_t5_hex16
;@deps rt_t5_hex8
; HL as 4 hex digits
rt_t5_hex16:
    push hl
    ld a,h
    call rt_t5_hex8
    pop hl
    ld a,l
    jp rt_t5_hex8

;@@ rt_t5_clear
;@deps rt_txt_clear rt_vcmd_go rt_s5_vars rt_t5_vars
; text.clear: screen 5: the 212 lines of the draw page in the background
; colour (HMMV, issued with interrupts off: called inside the DI wrapper or
; the handler, it leaves them off), cursor (0, 0)
rt_t5_clear:
    ld a,(SCRMOD)
    cp 5
    jp nz,rt_txt_clear
    ld a,(rv_t5set)
    or a
    ld a,(BAKCLR)
    jr z,.b
    ld a,(T5TAB)            ; nibble 0: two background pixels
.b: and 0x0F
    ld b,a
    add a,a
    add a,a
    add a,a
    add a,a
    or b
    ld b,a
    ld a,36                 ; interrupts off: the DI wrapper (or the handler)
    push bc
    call rt_vcmd_go
    pop bc
    xor a
    out (0x9B),a            ; DX
    out (0x9B),a
    out (0x9B),a            ; DY
    ld a,(rv_draw_page)
    out (0x9B),a
    xor a
    out (0x9B),a            ; NX = 256
    inc a
    out (0x9B),a
    ld a,212
    out (0x9B),a            ; NY
    xor a
    out (0x9B),a
    ld a,b
    out (0x9B),a            ; CLR
    xor a
    out (0x9B),a            ; ARG
    ld a,0xC0
    out (0x9B),a            ; HMMV
    ld hl,0
    ld (rv_txtpos),hl
    ret

;@@ rt_tb_vars
; ---- text in screens 5..8 when 6, 7 or 8 is among the program's modes
; (SPEC §6 "Screens 6, 7 and 8", `;@if SC678`): the same 8x8 glyphs in 8x8
; cells, 2 bytes a glyph row in screen 6, 4 in 5 and 7, 8 in 8; 64 columns
; in screens 6 and 7. The cursor rv_txtpos: L = the column * 8 (5, 8) or *
; 4 (6, 7), H = the page line; the byte in the line is L / 2 (5, 6) or L
; (7, 8). Colours: rv_tbc (bg, fg: palette entries in 5..7, GRB bytes in
; 8); the glyph table at T5TAB is built for SCRMOD (rv_tbmode): 5 and 7 the
; nibble -> 2 bytes table of rt_t5_tab, 6 a nibble -> 1 byte table, 8 none.
;@ram rv_tbc 2
;@ram rv_tbset 1
;@ram rv_tbmode 1
; rv_tbc: the background (low) and foreground (high) colour of text.color;
; rv_tbset: 1 once text.color was called (else FORCLR/BAKCLR); rv_tbmode:
; the SCRMOD the glyph table was built for (0: none)
;@if TBX
;@ram rv_tbpg 1 0x80
;@ram rv_tbtr 1
;@ram rv_tbr14 1
; the v0.7 text (a program using text.color(fg, None), text.at(page=) or
; text.at_px, SPEC §6 "Bitmap modes"): rv_tbpg the cursor's page (bit 7:
; the draw page when the glyph is drawn), rv_tbtr 1 after text.color(fg,
; None) (the glyphs' foreground pixels only), rv_tbr14 the glyph's R#14 (a
; glyph of text.at_px can cross a 16 KB boundary)
;@endif
rt_tb_vars:

;@@ rt_tb_color
;@deps rt_txt_color rt_tb_build rt_tb_vars
; text.color: D = fg, E = bg. Screens 0..4: rt_txt_color (A = fg << 4 |
; bg); 5..8: the colours kept and the glyph table built for SCRMOD.
rt_tb_color:
;@if TBX
    xor a
    ld (rv_tbtr),a          ; a background: opaque glyphs
;@endif
    ld a,(SCRMOD)
    cp 5
    jr nc,.b
    ld a,d
    add a,a
    add a,a
    add a,a
    add a,a
    ld d,a
    ld a,e
    and 0x0F
    or d
    jp rt_txt_color
.b: ld (rv_tbc),de
    ld a,1
    ld (rv_tbset),a
    jp rt_tb_build

;@if TBX
;@@ rt_tb_colort
;@deps rt_tb_color rt_tb_build rt_tb_vars
; text.color(fg, None): D = fg. Screens 5..8: the glyphs draw their
; foreground pixels only (rv_tbtr = 1; rt_tb_build makes the masks); screens
; 0..4: text.color(fg, 0) (colour 0 shows the backdrop there).
rt_tb_colort:
    ld e,0
    ld a,(SCRMOD)
    cp 5
    jp c,rt_tb_color
    ld (rv_tbc),de
    ld a,1
    ld (rv_tbset),a
    ld (rv_tbtr),a
    jp rt_tb_build
;@endif

;@@ rt_tb_build
;@deps rt_t5_tab rt_t5_vars rt_tb_vars
; the glyph table for SCRMOD from rv_tbc (FORCLR/BAKCLR before the first
; text.color): screens 5, 7: rt_t5_tab; 6: T5TAB + n = the 4 pixels of
; nibble n (bit 3 the leftmost, 2 bits each); 8: none. ~2 kT.
; Clobbers A, BC, DE, HL.
rt_tb_build:
    ld a,(SCRMOD)
    ld (rv_tbmode),a
    ld b,a
    ld a,(rv_tbset)
    or a
    jr nz,.s
    ld a,(FORCLR)
    ld d,a
    ld a,(BAKCLR)
    ld e,a
    ld (rv_tbc),de
.s: ld de,(rv_tbc)          ; D = fg, E = bg
    ld a,b
    cp 8
    ret z                   ; screen 8: the glyph routine reads rv_tbc
;@if TBX
    ld a,(rv_tbtr)
    or a
    jr z,.o
    ld de,0x0F00            ; transparent: the masks (fg all ones, bg 0)
.o: ld a,b
;@endif
    cp 6
    jr z,.t6
    ld a,d                  ; 5, 7: 4 bits a pixel
    add a,a
    add a,a
    add a,a
    add a,a
    ld d,a
    ld a,e
    and 0x0F
    or d
    jp rt_t5_tab
.t6:ld a,d
    and 3
    ld d,a
    ld a,e
    and 3
    ld e,a
    ld hl,T5TAB
.n: ld a,l
    rlca
    rlca
    rlca
    rlca
    ld c,a                  ; nibble n in bits 7..4
    xor a
    ld b,4
.p: add a,a
    add a,a
    sla c
    jr nc,.g
    or d
    jr .h
.g: or e
.h: djnz .p
    ld (hl),a
    inc l
    ld a,l
    and 0x0F
    jr nz,.n
    ret

;@@ rt_tb_at
;@deps rt_txt_at rt_tb_vars
; text.at: E = x, C = y (8x8 cells) -> the cursor (x * 8, or x * 4 in the
; 64-column screens 6 and 7; y * 8)
rt_tb_at:
;@if TBX
    ld a,0x80               ; the draw page
; text.at(x, y, page=p): A = p
rt_tb_atp:
    ld (rv_tbpg),a
;@endif
    ld a,(SCRMOD)
    cp 5
    jp c,rt_txt_at
    sub 6
    cp 2                    ; CF: screen 6 or 7
    ld a,e
    jr c,.f
    add a,a
.f: add a,a
    add a,a
    ld l,a
    ld a,c
    add a,a
    add a,a
    add a,a
    ld h,a
    ld (rv_txtpos),hl
    ret

;@if TBX
;@@ rt_tb_atpx
;@deps rt_txt_at rt_tb_vars
; text.at_px(x, y, page=None): HL = x (pixels), C = y (a line of the page),
; A = the page (bit 7: the draw page). The cursor's unit: x rounded down to
; a byte (2 pixels in screens 5 and 7, 4 in 6), halved in 6 and 7; screens
; 0..4: text.at(x / 8, y / 8).
rt_tb_atpx:
    ld (rv_tbpg),a
    ld a,(SCRMOD)
    cp 5
    jr nc,.b
    srl h
    rr l
    srl h
    rr l
    srl h
    rr l
    ld e,l
    srl c
    srl c
    srl c
    jp rt_txt_at
.b: ld b,a                  ; SCRMOD (5..8)
    bit 3,b
    ld a,l
    jr nz,.s                ; 8: x
    ld a,b
    cp 5
    ld a,l
    jr z,.e                 ; 5: x & 0xFE
    srl h
    rra                     ; 6, 7: x / 2 (bit 8 of x from H)
    bit 0,b
    jr nz,.s                ; 7: x / 2
.e: and 0xFE                ; 6: (x / 2) & 0xFE
.s: ld l,a
    ld h,c
    ld (rv_txtpos),hl
    ret
;@endif

;@@ rt_tb_gl
;@deps rt_tb_build rt_s5_vars rt_t5_vars rt_tb_vars
;@if FONT
;@deps rt_t5_font
;@endif
;@if TBX
;@deps rt_vcol
;@endif
; glyph A at the cursor of the draw page (screens 5..8), the cursor one cell
; on (the next row after the last column). Interrupts off for the glyph, on
; after it when rv_t5ei != 0. Writes >= 27 T apart. Clobbers A, BC, DE, HL,
; BC', DE', HL'.
rt_tb_gl:
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,(CGTABL)
;@if FONT
    ld bc,(rv_t5ff)         ; C = the custom font's first character, B = count
    sub c
    cp b
    jr nc,.f                ; not in it: the BIOS glyph
    ld de,(rv_t5fp)
.f:
;@endif
    add hl,de
    ex de,hl                ; DE = the glyph (8 bytes, top line first)
    ld a,(SCRMOD)
    ld hl,rv_tbmode
    cp (hl)
    jr z,.c
    push de                 ; no table for this mode yet
    call rt_tb_build
    pop de
.c: ld hl,(rv_txtpos)       ; L = the column unit, H = the line
    di
    ld a,(SCRMOD)
    cp 7
    jr nc,.w
;@if TBX
    ld a,(rv_tbpg)
    or a
    jp p,.q5                ; the cursor's page
;@endif
    ld a,(rv_draw_page)     ; 5, 6: page * 0x8000 + line * 128 + L / 2
;@if TBX
.q5:
;@endif
    add a,a
    bit 7,h
    jr z,.p
    inc a                   ; lines 128..255: A14
;@if TBX
.p: ld (rv_tbr14),a
    out (VDP_CTRL),a
;@else
.p: out (VDP_CTRL),a
;@endif
    ld a,0x8E
    out (VDP_CTRL),a        ; R#14 = A16..A14
    ld a,h
    rrca                    ; bit 7 = line bit 0, bits 6..0 = line bits 7..1
    ld b,a
    and 0x80
    ld c,a
    ld a,l
    rrca
    and 0x7F
    or c
    ld c,a                  ; A7..A0
    ld a,b
    and 0x3F
    or 0x40
    ld b,a                  ; A13..A8 | write
    ld a,0x80               ; the line step: 128
    jr .go
;@if TBX
.w: ld a,(rv_tbpg)
    or a
    jp p,.q7                ; the cursor's page
    ld a,(rv_draw_page)     ; 7, 8: page * 0x10000 + line * 256 + L
.q7:and 1
;@else
.w: ld a,(rv_draw_page)     ; 7, 8: page * 0x10000 + line * 256 + L
    and 1
;@endif
    add a,a
    add a,a
    ld b,a
    ld a,h
    rlca
    rlca
    and 3
    or b
;@if TBX
    ld (rv_tbr14),a
;@endif
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a        ; R#14 = A16..A14
    ld c,l
    ld a,h
    and 0x3F
    or 0x40
    ld b,a
    xor a                   ; the line step: 256
.go:push bc
    exx
    pop hl                  ; HL' = the address of the glyph's first line
    ld e,a                  ; E' = the line step
    ld bc,0x0800 + VDP_CTRL ; B' = 8 lines, C' = the control port
    exx
    ld c,VDP_DATA
;@if TBX
    ld a,(rv_tbtr)
    or a
    jp nz,.tr               ; text.color(fg, None)
;@endif
    ld a,(SCRMOD)
    cp 6
    jr z,.l2
    cp 8
    jr z,.m8
    ld h,T5TAB >> 8
.l4:call .nl                ; 5, 7: 4 bytes a line
    ld a,(de)
    rrca
    rrca
    rrca
    and 0x1E
    or T5TAB & 0xFF
    ld l,a
    ld a,(hl)
    out (c),a
    inc l
    ld a,(hl)
    out (c),a
    ld a,(de)
    inc de
    add a,a
    and 0x1E
    or T5TAB & 0xFF
    ld l,a
    ld a,(hl)
    out (c),a
    inc l
    ld a,(hl)
    out (c),a
    exx
    dec b
    exx
    jr nz,.l4
    jr .e
.l2:ld h,T5TAB >> 8         ; 6: 2 bytes a line
.l6:call .nl
    ld a,(de)
    rrca
    rrca
    rrca
    rrca
    and 0x0F
    or T5TAB & 0xFF
    ld l,a
    ld a,(hl)
    out (c),a
    ld a,(de)
    inc de
    and 0x0F
    or T5TAB & 0xFF
    ld l,a
    ld a,(hl)
    out (c),a
    exx
    dec b
    exx
    jr nz,.l6
    jr .e
.m8:ld hl,(rv_tbc)          ; 8: 8 bytes a line, L = bg, H = fg
.l8:call .nl
    ld a,(de)
    inc de
    ld b,a
    rept 8
    sla b
    ld a,l
    jr nc,$+3
    ld a,h
    out (c),a
    endr
    exx
    dec b
    exx
    jr nz,.l8
.e: ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld a,(rv_t5ei)
    or a
    jr z,.k
    ei
.k: ld a,(SCRMOD)
    sub 6
    cp 2                    ; CF: screen 6 or 7, 4 units a cell
    ld a,4
    jr c,.u
    add a,a
.u: ld hl,(rv_txtpos)
    add a,l
    ld l,a
    jr nc,.x
    ld a,h
    add a,8
    ld h,a
.x: ld (rv_txtpos),hl
    ret
.nl:exx                     ; the line's address, then the next line's
;@if TBX
    bit 7,h
    call nz,.x14            ; the line is in the next 16 KB
;@endif
    out (c),l
    out (c),h
    ld a,e
    or a
    jr z,.n2
    add a,l
    ld l,a
    jr nc,.n1
.n2:inc h
.n1:exx
    ret
;@if TBX
.x14:ld h,0x40              ; (alternate set, C' = the control port) R#14 + 1
    ld a,(rv_tbr14)
    inc a
    ld (rv_tbr14),a
    out (c),a
    ld a,0x8E
    out (c),a
    ret
; text.color(fg, None): the glyph's foreground pixels only. Screens 5, 6, 7:
; each row with a glyph pixel is read (4 bytes, 2 in screen 6) and written
; back, byte = old ^ ((old ^ FF) & M): M the bits of the glyph's pixels
; (T5TAB of rt_tb_build with fg = all ones, bg = 0), FF (B) the fg in every
; pixel of a byte. Screen 8: a pixel is a byte, written when set (a run of
; set pixels follows the VDP's address). IX = the glyph (saved).
.tr:push ix
    push de
    pop ix
    ld a,(rv_tbc+1)
    call rt_vcol
    ld b,a                  ; FF
    ld h,T5TAB >> 8
    ld a,(SCRMOD)
    cp 6
    jp z,.r2
    cp 8
    jp z,.t8
.r4:ld a,(ix+0)             ; 5, 7: 4 bytes a row
    or a
    jp z,.r4z
    exx                     ; read the row at HL' (R#14 + 1 past 16 KB)
    bit 7,h
    call nz,.x14
    out (c),l
    ld a,h
    and 0x3F
    out (c),a
    exx
    ld a,(ix+0)
    rrca
    rrca
    rrca
    and 0x1E
    or T5TAB & 0xFF
    ld l,a                  ; the masks of bytes 0, 1
    in e,(c)
    ld a,e
    xor b
    and (hl)
    xor e
    ld d,a
    inc l
    in e,(c)
    ld a,e
    xor b
    and (hl)
    xor e
    ld e,a
    push de                 ; bytes 0, 1
    ld a,(ix+0)
    add a,a
    and 0x1E
    or T5TAB & 0xFF
    ld l,a                  ; the masks of bytes 2, 3
    in e,(c)
    ld a,e
    xor b
    and (hl)
    xor e
    ld d,a
    inc l
    in e,(c)
    ld a,e
    xor b
    and (hl)
    xor e
    ld e,a
    exx                     ; write the row, HL' = the next one
    out (c),l
    out (c),h
    ld a,e
    or a
    jr z,.c2
    add a,l
    ld l,a
    jr nc,.c1
.c2:inc h
.c1:exx
    pop hl
    out (c),h
    ld h,T5TAB >> 8
    out (c),l
    inc ix
    out (c),d
    exx
    dec b
    exx
    out (c),e
    jp nz,.r4
    jp .te
.r4z:call .na
    inc ix
    exx
    dec b
    exx
    jp nz,.r4
    jp .te
.r2:ld a,(ix+0)             ; 6: 2 bytes a row
    or a
    jp z,.r2z
    exx                     ; read the row at HL' (R#14 + 1 past 16 KB)
    bit 7,h
    call nz,.x14
    out (c),l
    ld a,h
    and 0x3F
    out (c),a
    exx
    ld a,(ix+0)
    rrca
    rrca
    rrca
    rrca
    and 0x0F
    or T5TAB & 0xFF
    ld l,a                  ; the mask of byte 0
    in e,(c)
    ld a,e
    xor b
    and (hl)
    xor e
    ld d,a
    ld a,(ix+0)
    and 0x0F
    or T5TAB & 0xFF
    ld l,a                  ; byte 1
    in e,(c)
    ld a,e
    xor b
    and (hl)
    xor e
    ld e,a
    exx                     ; write the row, HL' = the next one
    out (c),l
    out (c),h
    ld a,e
    or a
    jr z,.d2
    add a,l
    ld l,a
    jr nc,.d1
.d2:inc h
.d1:exx
    out (c),d
    inc ix
    exx
    dec b
    exx
    out (c),e
    jp nz,.r2
    jp .te
.r2z:call .na
    inc ix
    exx
    dec b
    exx
    jp nz,.r2
    jp .te
.na:exx                     ; HL' = the next row
    ld a,e
    or a
    jr z,.a2
    add a,l
    ld l,a
    jr nc,.a1
.a2:inc h
.a1:exx
    ret
.t8:ld c,b                  ; 8: the foreground byte
.t8l:call .tw
    jr z,.t8n
    ld b,a
.p8:sla b                   ; CF: the pixel, Z: no pixel after it
    jr c,.s8
.u8:inc de
    jr nz,.p8
    jr .t8n
.s8:ld a,e
    out (VDP_CTRL),a
    ld a,d
    out (VDP_CTRL),a
.r8:ld a,c
    out (VDP_DATA),a
    inc de
    jr z,.t8n
    sla b
    jr c,.r8                ; the next pixel too: the address follows
    jr .u8
.t8n:exx
    dec b
    exx
    jr nz,.t8l
.te:pop ix
    jp .e
.tw:exx                     ; the next row: DE = its address (write), A = its
    bit 7,h                 ; glyph bits (Z: none)
    call nz,.x14
    push hl
    ld a,e
    or a
    jr z,.w2
    add a,l
    ld l,a
    jr nc,.w1
.w2:inc h
.w1:exx
    pop de
    ld a,(ix+0)
    inc ix
    or a
    ret
;@endif

;@@ rt_tb_clear
;@deps rt_txt_clear rt_vcmd_go rt_s5_vars rt_tb_vars rt_vcol
; text.clear in screens 5..8: the 212 lines of the draw page in the
; background colour (HMMV, 512 pixels wide in screens 6 and 7), cursor (0, 0)
rt_tb_clear:
    ld a,(SCRMOD)
    cp 5
    jp c,rt_txt_clear
    ld a,(rv_tbset)
    or a
    ld a,(BAKCLR)
    jr z,.b
    ld a,(rv_tbc)           ; the background
.b: call rt_vcol
    ld c,a                  ; CLR
    ld a,(SCRMOD)
    sub 6
    cp 2
    ld b,1                  ; NX = 256
    jr nc,.n
    inc b                   ; 512 in screens 6 and 7
.n: push bc                 ; interrupts off: the DI wrapper (or the handler)
    ld a,36
    call rt_vcmd_go
    pop bc
    xor a
    out (0x9B),a            ; DX
    out (0x9B),a
    out (0x9B),a            ; DY
    ld a,(rv_draw_page)
    out (0x9B),a
    xor a
    out (0x9B),a            ; NX
    ld a,b
    out (0x9B),a
    ld a,212
    out (0x9B),a            ; NY
    xor a
    out (0x9B),a
    ld a,c
    out (0x9B),a            ; CLR
    xor a
    out (0x9B),a            ; ARG
    ld a,0xC0
    out (0x9B),a            ; HMMV
    ld hl,0
    ld (rv_txtpos),hl
;@if TBX
    ld a,0x80
    ld (rv_tbpg),a          ; the cursor in the draw page
;@endif
    ret
;@endif
