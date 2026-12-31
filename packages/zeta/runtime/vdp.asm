;@@ rt_vram_wr
; Set the VDP write address to HL. Clobbers A. Caller handles DI if needed.
rt_vram_wr:
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    and 0x3F
    or 0x40
    out (VDP_CTRL),a
    ret

;@@ rt_vram_rd
; Set the VDP read address to HL. Clobbers A.
rt_vram_rd:
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    and 0x3F
    out (VDP_CTRL),a
    ret

;@@ rt_vpoke
;@deps rt_vram_wr
; VRAM[HL] = E
rt_vpoke:
    call rt_vram_wr
    ld a,e
    out (VDP_DATA),a
    ret

;@@ rt_vpeek
;@deps rt_vram_rd
; A = VRAM[HL]
rt_vpeek:
    call rt_vram_rd
    ex (sp),hl          ; VDP read-ahead needs a few cycles
    ex (sp),hl
    in a,(VDP_DATA)
    ret

;@@ rt_vfill
;@deps rt_vram_wr
; fill VRAM: HL=address, E=value, BC=count. 31 T per byte on an MSX (TMS9918-
; safe; was 47 T with a 16-bit counter). Preserves HL and E, clobbers D.
rt_vfill:
    call rt_vram_wr
    ld a,b
    or c
    ret z
;@if MSX2
;@deps rt_vfill2
    jp rt_vfill2                ; V9938: 19 T a byte (SPEC §6)
;@else
    ld a,c
    or a
    jr z,.p
    inc b               ; a partial page is one more pass
.p: ld d,b              ; D = passes
    ld b,a              ; B = bytes of the first pass (0 = 256)
    ld a,e
.l: out (VDP_DATA),a
    nop
    djnz .l
    dec d
    jr nz,.l
    ret
;@endif

;@@ rt_vcopy
;@deps rt_vram_wr
; copy RAM/ROM -> VRAM: HL=source, DE=VRAM address, BC=count. Clobbers D.
; `outi / jp nz` is 29 T per byte on an MSX (M1 wait states included), the
; TMS9918 limit during active display (was 64 T with a 16-bit counter).
rt_vcopy:
    ex de,hl
    call rt_vram_wr
    ex de,hl
    ld a,b
    or c
    ret z
    ld a,c
    or a
    jr z,.p
    inc b               ; a partial page is one more pass
.p: ld d,b              ; D = passes
    ld b,a              ; B = bytes of the first pass (0 = 256)
    ld c,VDP_DATA
;@if MSX2
;@deps rt_vout
.m: call rt_vout        ; V9938: 18 T a byte (SPEC §6)
    dec d
    jr nz,.m
    ret
;@else
.l: outi
    jp nz,.l
    dec d
    jp nz,.l
    ret
;@endif

;@@ rt_wrvdp
; write VDP register C with value B; update the BIOS shadow (RG0SAV+C) for 0..7
; (MSX2: RG8SAV+C-8 for 8..23 too; MSX2P: RG25SA+C-25 for 25..27). Keeps B, C, DE.
rt_wrvdp:
    ld a,b
    out (VDP_CTRL),a
    ld a,c
    or 0x80
    out (VDP_CTRL),a
    ld a,c
    cp 8
;@if MSX2
    jr nc,.hi
;@else
    ret nc
;@endif
    add a,RG0SAV & 0xFF
    ld l,a
    ld h,RG0SAV >> 8
    ld (hl),b
    ret
;@if MSX2
.hi:cp 24
;@if MSX2P
    jr nc,.p
;@else
    ret nc
;@endif
    add a,(RG8SAV - 8) & 0xFF
    ld l,a
    ld h,RG8SAV >> 8
    ld (hl),b
    ret
;@if MSX2P
.p: sub 25                  ; MSX2+: R#25..R#27 -> RG25SA..RG27SA
    cp 3
    ret nc
    add a,RG25SA & 0xFF
    ld l,a
    ld h,RG25SA >> 8
    ld (hl),b
    ret
;@endif
;@endif

;@@ rt_screen
;@deps rt_txt_home rt_vfill
;@if MSX2
;@deps rt_v9938_sync rt_spr2_vars rt_s5_vars rt_wrvdp
;@endif
; A = screen mode (BIOS CHGMOD), then reset the text cursor. In screen 2 the
; pattern table is cleared and the colour table filled with FORCLR/BAKCLR, as a
; real MSX BIOS does (C-BIOS leaves the previous contents).
; MSX2: R#23 back to 0, the line interrupt (R#19, IE1) put back; the sprite
; tables' 16 KB page (rv_spr_hi) and the draw page back to 0 (the set-ups
; of screens 5..8 then set their own); screen 4 is
; screen 2 with sprite mode 2: ATRBAS = 0x1E00 (C-BIOS leaves the screen 2
; 0x1B00), the sprite colour table cleared, the same pattern/colour clear.
; MSX2: rv_mchg is up from before CHGMOD (which enables interrupts while
; SCRMOD, ATRBAS and the VDP are half changed) to the end of the set-up: the
; sprite flushes do nothing meanwhile. Screens 5..8 leave it up: their
; set-up, called next, lowers it.
; From screen 8 to another mode (SC78: a program with screen 7 or 8): C-BIOS's
; CHGMOD writes R#7 = FORCLR << 4 | BDRCLR while the VDP is still in screen 8,
; where R#7 is a whole GRB332 colour (0xF0: ~80 lines of a frame in lime,
; measured; not the NMS 8250 BIOS). FORCLR and BDRCLR are 0 around CHGMOD;
; then FORCLR is put back and R#7 = FORCLR << 4 (screen 0's text colour);
; BDRCLR, screen 8's GRB byte, stays 0 (border colour 0 until vdp.color).
; The display state is kept: CHGMOD ends with the display on whatever RG1SAV
; says (measured: C-BIOS MSX1/MSX2, Philips VG 8020 and NMS 8250), so after
; a vdp.disable (RG1SAV bit 6 = 0) R#1 is written back with BL = 0 right
; after it returns (~200..6,000 T: a pending frame interrupt's handler runs
; first on the NMS 8250). `;@if BLANK`: a program that can turn the display
; off (codegen runtime_features).
;@if FIGTEXT
;@deps zf_tvars
;@endif
rt_screen:
;@if FIGTEXT
    ld hl,zf_on             ; (no more the large sprites' bitmap: figmsx.asm)
    ld (hl),0
;@endif
;@if MSX2
    ld hl,rv_mchg
    ld (hl),1
;@endif
    push af
;@if SC78
    ld b,a                  ; B = the new mode
    ld hl,FORCLR
    ld c,(hl)               ; C = FORCLR
    ld a,(SCRMOD)
    cp 8
    jr nz,.c
    cp b
    jr z,.c                 ; 8 -> 8: CHGMOD writes R#7 = BDRCLR, no flash
    xor a
    ld (hl),a
    ld (BDRCLR),a
.c: push bc
    ld a,b
;@endif
;@if BLANK
    ld hl,(RG1SAV)
    push hl                 ; L = R#1 before: BL (bit 6) 0 after vdp.disable
;@endif
    call CHGMOD             ; returns with interrupts enabled, the display on
;@if BLANK
    pop hl
    bit 6,l
    jr nz,.on
    di                      ; disabled before: off again, ~200..6,000 T later
    ld a,(RG1SAV)
    and 0xBF
    ld (RG1SAV),a
    out (VDP_CTRL),a
    ld a,0x81
    out (VDP_CTRL),a
    ei
.on:
;@endif
;@if MSX2
    di
    call rt_v9938_sync
;@if SC78
    pop bc
    ld hl,FORCLR
    ld a,(hl)
    ld (hl),c               ; FORCLR back
    cp c
    jr z,.f                 ; FORCLR not zeroed (or 0): R#7 is CHGMOD's
    ld a,c
    add a,a
    add a,a
    add a,a
    add a,a
    ld b,a
    ld c,7
    call rt_wrvdp           ; R#7 = FORCLR << 4 | 0
.f:
;@endif
    xor a
    ld (rv_spr_hi),a        ; screens 0..4: the sprite tables in VRAM 0x0000..0x3FFF
    ld (rv_draw_page),a
    ei
    pop af
    ld (rv_sdirty),sp       ; CHGMOD cleared the SAT: the next fixed-sprite flush writes it
    cp 4
    jr nz,.n4
    ld hl,0x1E00
    ld (ATRBAS),hl
    ld hl,rv_scol           ; no sprite colour entry written yet
    ld b,32
.k: ld (hl),0xFE
    inc hl
    djnz .k
    di
    ld hl,0x1C00            ; sprite colour table (512 bytes) = 0 (transparent)
    ld bc,512
    ld e,0
    call rt_vfill
    jr .g2
.n4:
    cp 2
    jr z,.g2
    sub 5
    cp 4
    jp c,rt_txt_home        ; screens 5..8: their set-up lowers rv_mchg
    jr .e
;@else
    pop af
    cp 2
    jp nz,rt_txt_home
;@endif
.g2:
    di                      ; an interrupt handler touching VRAM would move the address
    ld hl,(CGPBAS)
    ld bc,6144
    ld e,0
    call rt_vfill
    ld a,(FORCLR)
    add a,a
    add a,a
    add a,a
    add a,a
    ld e,a
    ld a,(BAKCLR)
    and 0x0F
    or e
    ld e,a
    ld hl,(GRPCOL)
    ld bc,6144
    call rt_vfill
    ei
;@if MSX2
.e: xor a
    ld (rv_mchg),a          ; the mode is set up: the flushes write again
;@endif
    jp rt_txt_home

;@@ rt_vdp_blank
;@deps rt_wrvdp
; A = 0 -> disable display, A != 0 -> enable
rt_vdp_blank:
    ld b,a
    ld a,(RG1SAV)
    and 0xBF
    inc b
    dec b
    jr z,.w
    or 0x40
.w: ld b,a
    ld c,1
    jp rt_wrvdp

;@@ rt_colors_base
; HL = colour table base for the current mode (screen 2: GRPCOL, else T32COL)
rt_colors_base:
    ld a,(SCRMOD)
;@if MSX2
    cp 4                    ; screen 4: the screen 2 tables
    jr z,.g
;@endif
    cp 2
    ld hl,(T32COL)
    ret nz
.g: ld hl,(GRPCOL)
    ret

;@@ rt_load_font
;@deps rt_vcopy rt_vcopy3 rt_vfill rt_txt_clear
; copy the BIOS font into the pattern table (3 banks in screen 2, plus a colour
; table filled with FORCLR/BAKCLR) and clear the name table to spaces.
rt_load_font:
    ld a,(SCRMOD)
    cp 2
    jr z,.g2
;@if MSX2
    cp 4
    jr z,.g2
;@endif
    ld hl,(CGTABL)
    ld de,(CGPBAS)
    ld bc,2048
    call rt_vcopy
    jp rt_txt_clear
.g2:
    ld hl,(CGTABL)
    ld de,(CGPBAS)
    ld bc,2048
    call rt_vcopy3
    ld a,(FORCLR)
    add a,a
    add a,a
    add a,a
    add a,a
    ld e,a
    ld a,(BAKCLR)
    and 0x0F
    or e
    ld e,a
    ld hl,(GRPCOL)
    ld bc,6144
    call rt_vfill
    jp rt_txt_clear

;@@ rt_font
;@deps rt_vcopy rt_vcopy3
; font T (SPEC B1), screens 0 to 4: HL = a font's table (a character's
; code, its 8 rows ... 0) or 0 (none), DE = every font's codes (... 0):
; those characters the BIOS font's again, then the font's over them (in
; the three banks in screens 2 and 4). At a scene's enter. (Screens 5 to
; 8, drawn by text's own routines: the machine's font)
rt_font:
    ld a,(SCRMOD)
    cp 5
    ret nc
    push hl
    ex de,hl
.r: ld a,(hl)
    or a
    jr z,.f
    inc hl
    push hl
    call .addr
    ld bc,(CGTABL)
    add hl,bc               ; the BIOS's glyph
    call .put
    pop hl
    jr .r
.f: pop hl
    ld a,h
    or l
    ret z
.c: ld a,(hl)
    or a
    ret z
    inc hl
    push hl
    call .addr
    pop hl
    push hl
    call .put
    pop hl
    ld bc,8
    add hl,bc
    jr .c
; A = a code: HL = 8 A, DE = CGPBAS + 8 A
.addr:
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    push hl
    ld de,(CGPBAS)
    add hl,de
    ex de,hl
    pop hl
    ret
; the 8 bytes at HL to DE in the VRAM
.put:
    ld bc,8
    ld a,(SCRMOD)
    cp 2
    jr z,.p3
;@if MSX2
    cp 4
    jr z,.p3
;@endif
    di
    call rt_vcopy
    ei
    ret
.p3:
    di
    call rt_vcopy3
    ei
    ret

;@@ rt_load_fontc
;@deps rt_load_font rt_vcopy rt_vcopy3
;@if MSX2
;@deps rt_t5_font
;@endif
; vdp.load_font(font) of a custom font (Font.from_png): HL = the glyphs (8
; bytes each), E = the first character, D = how many (1..255). Screens 0 to
; 4: the BIOS font, colours and cleared name table (rt_load_font), then the
; glyphs over characters E..E+D-1 (in the three banks in screen 2/4).
; Screen 5: text.* draws characters E..E+D-1 from HL (rt_t5_gl), the others
; from the BIOS font.
rt_load_fontc:
;@if MSX2
    ld a,(SCRMOD)
    cp 5
;@if SC678
    jr nc,.s5               ; screens 5..8: text.* draws the glyphs
;@else
    jr z,.s5
;@endif
;@endif
    push hl
    push de
    call rt_load_font
    pop de
    ld l,e
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld bc,(CGPBAS)
    add hl,bc
    ex (sp),hl              ; HL = the glyphs, (SP) = the VRAM address
    ld c,d
    ld b,0
    sla c
    rl b
    sla c
    rl b
    sla c
    rl b                    ; BC = count * 8
    pop de
    ld a,(SCRMOD)
    cp 2
    jp z,rt_vcopy3
;@if MSX2
    cp 4
    jp z,rt_vcopy3
;@endif
    jp rt_vcopy
;@if MSX2
.s5:ld (rv_t5ff),de
    push hl
    ld l,e
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ex de,hl
    pop hl
    or a
    sbc hl,de
    ld (rv_t5fp),hl         ; the glyphs - first * 8
    ret
;@endif

;@@ rt_vcopy3
;@deps rt_vcopy
; copy RAM/ROM -> VRAM three times (the screen 2 banks): HL=source,
; DE=VRAM address, BC=count; the banks are 0x800 apart. ONEBANK (a
; Scroller cells on the MSX2): in one pattern bank (zs_onebank) a pattern
; copy skips bank 1, the second name table's (banks 0 and 2 only)
rt_vcopy3:
;@if ONEBANK
    ld a,(RG4SAV)
    and 3
    jr nz,.three
    ld a,d
    cp 0x08
    jr nc,.three            ; the colours: the three banks
    push hl
    push de
    push bc
    call rt_vcopy
    pop bc
    pop hl
    ld de,0x1000
    add hl,de
    ex de,hl
    pop hl
    jp rt_vcopy
.three:
;@endif
    ld a,3
.l: push af
    push hl
    push de
    push bc
    call rt_vcopy
    pop bc
    pop hl
    ld de,0x800
    add hl,de
    ex de,hl
    pop hl
    pop af
    dec a
    jr nz,.l
    ret

;@@ rt_vblit
;@deps rt_vram_wr
;@ram rv_blit_ds 2
;@ram rv_blit_ss 2
; rectangular copy into VRAM: HL=source, DE=VRAM address, C=width, B=height;
; (rv_blit_ss) source stride, (rv_blit_ds) VRAM stride. 37 T per byte.
rt_vblit:
    ld a,b
    or a
    ret z
    ld a,c
    or a
    ret z
.row:
    push bc
    push hl
    push de
    ex de,hl
    call rt_vram_wr
    ex de,hl
    ld b,c
;@if MSX2
;@deps rt_vout
    ld c,VDP_DATA
    call rt_vout        ; V9938: 18 T a byte (SPEC §6)
;@else
.c: ld a,(hl)
    out (VDP_DATA),a
    inc hl
    djnz .c
;@endif
    pop hl
    ld de,(rv_blit_ds)
    add hl,de
    ex de,hl
    pop hl
    ld bc,(rv_blit_ss)
    add hl,bc
    pop bc
    djnz .row
    ret
;@if MSX2
;@@ rt_vborder
;@deps rt_wrvdp
; vdp.border(c) in a program with screen 6 or 8 (SPEC §6 "Screens 6, 7 and
; 8", measured): A = c. Screen 8: R#7 = c, a GRB332 byte; screen 6: R#7 =
; (c & 3) * 5 (bits 3..2 colour the even border pixels, 1..0 the odd ones:
; c alone showed entries 0 and c side by side); other screens: the low
; nibble, R#7's high nibble kept (screen 0's text colour). BDRCLR = the
; border's colour bits (c in screen 8).
rt_vborder:
    ld e,a
    ld a,(SCRMOD)
    cp 8
    ld a,e
    jr z,.w                 ; screen 8: the whole byte
    ld a,(SCRMOD)
    cp 6
    ld a,e
    jr nz,.n
    and 3
    ld e,a
    add a,a
    add a,a
    or e                    ; screen 6: c in both pixels
.n: and 0x0F
    ld e,a
    ld a,(RG7SAV)
    and 0xF0
    or e
.w: ld b,a
    ld a,e
    ld (BDRCLR),a
    ld c,7
    jp rt_wrvdp

;@@ rt_v9938_vars
;@ram rv_vscroll 1
;@ram rv_line 1
;@ram rv_ie1 1
; rv_vscroll: vdp.vscroll (R#23, added to every sprite y by the sprite mode 2
; flushes); rv_line: the screen line N of @proc(line=N), rv_ie1 0x10 when it
; is installed (R#0 IE1)
rt_v9938_vars:

;@@ rt_vscroll
;@deps rt_wrvdp rt_v9938_vars
; vdp.vscroll(A): R#23 = A, R#19 = N + A (the line interrupt stays at screen
; line N: the V9938 compares R#19 with the line counter plus R#23)
rt_vscroll:
    ld (rv_vscroll),a
    ld b,a
    ld c,23
    call rt_wrvdp
    ld a,(rv_line)
    add a,b
    ld b,a
    ld c,19
    jp rt_wrvdp

;@if MSX2P
;@@ rt_hscroll
;@deps rt_wrvdp
; vdp.hscroll(HL): display-space column HL (0..511 with two pages, 0..255
; with one) at screen column 0. Measured on the V9958 (openMSX): R#26 moves
; the picture left by 8 pixels a unit, R#27 right by 0..7 pixels, so R#26 =
; (HL + 7) >> 3 (6 bits), R#27 = -HL & 7; both with their BIOS copies
; (RG26SA, RG27SA). Write it in VBLANK (or the line interrupt): the two
; registers take effect from the next line each.
rt_hscroll:
    ld a,l
    neg
    and 7
    ld e,a
    ld bc,7
    add hl,bc
    srl h
    rr l
    srl h
    rr l
    srl h
    rr l
    ld a,l
    and 63
    ld b,a
    ld c,26
    call rt_wrvdp
    ld b,e
    inc c
    jp rt_wrvdp
;@endif

;@@ rt_v9938_sync
;@deps rt_wrvdp rt_v9938_vars
; after CHGMOD (and at boot): R#23 = 0, R#19 = N, IE1 as installed
; (MSX2P: R#25 = R#26 = R#27 = 0 too: one page, no mask, no horizontal scroll)
rt_v9938_sync:
    xor a
    ld (rv_vscroll),a
    ld b,a
;@if MSX2P
    ld c,25
    call rt_wrvdp
    inc c
    call rt_wrvdp
    inc c
    call rt_wrvdp
;@endif
    ld c,23
    call rt_wrvdp
    ld a,(rv_line)
    ld b,a
    ld c,19
    call rt_wrvdp
    ld a,(RG0SAV)
    and 0xEF
    ld hl,rv_ie1
    or (hl)
    ld b,a
    ld c,0
    jp rt_wrvdp

;@@ rt_spr2_vars
;@ram rv_scol 32
;@ram rv_sdirty 2 0xFFFF
;@ram rv_sscr 1
;@ram rv_mchg 1
; sprite mode 2: the colour entry last written to each of the 32 colour table
; slots (a colour 0..15 | EC, a sheet's colour block id, 0xFF set by
; sprites.colors, 0xFE nothing yet): the flushes rewrite a slot's 16 bytes
; only when it changes. rv_sdirty+1 != 0: the shadow SAT was written since
; the last fixed-sprite flush (every rv_sat write does `ld (rv_sdirty),sp`);
; rv_sscr: the vertical scroll that flush added to the y's. rv_mchg != 0:
; vdp.screen is changing the mode (rt_screen): the flushes do nothing.
rt_spr2_vars:
;@endif
