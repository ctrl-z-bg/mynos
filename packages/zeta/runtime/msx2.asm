;@if MSX2
; ---- V9938 sprite mode 2 (screen 4..8; SPEC §6). Linked into MSX2 builds only.

;@@ rt_vout
; MSX2: B bytes (0 = 256) from HL to the VDP data port, the write address set,
; C = VDP_DATA. Unrolled `outi`: 18 T a byte (SPEC §6; a Duff entry into 16
; of them, ~100 T a call). Screen 0: `otir` (23 T), the V9938's text modes
; take a write every ~19 T only (18 T reported too fast by openMSX on the NMS
; 8250 and the FS-A1). HL advanced, B = 0, keeps DE.
rt_vout:
    ld a,(SCRMOD)
    or a
    jr z,.t
    ld a,b
    neg
    and 15                      ; outi to skip in the first block
    add a,a
    push hl
    ld hl,.u
    add a,l
    ld l,a
    jr nc,.n
    inc h
.n: ex (sp),hl
    ret                         ; into the block
.t: otir
    ret
.u:
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    jp nz,.u
    ret

;@@ rt_vfill2
; rt_vfill on MSX2: the address set, HL = address, E = value, BC = count
; (> 0). `out (c),b / nop` unrolled: 19 T a byte in every mode (SPEC §6;
; screen 0 too). Preserves HL and E, clobbers D.
rt_vfill2:
    push hl
    push de
    ld hl,15
    add hl,bc
    ld a,c
    srl h
    rr l
    srl h
    rr l
    srl h
    rr l
    srl h
    rr l                        ; HL = blocks of 16
    neg
    and 15                      ; outs to skip in the first block
    ld d,a
    add a,a
    add a,d
    ld b,e                      ; B = the value
    ex de,hl                    ; DE = blocks
    ld hl,.u
    add a,l
    ld l,a
    jr nc,.n
    inc h
.n: ld c,VDP_DATA
    jp (hl)
.u:
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    out (c),b
    nop
    dec de
    ld a,d
    or e
    jp nz,.u
    pop de
    pop hl
    ret

;@@ rt_spr2_seg
;@deps rt_spr2_dirty
; E entries of a display list (y-1, x, pattern, colour id) to the SAT (address
; already set): HL -> the first, B = 3 * entries (the outi count), C =
; VDP_DATA, D = the vertical scroll added to y (an attribute y of 216, the
; mode 2 terminator, becomes 217); alternate HL' -> the rv_scol byte of the
; first entry's slot. The colour id is compared with that cache between the
; pattern and colour bytes and a changed slot is rewritten there
; (rt_spr2_dirty). Port accesses >= 18 T apart (MSX2: plain `outi`, SPEC
; §6). 156 T an entry. Leaves HL after the last entry, HL' after its slot.
rt_spr2_seg:
.l: ld a,(hl)
    add a,d
    cp 216
    jr z,.f
.y: out (c),a
    inc hl
    outi
    outi
    ld a,(hl)
    exx
    cp (hl)
    inc hl
    jr nz,.d
    exx
.c: outi
    jp nz,.l
    ret
.f: inc a
    jr .y
.d: call rt_spr2_dirty
    jp .c

;@@ rt_spr2_dirty
;@deps rt_spr2_vars rt_vram_wr
; a flush found a colour id that is not the one in its colour table slot:
; called with the ALTERNATE set active, HL' -> the slot's rv_scol byte + 1, A =
; the new id. Stores it; id 0..15 (| 0x80 EC): 16 lines of that colour,
; 16..127: 16 bytes of the sheets' colour blocks (spr2_blocks, the compiler's
; table of Sprites(mode=2) frames), 0xFF (sprites.colors owns the slot):
; nothing. Then the VDP write address goes back to the slot's attribute byte
; 3 (ATRBAS + 4k + 3), where the flush goes on. Uses BC' DE' only; returns
; with the main set active (exx), HL' kept. Unrolled: 18 T a byte for a block,
; 19 T for a colour (MSX2 spacing, SPEC §6); ~600 T.
rt_spr2_dirty:
    push hl
    dec hl
    ld (hl),a
    cp 0xFF
    jp z,.x
    ld c,a
    ld de,0xFFFF & (0 - rv_scol)
    add hl,de               ; slot k
    push hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,(ATRBAS)
    add hl,de
    dec h
    dec h                   ; the colour table is 512 bytes below the attributes
    call rt_vram_wr
    ld a,c
    and 0x7F
    cp 16
    jp c,.s
    ld l,c
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,0xFFFF & (spr2_blocks - 256)
    add hl,de
    ld c,VDP_DATA
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    outi
    jr .r
.s: ld a,c
    ld c,VDP_DATA
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
    out (c),a
    nop
.r: pop hl
    add hl,hl
    add hl,hl
    inc hl
    inc hl
    inc hl
    ld de,(ATRBAS)
    add hl,de
    call rt_vram_wr         ; back to the attribute table
.x: pop hl
    exx
    ret

;@@ rt_sprites_flush2
;@deps rt_spr2_dirty rt_vram_wr rt_v9938_vars rt_spr2_vars
;@ram rv_sat 128
; sprites.flush() in sprite mode 2. Nothing written into the shadow SAT since
; the last flush (rv_sdirty) and the same vdp.vscroll: nothing to do (~90 T).
; Else the shown part of the shadow: the slots up to the last one whose y is
; not SPR_HIDE (hidden, 213), scanned down from SPR_TOP (the compiler's highest slot a
; sprite write can show, +1; 47 T a hidden slot), with y + vdp.vscroll (a y
; that lands on 216 is written 217), then the terminator 216; a shadow y of
; 208 (sprites.hide_from) ends the list there (SPR_FLUSH_LOOP = .m when the
; compiler saw no write that can store a y of 208: rt_spr2_seg's loop,
; without that test). The colour id of each slot is compared with its colour table slot's
; (rv_scol) in the same loop, and a changed slot's 16 bytes rewritten
; (rt_spr2_dirty; 0xFF: sprites.colors owns the slot). 156 T a slot (172 T
; with the 208 test; + ~600 T for each colour slot rewritten) + ~250 T;
; port accesses >= 18 T apart (MSX2, SPEC §6). Uses the alternate HL'/BC'/DE' (the compiled
; code never does; the BIOS interrupt entry saves them).
rt_sprites_flush2:
    ld a,(rv_vscroll)
    ld d,a
    ld hl,rv_sdirty+1
    xor a
    or (hl)
    jr nz,.go
    ld a,(rv_sscr)
    cp d
    ret z
.go:
    ld (hl),0               ; clean before reading: a write from now on marks it again
    ld a,d
    ld (rv_sscr),a
    exx                     ; the scan in the alternate set (D keeps the scroll)
    ld hl,rv_sat + 4 * (SPR_TOP - 1)
    ld de,0xFFFC
    ld bc,SPR_TOP * 256 + SPR_HIDE
.s: ld a,(hl)
    cp c
    jr nz,.f
    add hl,de
    djnz .s
    exx                     ; no sprite shown: the terminator only
    ld hl,(ATRBAS)
    call rt_vram_wr
    jr .t
.f: ld a,b
    ld hl,rv_scol           ; HL' -> the colour slot cache
    exx
    ld e,a                  ; slots to write
    ld hl,(ATRBAS)
    ld c,VDP_CTRL
    out (c),l
    ld a,h
    and 0x3F
    or 0x40
    out (c),a               ; write address: the attribute table
    dec c                   ; VDP_DATA
    ld a,e
    add a,a
    add a,e
    ld b,a                  ; 3 outi a slot
    ld hl,rv_sat
    jp SPR_FLUSH_LOOP       ; .m, or .l when a y of 208 can be stored
.m: ld a,(hl)              ; rt_spr2_seg's loop
    add a,d
    cp 216
    jr z,.m2
.my:out (c),a
    inc hl
    outi
    outi
    ld a,(hl)
    exx
    cp (hl)
    inc hl
    jr nz,.md
    exx
.mc:outi
    jp nz,.m
.e: ld a,e
    cp 32
    ret z
.t: ld a,216
    out (VDP_DATA),a
    ret
.m2:inc a
    jr .my
.md:call rt_spr2_dirty
    jp .mc
.l: ld a,(hl)              ; the same, a y of 208 ends the list
    cp 208
    jr z,.t
    add a,d
    cp 216
    jr z,.y2
.y: out (c),a
    inc hl
    outi
    outi
    ld a,(hl)
    exx
    cp (hl)
    inc hl
    jr nz,.d
    exx
.c: outi
    jp nz,.l
    jr .e
.y2:inc a
    jr .y
.d: call rt_spr2_dirty
    jp .c

;@@ rt_spr_colors
;@deps rt_spr2_vars rt_vram_wr
;@ram rv_sat 128
; sprites.colors(n, table): A = sprite n, HL -> 16 colour bytes (one per line,
; bit 7 EC, bit 6 CC) written now into its colour table slot; the slot is
; then left alone by the flush (colour byte and cache 0xFF) until
; sprites.set gives the sprite a plain colour again. ~600 T.
rt_spr_colors:
    push hl
    ld e,a
    ld d,0
    ld hl,rv_scol
    add hl,de
    ld (hl),0xFF
    ex de,hl
    add hl,hl
    add hl,hl
    push hl
    ld de,rv_sat+3
    add hl,de
    ld (hl),0xFF
    ld (rv_sdirty),sp           ; the SAT byte changed
    pop hl
    add hl,hl
    add hl,hl                   ; n * 16
    ld de,(ATRBAS)
    add hl,de
    dec h
    dec h
    call rt_vram_wr
    pop hl
    ld bc,0x1000 + VDP_DATA
.o: outi
    jp nz,.o
    ret

;@@ rt_dl_auto
;@deps rt_dl_mux rt_dl_flush
; the scene loop's flush on MSX2: rotated (multiplexed) in sprite mode 1, in
; display-list order in sprite mode 2 (screens 4..8: 8 sprites a line, and
; a rotation would rewrite the colour slots every frame)
rt_dl_auto:
    ld a,(SCRMOD)
    cp 4
    jp nc,rt_dl_flush
    jp rt_dl_mux

;@@ rt_dl_out2
;@deps rt_spr2_seg rt_vram_wr rt_dl_vars rt_spr2_vars rt_v9938_vars
; rt_dl_out in sprite mode 2: C = bytes in the front list (4..128), B = start
; offset (a multiple of 4, < C): SAT <- list[B..C) + list[0..B) with y +
; vdp.vscroll and each slot's colour id checked against its colour table slot
; on the way (rt_spr2_seg: a slot that shows another sprite or frame than in
; the last flush is rewritten; with the rotation of multiplex=True, most of
; them), then the terminator 216 (unless 32 sprites). 156 T an entry + ~300 T.
rt_dl_out2:
    push bc
    ld hl,(ATRBAS)
    call rt_vram_wr
    exx
    ld hl,rv_scol
    exx
    pop bc
    push bc
    ld a,(rv_vscroll)
    ld d,a
    ld e,b                      ; start offset
    ld a,c
    sub b
    rrca
    rrca                        ; entries from the start offset to the end
    ld b,a
    add a,a
    add a,b
    ld b,a                      ; 3 outi an entry
    ld hl,(rv_dl_front)
    ld a,l
    add a,e
    ld l,a
    jr nc,.n
    inc h
.n: ld c,VDP_DATA
    call rt_spr2_seg
    pop bc
    ld a,b
    or a
    jr z,.t
    push bc
    rrca
    rrca
    ld b,a
    add a,a
    add a,b
    ld b,a
    ld hl,(rv_dl_front)
    ld c,VDP_DATA
    call rt_spr2_seg
    pop bc
.t: ld a,c
    cp 128
    ret z
    ld a,216
    out (VDP_DATA),a
    ret
;@endif
