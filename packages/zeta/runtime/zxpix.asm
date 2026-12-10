; zxpix.asm: Zeta's PixelScroll on the ZX Spectrum 128K (mynos-3rsx.53.4.1):
; a horizontal view scrolled 2 pixels at a time, drawn on the hidden
; screen (bank 5's at 0x4000 or bank 7's at 0xC000, bank 7 kept at
; 0xC000) and shown in the next frame interrupt.
;
; The view's cells come from images of horizontal pairs of tiles shifted
; at build time (lib.ml pixel_scroll_text): the map holds a pair id a
; cell, the image of pair p at phase k (the view's x & 7 = 2k) is
; ZXP_PT's pages: low byte at (ZXP_PT + 512 k) + p, high byte 256 on.
; Pairs 0 .. ZXP_NU - 1 look the same at every phase (the sky, the solid
; ground). Each screen keeps a shadow of the pair id each cell shows
; (255: stale, under a sprite): a cell is drawn again only when its pair
; changes, or when the view moved and its pair is not a uniform one.
;
; The equates (ZXP_*) come from the compiler: ZXP_ROWS rows of the view,
; ZXP_TOP its first character row, ZXP_PT the page of the tables, in bank
; 7 above its screen (0xDB00 up; the level's map from 0xE300, its images
; after it). The level's own: zxp_w its map's width (the row stride),
; zxp_nu its uniform pairs, zxp_map its map (set by the start).

;@@ zxp_vars
;@ram zxp_x 2
;@ram zxp_map 2
;@ram zxp_w 2
;@ram zxp_nu 1
;@ram zxp_last5 3 0xFF
;@ram zxp_last7 3 0xFF
;@ram zxp_hid 1 7
;@ram zxp_post 1
;@ram zxp_on 1
;@ram zxp_sh5 512
;@ram zxp_sh7 512
zxp_vars:

;@@ zxp_render
;@deps zxp_vars zxp_row zx_ula_shadow zt_bank_copy
; the view at zxp_x drawn on the hidden screen (zxp_hid: 5 or 7), only
; the cells that changed; ~56 T a cell kept, ~310 T a cell drawn
zxp_render:
    ld hl,(zxp_x)
    ld a,l
    rra
    and 3                       ; phase (x & 6) / 2
    add a,a
    add a,ZXP_PT
    ld (zxp_row.pt + 1),a       ; the phase's low page, patched
    ld c,a
    ; the column of the map: x >> 3
    srl h
    rr l
    srl h
    rr l
    srl h
    rr l
    ex de,hl                    ; DE = first column
    ; the screen's shadow and its last view (page, column)
    ld a,(zxp_hid)
    cp 7
    ld hl,zxp_last5
    ld ix,zxp_sh5
    ld b,0x40
    jr nz,.s5
    ld hl,zxp_last7
    ld ix,zxp_sh7
    ld b,0xC0
.s5:
    ; still (same page and column as this screen's last drawing): every
    ; cell with its pair kept is kept (NU patched 255); else only the
    ; uniform ones
    ld a,(zxp_nu)
    push af
    ld a,c
    cp (hl)
    jr nz,.mv
    inc hl
    ld a,e
    cp (hl)
    jr nz,.mv1
    inc hl
    ld a,d
    cp (hl)
    jr nz,.mv2
    pop af
    ld a,255
    push af
    dec hl
    dec hl
    jr .go
.mv2:
    dec hl
.mv1:
    dec hl
.mv:
.go:
    ld (hl),c
    inc hl
    ld (hl),e
    inc hl
    ld (hl),d
    pop af
    ld (zxp_row.nu + 1),a
    ; the map's first cell of the view: zxp_map + column
    ld hl,(zxp_map)
    add hl,de
    ld c,ZXP_TOP                ; the character row
    ld a,ZXP_ROWS
.r: push af
    push hl
    push bc
    ; the row's first cell on the screen: H = base | (row & 0x18), L = (row & 7) << 5
    ld a,c
    and 0x18
    or b
    ld d,a
    ld a,c
    and 7
    rrca
    rrca
    rrca
    ld e,a
    ld b,h
    ld c,l                      ; BC = map
    push ix
    pop hl                      ; HL = shadow
    call zxp_row
    ld de,32
    add ix,de
    pop bc
    pop hl
    ld de,(zxp_w)
    add hl,de
    inc c
    pop af
    dec a
    jr nz,.r
    ret

;@@ zxp_row
;@deps zxp_vars
; BC = the map's cells of a row, HL = its shadow, DE = its first cell on
; the screen: the 32 cells, each kept when its shadow holds its pair and
; (the view moved) the pair is uniform (pair < NU, patched), else its
; image copied, the shadow updated
zxp_row:
.c: ld a,(bc)
    cp (hl)
    jr nz,.d
.nu: cp 0                       ; patched: ZXP_NU, or 255 (still)
    jr c,.s
.d: ld (hl),a
    push hl
    ld l,a
.pt: ld h,0                     ; patched: the phase's low page
    ld a,(hl)
    inc h
    ld h,(hl)
    ld l,a
    ld a,(hl)
    ld (de),a
    inc l
    inc d
    ld a,(hl)
    ld (de),a
    inc l
    inc d
    ld a,(hl)
    ld (de),a
    inc l
    inc d
    ld a,(hl)
    ld (de),a
    inc l
    inc d
    ld a,(hl)
    ld (de),a
    inc l
    inc d
    ld a,(hl)
    ld (de),a
    inc l
    inc d
    ld a,(hl)
    ld (de),a
    inc l
    inc d
    ld a,(hl)
    ld (de),a
    ld a,d
    sub 7
    ld d,a
    pop hl
.s: inc bc
    inc hl
    inc e
    ld a,e
    and 31                      ; the row's 32 cells: E's low bits back to 0
    jr nz,.c
    ret

;@@ zxp_stale
;@deps zxp_vars zx_erase_rects
;@ram zxp_sr 1
;@ram zxp_sn 1
;@ram zxp_sc 1
;@ram zxp_sw 1
; the cells under the sprites just drawn on the hidden screen (zx_spr's
; rectangles: first row, rows, first column, columns) marked stale in
; that screen's shadow (255), the rectangles' list emptied
zxp_stale:
    ld hl,zs_rects
    ld a,(zs_nrect)
    or a
    jr z,.x
    ld b,a
.l: push bc
    ld a,(hl)
    sub ZXP_TOP
    ld (zxp_sr),a               ; first row of the view (may be past it)
    inc hl
    ld a,(hl)
    ld (zxp_sn),a               ; rows
    inc hl
    ld a,(hl)
    ld (zxp_sc),a               ; first column
    inc hl
    ld a,(hl)
    ld (zxp_sw),a               ; columns
    inc hl
    push hl
.rw:ld a,(zxp_sr)
    cp ZXP_ROWS
    jr nc,.nx                   ; outside the view (the HUD, above it)
    ; the shadow's cell: base + 32 row + column
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld a,(zxp_sc)
    ld e,a
    ld d,0
    add hl,de
    ld de,zxp_sh5
    ld a,(zxp_hid)
    cp 7
    jr nz,.h
    ld de,zxp_sh7
.h: add hl,de
    ld a,(zxp_sw)
    ld b,a
.cl:ld (hl),255
    inc hl
    djnz .cl
.nx:ld hl,zxp_sr
    inc (hl)
    ld hl,zxp_sn
    dec (hl)
    jr nz,.rw
    pop hl
    pop bc
    djnz .l
.x: xor a
    ld (zs_nrect),a
    ld hl,zs_rects
    ld (zs_rp),hl
    ret

;@@ zxp_frame
;@deps zxp_vars zxp_render zxp_stale zx_spr zx_ula_draw_to rt_dl_vars
; the flush of a game with a PixelScroll (instead of rt_dl_mux): the view
; drawn on the hidden screen, the display list's sprites inside the view's
; rows ORed on it (zx_spr
; moved there by ula.draw_to), their cells marked stale, the screen posted
; for the next frame interrupt (zxp_vblank). A frame posted and not yet
; shown: nothing (the game runs faster than its drawing); before start
; or after stop (zxp_on 0), nothing
zxp_frame:
    ld a,(zxp_on)
    or a
    ret z                       ; not started (a screen between levels): nothing
    ld a,(zxp_post)
    or a
    ret nz
    call zxp_render
    ld a,(zxp_hid)
    call zx_ula_draw_to
    ld a,(rv_dl_len)
    rrca
    rrca
    and 63
    jr z,.e
    ld b,a
    ld hl,(rv_dl_front)
.dr:push bc
    push hl
    ld a,(hl)
    inc a                       ; y
    ; only a sprite inside the view's rows: above or under them (the HUD's
    ; rows, never drawn again) it would stay
    cp ZXP_TOP * 8
    jr c,.sk
    cp (ZXP_TOP + ZXP_ROWS) * 8 - 15
    jr nc,.sk
    inc hl
    ld e,(hl)                   ; x
    inc hl
    ld c,(hl)                   ; pattern
    inc hl
    ld b,(hl)                   ; colour
    call zx_spr
.sk:pop hl
    pop bc
    inc hl
    inc hl
    inc hl
    inc hl
    djnz .dr
.e: ld a,5
    call zx_ula_draw_to
    call zxp_stale
    ld a,1
    ld (zxp_post),a
    ret

;@@ zxp_vblank
;@deps zxp_vars zx_7ffd_vars
; in the frame interrupt: a posted screen shown (port 0x7FFD bit 3), the
; other one hidden for the next drawing
zxp_vblank:
    ld a,(zxp_post)
    or a
    ret z
    xor a
    ld (zxp_post),a
    ld a,(zxp_hid)
    cp 7
    ld b,8
    jr z,.s
    ld b,0
.s: ld a,(rv_7ffd)
    and 0xF7
    or b
    ld (rv_7ffd),a
    ld bc,0x7FFD
    out (c),a
    ld a,(zxp_hid)
    xor 2                       ; 5 <-> 7
    ld (zxp_hid),a
    ret

;@@ zt_bank_copy
;@deps zx_7ffd_vars
;@ram zbc_buf 256
;@ram zbc_bank 1
; the 128K's data banks (const … bank N, bank 7 kept at 0xC000): A = bank,
; HL = the source (in that bank, 0xC000 up), DE = the destination (under
; 0xC000, or in bank 7), BC = bytes: 256 at a time through a buffer under
; 0xC000, bank N then bank 7 at 0xC000, the interrupts off meanwhile (the
; IM2 table is in bank 7); the screen shown kept
zt_bank_copy:
    ld (zbc_bank),a
    di
.l: ld a,b
    or c
    jr z,.x
    push bc
    ld a,b
    or a
    jr z,.p
    ld bc,256                   ; a whole buffer, or what is left
.p: push bc
    push de
    ld a,(rv_7ffd)
    and 0xF8
    ld e,a
    ld a,(zbc_bank)
    or e
    push bc
    ld bc,0x7FFD
    out (c),a
    pop bc
    ld de,zbc_buf
    ldir                        ; bank N -> the buffer
    ld a,(rv_7ffd)
    and 0xF8
    or 7
    push bc
    ld bc,0x7FFD
    out (c),a
    pop bc
    pop de
    pop bc
    push hl
    ld hl,zbc_buf
    push bc
    ldir                        ; the buffer -> the destination
    pop bc
    pop hl
    ex (sp),hl                  ; HL = bytes left (before), the source kept
    or a
    sbc hl,bc
    ld b,h
    ld c,l
    pop hl
    jr .l
.x: ld a,(rv_7ffd)
    ld bc,0x7FFD
    out (c),a
    ei
    ret
