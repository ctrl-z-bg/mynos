; Zeta's own runtime routines (the rest is msxdsl's: README.md).

;@@ zt_count
; A.count: HL = the pool's alive flags, B = its slots (1..255): A = the
; live ones (~40 T a slot)
zt_count:
    ld c,0
.l: ld a,(hl)
    or a
    jr z,.s
    inc c
.s: inc hl
    djnz .l
    ld a,c
    ret

;@@ zt_any
; A.count != 0: HL = the pool's alive flags, B = its slots (1..255): A = 1
; at the first live one, else 0
zt_any:
    ld a,(hl)
    or a
    jr nz,.y
    inc hl
    djnz zt_any
    xor a
    ret
.y: ld a,1
    ret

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

;@@ zt_seed
;@deps rt_rand
; HL = the random numbers' new state (sys.seed): 0 would stay 0, it is 1
zt_seed:
    ld a,h
    or l
    jr nz,.s
    inc l
.s: ld (rv_seed),hl
    ret

;@@ zt_input_latch
;@deps rt_joy
;@ram zt_in_latch 1
; the frame interrupt, first thing: the controls read at a fixed time after
; VBLANK (msxdsl's rt_input_latch), so a key pressed at a frame reaches the
; same update however long the interrupt's work
zt_input_latch:
    xor a
    call rt_joy
    ld (zt_in_latch),a
    ret

;@@ zt_input_poll
;@deps zt_input_latch
;@ram zt_in_cur 1
;@ram zt_in_prev 1
; the default controls (SPEC §B4), taken once a frame by wait frame from
; the frame interrupt's read: the cursors and joystick 1 (UP 1, DOWN 2,
; LEFT 4, RIGHT 8), fire (space, trigger A: 16), fire2 (trigger B: 32);
; the last frame's in zt_in_prev
zt_input_poll:
    ld a,(zt_in_cur)
    ld (zt_in_prev),a
    ld a,(zt_in_latch)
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

;@@ zw_set_tile_at
;@deps zw_tile_at zw_set_cell
; A = px, L = py, E = a tile: the room's cell under that pixel becomes it,
; in the room's buffer and on the screen; outside the room nothing
zw_set_tile_at:
    ld c,a
    ld a,l
    sub ZW_TOP8
    cp ZW_H8
    ret nc
    ld a,c
    push de
    call zw_tile_at
    pop de
    ld a,e
    jp zw_set_cell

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
; the pickups taken there back to the empty tile, or (WAFTER) to what
; zw_after gives each (a byte of zw_taken at a time: most are 0)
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
.run:                       ; the room: fills (a count, a tile), literals (128 + a count, the cells); 0 ends
    ld a,(hl)
    inc hl
    or a
    jr z,.end
    jp m,.lit
    cp 8
    jr nc,.long
    ld b,a
    ld a,(hl)
    inc hl
.put:
    ld (de),a
    inc de
    djnz .put
    jr .run
.lit:
    and 0x7F
    ld c,a
    ld b,0
    ldir
    jr .run
.long:                      ; 8 cells or more: the rest, then eight at a time
    ld c,a
    and 7
    ld b,a
    ld a,(hl)
    inc hl
    jr z,.l8
.lr:
    ld (de),a
    inc de
    djnz .lr
.l8:
    srl c
    srl c
    srl c
    ld b,c
.oct:
    REPT 8
    ld (de),a
    inc de
    ENDR
    djnz .oct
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
    ld b,ZW_TB
.byte:                      ; most bytes are 0: none taken in their 8 cells
    ld a,(hl)
    or a
    jr nz,.bits
.next:
    inc hl
    djnz .byte
    ret
.bits:                      ; the cells from zw_room + 8 * (ZW_TB - B)
    push bc
    push hl
    ld c,a
    ld a,ZW_TB
    sub b
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zw_room
    add hl,de
    ld b,8
.bit:
    rrc c
    jr nc,.no
;@if WAFTER
    ld e,(hl)               ; what the tile becomes (zw_after: blocks, switches)
    ld d,zw_after >> 8
    ld a,(de)
    ld (hl),a
;@else
    ld (hl),ZW_EMPTY
;@endif
.no:
    inc hl
    djnz .bit
    pop hl
    pop bc
    jr .next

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
; the world's tiles (from pattern ZW_TBASE, 128 but a map's sheet at N):
; their patterns and colours in the
; three banks of screen 2
zw_tiles:
    ld hl,zw_tile_pat
    ld de,ZW_TBASE * 8
;@if CROAD
    ld bc,zw_tile_len       ; a road's: its sheet's own tables, apart
;@else
    ld bc,zw_tile_col - zw_tile_pat
;@endif
    di
    call rt_vcopy3
    ld hl,zw_tile_col
    ld de,0x2000 + ZW_TBASE * 8
;@if CROAD
    ld bc,zw_tile_len
;@else
    ld bc,zw_tile_col - zw_tile_pat
;@endif
    call rt_vcopy3
    ei
    ret

;@@ zw_forget
;@ram zw_fsp 2
; every pickup and door of every room back (level.start, a new game)
zw_forget:                  ; pushes of 0, from the end down (~7 T a byte)
    di
    ld (zw_fsp),sp
    ld sp,zw_taken + ZW_TAKEN
    ld hl,0
    ld de,ZW_TAKEN / 16
    ld a,d
    or e
    jr z,.rest
.blk:
    REPT 8
    push hl
    ENDR
    dec de
    ld a,d
    or e
    jr nz,.blk
.rest:
    ld b,(ZW_TAKEN & 15) / 2 + 1
    jr .rt
.r: push hl
.rt:
    djnz .r
    ld sp,(zw_fsp)
    ei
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

; ---------------------------------------------------------------- Scroller cells
; LIBRARY L5, vertical, msxdsl's Scroller: the map (zs_map, rows of 32
; tile numbers) seen through a view of ZS_ROWS rows from screen row
; ZS_ROW0, on two name tables (0x1800, 0x1C00): the one behind is filled
; ZS_CHUNK bytes a frame, then shown, and NAMBAS follows it (the text and
; the HUD); the rows outside the view (zs_hudrows) are copied across at
; each swap. One scroller a game.

;@@ zs_vars
;@ram zs_top 2
;@ram zs_atop 2
;@ram zs_from 2
;@ram zs_front 1
;@ram zs_state 1
;@ram zs_dir 1
;@ram zs_done 2
;@ram zs_src 2
;@ram zs_dst 2
;@ram zs_buf 32
zs_vars:

;@@ zs_ring_zx
; the road's ring on the Spectrum: in the program (its RAM), not in the
; variables' 7 KB under the glyph pages; on the 128K with its second
; screen (bank 7 at 0xC000 from the boot, the screen to 0xDAFF) above it
;@if SCROLL2
zs_ring equ 0xDB00
;@else
zs_ring:
    ds 2048
;@endif

;@@ zs_gen
;@if ZX
;@deps zs_ring_zx
;@else
;@ram zs_ring 2048
;@endif
; a road on the cells (LIBRARY L8): HL = a map row, made by the game's
; row proc (zr_rowproc, its argument zr_rowarg) into its buffer (zr_buf),
; copied into the ring at (row & 31) and again 32 rows on: any 32 rows
; from a row are then in a row in RAM (zs_map is the ring)
zs_gen:
    ld (zr_rowarg),hl
    push hl
    call zr_rowproc
    pop hl
    ld a,l
    and 31
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zs_ring
    add hl,de
    ex de,hl
    push de
    ld hl,zr_buf
    ld bc,32
    ldir
    pop hl
    ld de,1024
    add hl,de
    ex de,hl
    ld hl,zr_buf
    ld bc,32
    ldir
    ret

;@@ zs_gen_view
;@deps zs_gen
; HL = a map row: the view's rows from it made (the road's show)
zs_gen_view:
    ld b,ZS_ROWS
.r: push bc
    push hl
    call zs_gen
    pop hl
    inc hl
    pop bc
    djnz .r
    ret

;@@ zs_gen_next
;@deps zs_vars zs_gen
; A = a step's direction: the row it brings in made (up: the one above
; the view, down: the one under it)
zs_gen_next:
    ld hl,(zs_top)
    bit 7,a
    jr z,.down
    dec hl
    jp zs_gen
.down:
    ld de,ZS_ROWS
    add hl,de
    jp zs_gen

;@@ zs_names
; A = 0: the name table at 0x1800 shown, else the one at ZS_NT1 (R#2,
; its copy, NAMBAS): 0x1C00 on the MSX1, 0x0800 on the MSX2 (screen 4's
; sprite tables are at 0x1C00: the second table goes into the second
; pattern bank, the screen in one bank while the view is shown, zs_onebank)
zs_names:
    or a
    ld hl,0x1800
    ld b,6
    jr z,.set
    ld hl,ZS_NT1
    ld b,ZS_NT1 >> 10
.set:
    ld (NAMBAS),hl
    ld a,b
    ld (RG0SAV + 2),a
    di
    out (VDP_CTRL),a
    ld a,0x82
    out (VDP_CTRL),a
    ei
    ret

;@@ zs_onebank
;@deps rt_wrvdp
; MSX2 (screen 4) with a Scroller cells: one pattern bank for the whole
; screen (R#3/R#4 masks, msxdsl's), the three thirds drawn with bank 0's
; patterns and colours: bank 1's 2 KB of patterns (0x0800) are free for
; the second name table (ZS_NT1); rt_vcopy3 leaves them alone meanwhile
zs_onebank:
    ld a,(RG3SAV)
    and 0x9F
    ld b,a
    ld c,3
    call rt_wrvdp
    ld a,(RG4SAV)
    and 0xFC
    ld b,a
    ld c,4
    jp rt_wrvdp

;@@ zs_leave
;@deps zs_vars zs_names rt_wrvdp
; MSX2, the scene changing in one pattern bank (zs_onebank): the table
; shown copied to 0x1800 and shown there, bank 0's patterns into bank 1
; (over the second name table), then the three banks back (R#3/R#4): the
; next scene finds screen 4 as before the view's start (~170 kT, at a
; change of scene only)
zs_leave:
    ld a,(RG4SAV)
    and 3
    ret nz                  ; three banks: nothing to do
    ld a,(zs_front)
    or a
    jr z,.banks
    ld hl,ZS_NT1
    ld de,0x1800
    ld b,768 / 32
    call .copy
    xor a
    ld (zs_front),a
    call zs_names
.banks:
    ld hl,0x0000
    ld de,0x0800
    ld b,2048 / 32
    call .copy
    ld a,(RG3SAV)
    or 0x60
    ld b,a
    ld c,3
    call rt_wrvdp
    ld a,(RG4SAV)
    or 0x03
    ld b,a
    ld c,4
    jp rt_wrvdp
; VRAM HL to VRAM DE, B blocks of 32 bytes (through zs_buf)
.copy:
    push bc
    di
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    and 0x3F
    out (VDP_CTRL),a
    push hl
    ld hl,zs_buf
    ld b,32
.rd:
    in a,(VDP_DATA)
    ld (hl),a
    inc hl
    djnz .rd
    ld a,e
    out (VDP_CTRL),a
    ld a,d
    and 0x3F
    or 0x40
    out (VDP_CTRL),a
    ld hl,zs_buf
    ld bc,32 * 256 + VDP_DATA
.wr:
    outi
    jp nz,.wr
    ei
    pop hl
    ld bc,32
    add hl,bc
    ex de,hl
    add hl,bc
    ex de,hl
    pop bc
    djnz .copy
    ret

;@@ zs_show
;@deps zs_vars zs_names rt_vcopy
;@if ONEBANK
;@deps zs_onebank
;@endif
;@if CROAD
;@deps zs_gen_view
;@endif
; HL = a row of the map: the view from it, in the first name table, shown
zs_show:
;@if ONEBANK
    push hl
    call zs_onebank
    pop hl
;@endif
;@if CROAD
    push hl
    call zs_gen_view
    pop hl
;@endif
    ld (zs_top),hl
    ld (zs_atop),hl
    ld (zs_from),hl
    xor a
    ld (zs_front),a
    ld (zs_state),a
    push hl
    call zs_names
    pop hl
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
    ld de,0x1800 + ZS_ROW0 * 32
    ld bc,ZS_VIEW
    di
    call rt_vcopy
    ei
    ret

;@@ zs_start
;@deps zs_show zw_tiles
; the tiles loaded, the view at the map's bottom (it scrolls up the map)
zs_start:
    call zw_tiles
    ld hl,ZS_LAST
    jp zs_show

;@@ zs_copy_hud
;@deps zs_vars rt_vcopy
; the rows outside the view: from the table shown to the other one
zs_copy_hud:
    ld a,ZS_HUDN
    or a
    ret z
    ld hl,zs_hudrows
    ld b,ZS_HUDN
.row:
    push bc
    push hl
    ld l,(hl)
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld a,(zs_front)
    or a
    ld de,0x1800
    jr z,.from
    ld de,ZS_NT1
.from:
    add hl,de
    push hl
    di
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    and 0x3F
    out (VDP_CTRL),a
    ld hl,zs_buf
    ld b,32
.rd:
    in a,(VDP_DATA)
    ld (hl),a
    inc hl
    djnz .rd
    pop hl
    ld a,h
    xor (0x1800 ^ ZS_NT1) >> 8
    ld d,a
    ld e,l
    ld hl,zs_buf
    ld bc,32
    call rt_vcopy
    ei
    pop hl
    inc hl
    pop bc
    djnz .row
    ret

;@@ zs_step
;@deps zs_vars zs_copy_hud zs_names rt_vcopy
;@if CROAD
;@deps zs_gen_next
;@endif
; A = the direction (-1 up the map, +1 down, 0 none), first thing in a
; frame: A = 2 the view moved a row (the tables swapped), 1 the table
; behind complete (what is fixed to the ground moves now), 0 otherwise
zs_step:
    ld c,a
    ld b,0
    ld a,(zs_state)
    cp 2
    jr nz,.moving
    push bc
    call zs_copy_hud
    ld a,(zs_front)
    xor 1
    ld (zs_front),a
    call zs_names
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
    pop bc
    ld b,2
.moving:
    ld a,c
    or a
    jp z,.ret
    bit 7,a
    jr z,.down
    ld hl,(zs_top)
    ld a,h
    or l
    jp z,.stop
    jr .go
.down:
    ld hl,(zs_top)
    ld de,ZS_LAST
    or a
    sbc hl,de
    jp nc,.stop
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
    ld (zs_src),hl
    ld a,(zs_front)
    or a
    ld hl,ZS_NT1 + ZS_ROW0 * 32
    jr z,.dst
    ld hl,0x1800 + ZS_ROW0 * 32
.dst:
    ld (zs_dst),hl
    ld hl,0
    ld (zs_done),hl
    ld a,1
    ld (zs_state),a
.fill:
    ld hl,ZS_VIEW
    ld de,(zs_done)
    or a
    sbc hl,de
    ld de,ZS_CHUNK
    push hl
    or a
    sbc hl,de
    pop hl
    jr c,.n
    ex de,hl
.n:
    push bc
    ld b,h
    ld c,l
    push bc
    ld hl,(zs_src)
    ld de,zs_map
    add hl,de
    ld de,(zs_dst)
    di
    call rt_vcopy
    ei
    pop bc
    ld hl,(zs_src)
    add hl,bc
    ld (zs_src),hl
    ld hl,(zs_dst)
    add hl,bc
    ld (zs_dst),hl
    ld hl,(zs_done)
    add hl,bc
    ld (zs_done),hl
    pop bc
    ld de,ZS_VIEW
    or a
    sbc hl,de
    jp c,.ret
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

;@@ zs_at
;@deps zs_vars
; C = pixel x, L = pixel y, DE = the view's first map row: A = the tile
; there (0 outside the view's rows)
zs_at:
    ld a,l
    rrca
    rrca
    rrca
    and 31
    sub ZS_ROW0
    jr c,.out
    cp ZS_ROWS
    jr nc,.out
    ld l,a
    ld h,0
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
    ld a,c
    rrca
    rrca
    rrca
    and 31
    ld e,a
    ld d,0
    add hl,de
    ld de,zs_map
    add hl,de
    ld a,(hl)
    ret
.out:
    xor a
    ret

;@@ zs_vaddr
;@deps zs_vars
; D = a column, E = a screen row: HL = its address in the name table shown
zs_vaddr:
    ld l,e
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld a,d
    and 31
    or l
    ld l,a
    ld a,(zs_front)
    or a
    ld bc,0x1800
    jr z,.base
    ld bc,ZS_NT1
.base:
    add hl,bc
    ret

;@@ zs_refresh
;@deps zs_vaddr rt_vcopy
; E = a screen row of the view, B = rows: rewritten from the map in the
; name table shown (what text, poke and put wrote there goes)
zs_refresh:
    ld a,b
    or a
    ret z
.row:
    push bc
    push de
    ld d,0
    call zs_vaddr
    pop de
    push de
    push hl
    ld a,e
    sub ZS_ROW0
    ld l,a
    ld h,0
    ld bc,(zs_top)
    add hl,bc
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
    ld bc,zs_map
    add hl,bc
    pop de
    ld bc,32
    di
    call rt_vcopy
    ei
    pop de
    inc e
    pop bc
    djnz .row
    ret

;@@ zs_map_at
;@deps zs_vars
; D = a column, HL = a row of the map: A = the map's tile there
zs_map_at:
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
    ld a,d
    and 31
    or l
    ld l,a
    ld bc,zs_map
    add hl,bc
    ld a,(hl)
    ret

;@@ zs_state_get
;@deps zs_vars
; A = the step's state: 0 still, 1 filling the table behind, 2 to swap
zs_state_get:
    ld a,(zs_state)
    ret

;@@ zs_done_get
;@deps zs_vars
; HL = the bytes of the table behind filled so far
zs_done_get:
    ld hl,(zs_done)
    ret

;@@ zs_front_get
;@deps zs_vars
; A = the name table shown: 0 the one at 0x1800, 1 the one at 0x1C00
zs_front_get:
    ld a,(zs_front)
    ret

;@@ zs_tile_at
;@deps zs_at
; A = pixel x, L = pixel y: A = the tile there in the view shown
zs_tile_at:
    ld c,a
    ld de,(zs_top)
    jp zs_at

;@@ zs_flags_at
;@deps zs_at
; A = pixel x, L = pixel y: A = the flags of the tile there in the view
; the next frame shows (atop)
zs_flags_at:
    ld c,a
    ld de,(zs_atop)
    call zs_at
    ld l,a
    ld h,zw_flags >> 8
    ld a,(hl)
    ret

;@@ zs_row_tile
;@deps zs_vars
; D = column, E = screen row: A = the map's tile there, in the view shown
zs_row_tile:
    ld a,e
    sub ZS_ROW0
    ld l,a
    ld h,0
    ld bc,(zs_top)
    add hl,bc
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
    ld e,d
    ld d,0
    add hl,de
    ld de,zs_map
    add hl,de
    ld a,(hl)
    ret

;@@ zs_span_v
;@deps zs_flags_at
; A = pixel x, D = y0, E = y1 (below y0: to the bottom): A = the flags
; of the rows of tiles from y0 to y1, or-ed
zs_span_v:
    ld c,a
    ld a,e
    cp d
    jr nc,.go
    ld e,255
.go:
    ld b,0
.l:
    push bc
    push de
    ld a,c
    ld l,d
    call zs_flags_at
    pop de
    pop bc
    or b
    ld b,a
    ld a,d
    and 0xF8
    add a,8
    jr c,.done
    ld d,a
    ld a,e
    cp d
    jr nc,.l
.done:
    ld a,b
    ret

;@@ zs_span_h
;@deps zs_flags_at
; A = pixel y, D = x0, E = x1 (left of x0: to the right edge): A = the
; flags of the columns of tiles from x0 to x1, or-ed
zs_span_h:
    ld c,a
    ld a,e
    cp d
    ld a,e
    jr nc,.x1
    ld a,255
.x1:
    rrca
    rrca
    rrca
    and 31
    ld e,a
    ld a,d
    rrca
    rrca
    rrca
    and 31
    ld d,a
    ld b,0
.l:
    push bc
    push de
    ld a,d
    add a,a
    add a,a
    add a,a
    ld l,c
    call zs_flags_at
    pop de
    pop bc
    or b
    ld b,a
    inc d
    ld a,e
    cp d
    jr nc,.l
    ld a,b
    ret

;@@ zs_progress
;@deps zs_vars
; HL = the rows the view has moved up the map since it was shown
zs_progress:
    ld hl,(zs_from)
    ld de,(zs_top)
    or a
    sbc hl,de
    ret

;@@ zs_remaining
;@deps zs_vars
; HL = the map's rows above the view (its first row's number)
zs_remaining:
    ld hl,(zs_top)
    ret

;@@ zs_atop_get
;@deps zs_vars
; HL = the first map row of the view the next frame shows
zs_atop_get:
    ld hl,(zs_atop)
    ret

;@@ zs_top_get
;@deps zs_vars
; HL = the first map row of the view shown (zs_atop is the next frame's:
; a row on from the step's completion; the actors that scroll with the
; view move with this one)
zs_top_get:
    ld hl,(zs_top)
    ret

;@@ zs_at_end
;@deps zs_vars
; A = 1 if the view is at the map's top and no step is pending, else 0
zs_at_end:
    ld hl,(zs_top)
    ld a,h
    or l
    ld a,0
    ret nz
    ld a,(zs_state)
    or a
    ld a,0
    ret nz
    inc a
    ret

; ---------------------------------------------------------------- vdp.*
; LIBRARY L24a: the MSX's VDP from the game's code, msxdsl's routines with
; the interrupts off around them (the BIOS's interrupt reads the status
; through the same port latch)

;@@ zt_vreg
;@deps rt_wrvdp
; C = a register, B = its value (and its BIOS copy)
zt_vreg:
    di
    call rt_wrvdp
    ei
    ret

;@@ zt_vpoke
;@deps rt_vpoke zt_r14_hl
; VRAM[HL] = E (the MSX2: R#14 for the address's top bits, then 0 again)
zt_vpoke:
    di
;@if MSX2
    call zt_r14_hl
    call rt_vpoke
    xor a
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
;@else
    call rt_vpoke
;@endif
    ei
    ret

;@@ zt_vpeek
;@deps rt_vpeek zt_r14_hl
; A = VRAM[HL] (the MSX2: R#14 for the address's top bits, then 0 again)
zt_vpeek:
    di
;@if MSX2
    call zt_r14_hl
    call rt_vpeek
    push af
    xor a
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    pop af
;@else
    call rt_vpeek
;@endif
    ei
    ret

;@@ zt_r14_hl
;@if MSX2
; R#14 = HL >> 14 (the VRAM's 16 KB block: the address's bits 14 and 15)
zt_r14_hl:
    ld a,h
    rlca
    rlca
    and 3
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ret
;@endif

;@@ zt_hmmv_col
; vdp.cmd.fill's colour: A = c -> the HMMV byte for the screen (8: c; else
; two pixels of c, screens 5 and 7)
zt_hmmv_col:
    ld b,a
    ld a,(SCRMOD)
    cp 8
    ld a,b
    ret z
    and 15
    ld b,a
    add a,a
    add a,a
    add a,a
    add a,a
    or b
    ret

;@@ zt_ei
; the interrupts back on (after the bitmap text's glyphs, which leave them
; off: msxdsl's callers wrap them in DI / EI)
zt_ei:
    ei
    ret

;@@ zt_vfill
;@deps rt_vfill
; HL = a VRAM address, E = a value, BC = how many
zt_vfill:
    di
    call rt_vfill
    ei
    ret

;@@ zt_vcopy
;@deps rt_vcopy
; HL = a ROM table, DE = a VRAM address, BC = how many bytes
zt_vcopy:
    di
    call rt_vcopy
    ei
    ret

;@@ zt_vcopy3
;@deps rt_vcopy3
; HL = a ROM table, DE = a VRAM address in bank 0, BC = how many bytes:
; into the three banks (T.load in one pattern bank: rt_vcopy3's)
zt_vcopy3:
    di
    call rt_vcopy3
    ei
    ret

;@@ zt_vblit
;@deps rt_vblit
; HL = a ROM table (rows of C bytes), DE = a VRAM address in a name table
; (rows of 32), C = width, B = height
zt_vblit:
    push hl
    ld l,c
    ld h,0
    ld (rv_blit_ss),hl
    ld hl,32
    ld (rv_blit_ds),hl
    pop hl
    di
    call rt_vblit
    ei
    ret

;@@ zt_after_go
; a screen's after N or BUTTON after M: go S (check.ml: its body the go
; alone): HL = N, DE = M, A = S, B = the button's bit (zt_in_cur's first
; byte); at frame N, or the button pressed from frame M on, zt_next = S
zt_after_go:
    ld c,a
    push de
    ld de,(g_zt_timer)
    or a
    sbc hl,de
    pop hl
    jr z,.go
    ex de,hl
    ld a,(zt_in_prev)
    cpl
    and b
    ld b,a
    ld a,(zt_in_cur)
    and b
    ret z
    sbc hl,de
    ret c
.go:
    ld a,c
    ld (g_zt_next),a
    ret

;@@ zt_vshow
;@deps rt_vdp_blank
; A = 0: the display off, else on
zt_vshow:
    di
    call rt_vdp_blank
    ei
    ret

;@@ zt_pal_color
;@deps rt_pal_color
; C = a palette entry, E = R << 4 | B, A = G (MSX2)
zt_pal_color:
    di
    call rt_pal_color
    ei
    ret

;@@ zs_auto_stop
; view.stop: the scroller's auto paused (g_zs_auto_off, the compiler's)
zs_auto_stop:
    ld a,1
    ld (g_zs_auto_off),a
    ret

;@@ zs_auto_go
; view.go: the scroller's auto running again
zs_auto_go:
    xor a
    ld (g_zs_auto_off),a
    ret

;@@ zt_bank_vars
;@ram rv_bank 1 1
; MegaROM code banks: the bank mapped in page 2 (1, the home's, at boot)
zt_bank_vars:

;@@ zw_busy
;@deps zw_show
; A = a room waiting for its upload (zw_pending): the tiles' animation
; waits for it (msxdsl's world.animate: `if self.pending: return`)
zw_busy:
    ld a,(zw_pending)
    ret

;@@ zt_cells_blank
;@deps zt_cells_rect
; cells_blank(c, r): the name a big cells actor leaves behind = the one at
; column D, row E of the name table now (a scroller's far field, stopped)
zt_cells_blank:
    ld l,e
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld e,d
    ld d,0
    add hl,de
    ld de,(NAMBAS)
    add hl,de
    di
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    and 0x3F
    out (VDP_CTRL),a
    nop
    nop
    in a,(VDP_DATA)
    ei
    ld (rv_cr_blank),a
    ret

;@@ zt_cells_rect
;@ram rv_cr 8
;@ram rv_cr_blank 1 32
; a big cells actor (LIBRARY L22, cells T size (w, h) smooth s): HL = its
; shifted sheet's table (w, rows, the block's bytes (2), then the blocks,
; rows of w tile numbers), A = the block (the frame and the shift), D, E =
; the column and row now, B, C = before (B 255: none; D 255: erase only).
; The old cells outside the new rectangle blank (rv_cr_blank: 32, or
; cells_blank's), then the new rows,
; one address set-up each; rows past 23 and columns past 31 left out.
; rv_cr: +0 the block, +2 row, +3 column, +4 old row, +5 old column, +6 w,
; +7 rows
zt_cells_rect:
    ld (rv_cr+2),de         ; +2 E (row), +3 D (column)
    ld (rv_cr+4),bc         ; +4 C, +5 B
    ld c,a                  ; C = the block
    ld a,(hl)
    ld (rv_cr+6),a
    inc hl
    ld a,(hl)
    ld (rv_cr+7),a
    inc hl
    ld e,(hl)
    inc hl
    ld d,(hl)               ; DE = a block's bytes
    inc hl
    inc c
    jr .b1
.b0:
    add hl,de
.b1:
    dec c
    jr nz,.b0
    ld (rv_cr),hl
; ---- the old rectangle's cells outside the new one: blank
    ld a,(rv_cr+5)
    inc a
    jr z,.draw
    ld a,(rv_cr+7)
    ld b,a                  ; B = rows
    ld a,(rv_cr+4)
    ld c,a                  ; C = the old row
.erow:
    push bc
    ld a,(rv_cr+2)
    ld e,a
    ld a,c
    sub e                   ; the old row - the new first row
    ld e,a
    ld a,(rv_cr+7)
    ld d,a
    ld a,e
    cp d
    jr c,.epart             ; among the new rows
    ld a,(rv_cr+5)
    ld e,a
    ld a,(rv_cr+6)
    ld d,a
    call .blank             ; the whole old row
    jr .enext
.epart:
    ld a,(rv_cr+5)
    ld e,a                  ; E = the old column
    ld a,(rv_cr+3)
    sub e                   ; the new column - the old
    jr z,.enext
    jr c,.eleft
    ld d,a                  ; moved right: the old columns before the new
    ld a,(rv_cr+6)
    cp d
    jr nc,.er
    ld d,a
.er:
    call .blank
    jr .enext
.eleft:
    neg                     ; moved left by A: the old columns past the new
    ld d,a
    ld a,(rv_cr+6)
    cp d
    jr c,.ea
    ld a,e
    ld hl,rv_cr+6
    add a,(hl)
    sub d
    ld e,a
    call .blank
    jr .enext
.ea:
    ld d,a                  ; all of them
    call .blank
.enext:
    pop bc
    inc c
    djnz .erow
; ---- the new rows
.draw:
    ld hl,(rv_cr)
    ld a,(rv_cr+7)
    ld b,a
    ld a,(rv_cr+2)
    ld c,a                  ; C = the row
.drow:
    push bc
    push hl
    ld a,c
    cp 24
    jr nc,.dskip
    ld a,(rv_cr+3)
    ld e,a
    cp 32
    jr nc,.dskip
    ld a,32
    sub e
    ld d,a                  ; the room to the right edge
    ld a,(rv_cr+6)
    cp d
    jr c,.d1
    ld a,d
.d1:
    ld d,a                  ; D = the columns written
    call .at
    pop hl
    push hl
    ld b,d
    ld c,VDP_DATA
.d2:
    outi
    nop
    jr nz,.d2
    ei
.dskip:
    pop hl
    ld a,(rv_cr+6)
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a                  ; the next row's tiles
    pop bc
    inc c
    djnz .drow
    ret
; ---- D blanks at row C, column E (clipped)
.blank:
    ld a,c
    cp 24
    ret nc
    ld a,e
    cp 32
    ret nc
    ld a,32
    sub e
    cp d
    jr nc,.k1
    ld d,a
.k1:
    call .at
    ld a,(rv_cr_blank)
.k2:
    out (VDP_DATA),a
    nop
    dec d
    jr nz,.k2
    ei
    ret
; ---- the name table's cell (column E, row C) for writing, interrupts
; off (HL, A lost)
.at:
    ld l,c
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld a,l
    add a,e
    ld l,a
    jr nc,.a1
    inc h
.a1:
    push de
    ld de,(NAMBAS)
    add hl,de
    pop de
    di
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    and 0x3F
    or 0x40
    out (VDP_CTRL),a
    ret
