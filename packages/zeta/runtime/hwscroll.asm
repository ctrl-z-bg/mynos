; Scroller hardware (LIBRARY L7): the MSX2's pixel-smooth vertical scroll
; with R#23 (screen 4), msxdsl's HWScroller (msxdsl/game/scroller.py)
; written as routines. R#23 scrolls a space of 256 lines, 32 name rows:
; the playfield is a ring of 32 map rows in a name table of its own
; (ZH_RING, VRAM page ZH_RPAGE): map row m in ring row m & 31, so a step
; of 8 pixels rewrites one 32-byte row, the one about to enter. Rows
; 24..31 of a pattern mode read the fourth third of the pattern and
; colour tables, so zh_show puts the screen in one pattern bank (R#3/R#4
; masks). The HUD rows stay in the normal name table (NAMBAS): zh_vblank
; (in the frame interrupt) shows it unscrolled with the sprites off, and
; zh_split (the line interrupt, ZH_SPLIT) switches R#2 to the ring, R#23
; to the scroll and the sprites on in the horizontal blanking before the
; playfield's first line; with bottom HUD rows a second split puts the
; HUD table back. The equates (ZH_*) come from the compiler, the timing
; constants as msxdsl measured them on five machines.

;@@ zh_vars
;@ram zh_world_y 2
;@ram zh_top 2
;@ram zh_sub 1
;@ram zh_vs 1
;@ram zh_active 1
;@ram zh_from 2
;@ram zh_spl 1 2
; world_y: the map's pixel line at the view's first line; top = world_y
; >> 3, sub = world_y & 7; vs: R#23; spl: the split due (0 the top one,
; 1 the bottom one, 2 none)
zh_vars:

;@@ zh_road_vars
;@ram zr_ring 1024
; a road (msxdsl's RoadScroller hardware): the ring's 32 rows in RAM too
; (tile_at, flags_at read them), made by the game's row proc
zh_road_vars:

;@@ zh_put_row
;@deps zh_vars
;@if ROAD
;@deps zh_road_vars
;@endif
; HL = a map row m: into ring row m & 31 (R#14 = the ring's page, 32 bytes
; at 18 T with outi, the program's page back), in two halves with the
; interrupts off (~450 T each: a split is not held back). A road: the row
; proc makes row m in its buffer, copied into the RAM ring first
zh_put_row:
    if ZH_ROAD
    push hl
    ld (zh_rowarg),hl
    call zh_rowproc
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
    push hl
    ld de,zr_ring
    add hl,de
    ex de,hl
    ld hl,zh_buf
    ld bc,32
    ldir
    pop hl
    ld d,h
    ld e,l
    ld bc,zr_ring
    add hl,bc
    ex de,hl
    ld bc,ZH_RINGOFS
    add hl,bc
    ex de,hl
    else
    ld a,l
    and 31
    ld e,a
    ld d,0
    ex de,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld bc,ZH_RINGOFS
    add hl,bc
    ex de,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld bc,zs_map
    add hl,bc
    endif
    dup 2
    di
    ld a,ZH_RPAGE
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld a,e
    out (VDP_CTRL),a
    ld a,d
    and 0x3F
    or 0x40
    out (VDP_CTRL),a
    ld c,VDP_DATA
    dup 16
    outi
    edup
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ei
    ld a,e
    add a,16
    ld e,a
    edup
    ret

;@@ zh_show
;@deps zh_vars zh_put_row rt_wrvdp
;@ram zh_shn 1
;@ram zh_shc 1
; HL = the map row at the view's top, A = rows a frame (0: all in one
; call): the ring filled around it (~35 kT: in an enter, the display
; off), a frame's wait after every A rows (msxdsl's show_rows, a restart
; in a few dark frames instead of an overrun), one pattern bank, the
; scroll active
zh_show:
    ld (zh_shn),a
    xor a
    ld (zh_shc),a
    ld (zh_top),hl
    push hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld (zh_world_y),hl
    ld (zh_from),hl
    ld a,l
    sub ZH_PX0
    ld (zh_vs),a
    xor a
    ld (zh_sub),a
    pop hl
    ; first = top - 1 (0 at the top), last = top + ROWS (HEIGHT - 1 at most)
    ld a,h
    or l
    jr z,.first
    dec hl
.first:
    ld de,(zh_top)
    ex de,hl
    ld bc,ZH_ROWS
    add hl,bc
    ld bc,ZH_HEIGHT - 1
    or a
    sbc hl,bc
    jr c,.inmap
    ld hl,0
.inmap:
    add hl,bc
    ; DE = m, HL = last
.row:
    push hl
    push de
    ex de,hl
    call zh_put_row
    ld a,(zh_shn)           ; every zh_shn rows a frame's wait
    or a
    jr z,.nw
    ld hl,zh_shc
    inc (hl)
    cp (hl)
    jr nz,.nw
    ld (hl),0
    ld a,(sys_frame)
.w: ld hl,sys_frame
    cp (hl)
    jr z,.w
.nw:
    pop de
    pop hl
    inc de
    ld a,h
    cp d
    jr nz,.next
    ld a,l
    cp e
.next:
    jr nc,.row
    ld a,(RG3SAV)
    and 0x9F
    ld b,a
    ld c,3
    call rt_wrvdp
    ld a,(RG4SAV)
    and 0xFC
    ld b,a
    ld c,4
    call rt_wrvdp
    ld a,1
    ld (zh_active),a
    ret

;@@ zh_start
;@deps zh_show
;@if ROAD
;@deps zh_tiles
;@else
;@deps zw_tiles
;@endif
; the tiles loaded, the view at the map's bottom (it scrolls up the map)
zh_start:
;@if ROAD
    call zh_tiles           ; a road's sheet: its own tables
;@else
    call zw_tiles
;@endif
    ld hl,ZH_HEIGHT - ZH_ROWS
    xor a                   ; all at once
    jp zh_show

;@@ zh_tiles
;@deps zh_vars
; the scroller's tiles (its data, in its bank): the patterns from its
; sheet's first tile (VRAM ZW_TBASE * 8: 0 for a sheet at 0), the colours
; at 0x2000 on, one pattern bank (the view's R#3/R#4 show one)
zh_tiles:
    ld hl,zw_tile_pat
    ld de,ZW_TBASE * 8
    call .copy
    ld hl,zw_tile_col
    ld de,0x2000 + ZW_TBASE * 8
.copy:
    di
    xor a
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld a,e
    out (VDP_CTRL),a
    ld a,d
    or 0x40
    out (VDP_CTRL),a
    ld bc,zw_tile_len
.l: ld a,(hl)
    out (VDP_DATA),a
    inc hl
    dec bc
    ld a,b
    or c
    jr nz,.l
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ei
    ret

;@@ zh_off
;@deps zh_vars
; a scene's enter, in a game of two scrollers: this one's frame and line
; interrupt halves stop (its scene's show turns them on again)
zh_off:
    xor a
    ld (zh_active),a
    ld a,2
    ld (zh_spl),a
    ret

;@@ zh_leave
;@deps zh_vars zh_hide
; a screen's enter (the title, not one kept over the play): the scroller
; shown, hidden (its scene's start or show turns it on again)
zh_leave:
    ld a,(zh_active)
    or a
    ret z
    jp zh_hide

;@@ zh_hide
;@deps zh_vars rt_wrvdp rt_vscroll
; the scroll stopped: the normal name table everywhere, unscrolled, three
; pattern banks, the sprites on
zh_hide:
    xor a
    ld (zh_active),a
    ld a,2
    ld (zh_spl),a
    ld a,(RG8SAV)
    ld b,a
    ld c,8
    call rt_wrvdp
    ld a,(RG3SAV)
    or 0x60
    ld b,a
    ld c,3
    call rt_wrvdp
    ld a,(RG4SAV)
    or 0x03
    ld b,a
    ld c,4
    call rt_wrvdp
    xor a
    call rt_vscroll
    ld a,(NAMBAS+1)
    rrca
    rrca
    and 0x3F
    ld b,a
    ld c,2
    jp rt_wrvdp

;@@ zh_step
;@deps zh_vars zh_put_row
; A = dy (-8..8 pixels; < 0 up the map): A = 0 not moved (the map's end),
; 1 moved, 2 moved and a new map row is the top one
zh_step:
    or a
    ret z
    ld hl,(zh_world_y)
    ld de,(zh_top)
    push de
    jp p,.down
    neg
    ld c,a
    ld a,h
    or l
    jr z,.none
    ld b,0
    or a
    sbc hl,bc
    jr nc,.set
    ld hl,0
    jr .set
.down:
    ld c,a
    ld de,ZH_LASTPX
    or a
    sbc hl,de
    add hl,de
    jr nc,.none
    ld b,0
    add hl,bc
    or a
    sbc hl,de
    add hl,de
    jr c,.set
    ex de,hl
.set:
    ld (zh_world_y),hl
    ld a,l
    and 7
    ld (zh_sub),a
    ld a,l
    sub ZH_PX0
    ld (zh_vs),a
    srl h
    rr l
    srl h
    rr l
    srl h
    rr l
    ld (zh_top),hl
    pop de
    ; HL = the new top, DE = the old one
    or a
    sbc hl,de
    jr nz,.row
    ld a,1
    ret
.row:
    jr nc,.below
    ; up the map: the row above the view (top - 1), if there is one
    ld hl,(zh_top)
    ld a,h
    or l
    jr z,.two
    dec hl
    call zh_put_row
    jr .two
.below:
    ; down the map: the row under the view (top + ROWS), inside the map
    ld hl,(zh_top)
    ld bc,ZH_ROWS
    add hl,bc
    ld bc,ZH_HEIGHT
    or a
    sbc hl,bc
    add hl,bc
    call c,zh_put_row
.two:
    ld a,2
    ret
.none:
    pop de
    xor a
    ret

;@@ zh_vblank
;@deps zh_vars rt_v9938_vars
; the frame interrupt, before the sprites' flush: this frame's scroll for
; the sprites (rv_vscroll); with top HUD rows the HUD table shown
; unscrolled with the sprites off until the top split, else the ring
; scrolled and the sprites on now (R#19 armed for the bottom split)
zh_vblank:
    ld a,(zh_active)
    or a
    ret z
    if ZH_TOPHUD
    ld a,(zh_vs)
    ld (rv_vscroll),a
    ld c,VDP_CTRL
    ld a,ZH_ET
    out (c),a
    ld a,0x93
    out (c),a
    xor a
    out (c),a
    ld a,0x97
    out (c),a
    ld a,(NAMBAS+1)
    rrca
    rrca
    and 0x3F
    out (c),a
    ld a,0x82
    out (c),a
    ld a,(RG8SAV)
    or 2
    out (c),a
    ld a,0x88
    out (c),a
    ld a,1
    out (c),a
    ld a,0x8F
    out (c),a
    in a,(c)
    xor a
    ld (zh_spl),a
    out (c),a
    ld a,0x8F
    out (c),a
    else
    ld a,(zh_vs)
    ld (rv_vscroll),a
    ld c,VDP_CTRL
    ld l,a
    if ZH_BOTHUD
    add a,ZH_EB
    out (c),a
    ld a,0x93
    out (c),a
    endif
    out (c),l
    ld a,0x97
    out (c),a
    ld a,ZH_R2
    out (c),a
    ld a,0x82
    out (c),a
    ld a,(RG8SAV)
    out (c),a
    ld a,0x88
    out (c),a
    if ZH_BOTHUD
    ld a,1
    ld (zh_spl),a
    out (c),a
    ld a,0x8F
    out (c),a
    in a,(c)
    xor a
    out (c),a
    ld a,0x8F
    out (c),a
    endif
    endif
    ret

;@@ zh_split
;@deps zh_vars rt_v9938_vars
; the line interrupt (ZH_SPLIT): zh_spl says which split is due. Each
; comes 5 lines early, re-arms R#19 for the end of the line two above its
; own, polls S#1's FH there, waits a fixed delay and writes in the
; horizontal blanking before its line. Top: R#23 = vs, R#2 = the ring
; (port 0x9B, R#17 = 2), the sprites on, R#19 = the bottom split's
; interrupt + vs. Bottom: R#2 = the HUD table, R#23 = 0, the sprites off.
zh_split:
    ld a,(zh_spl)
    if ZH_TOPHUD
    or a
    jp z,.top
    endif
    if ZH_BOTHUD
    cp 1
    jp z,.bot
    endif
    ret
    if ZH_TOPHUD
.top:
    ld c,VDP_CTRL
    ld a,ZH_XT
    out (c),a
    ld a,0x93
    out (c),a
    ld a,1
    out (c),a
    ld a,0x8F
    out (c),a
    ld b,ZH_NPOLL
.p:
    dup 8
    in a,(0x99)
    rra
    jp c,.go
    edup
    djnz .p
.go:
    ld a,0x82
    out (c),a
    ld a,0x80 + 17
    out (c),a
    ld a,(rv_vscroll)
    ld l,a
    ld h,0x97
    ld d,ZH_R2
    ld b,ZH_DTB
    djnz $
    dup ZH_DT5
    nop
    edup
    dup ZH_DT8
    or 0
    edup
    out (c),l
    out (c),h
    ld a,d
    out (0x9B),a
    ld a,ZH_R19T
    add a,l
    out (c),a
    ld a,0x93
    out (c),a
    in a,(0x99)
    xor a
    out (c),a
    ld a,0x8F
    out (c),a
    ld a,(RG8SAV)
    out (c),a
    ld a,0x88
    out (c),a
    ld a,ZH_NEXT
    ld (zh_spl),a
    ret
    endif
    if ZH_BOTHUD
.bot:
    ld c,VDP_CTRL
    ld a,(rv_vscroll)
    add a,ZH_XB
    out (c),a
    ld a,0x93
    out (c),a
    ld a,1
    out (c),a
    ld a,0x8F
    out (c),a
    ld b,ZH_NPOLL
.q:
    dup 8
    in a,(0x99)
    rra
    jp c,.gq
    edup
    djnz .q
.gq:
    ld a,0x82
    out (c),a
    ld a,0x80 + 17
    out (c),a
    ld a,(NAMBAS+1)
    rrca
    rrca
    and 0x3F
    ld d,a
    ld hl,0x9700
    ld b,ZH_DBB
    djnz $
    dup ZH_DB5
    nop
    edup
    dup ZH_DB8
    or 0
    edup
    ld a,d
    out (0x9B),a
    out (c),l
    out (c),h
    ld a,ZH_ET
    out (c),a
    ld a,0x93
    out (c),a
    in a,(0x99)
    xor a
    out (c),a
    ld a,0x8F
    out (c),a
    ld a,(RG8SAV)
    or 2
    out (c),a
    ld a,0x88
    out (c),a
    ld a,2
    ld (zh_spl),a
    ret
    endif

;@@ zh_cell
;@deps zh_vars
;@if ROAD
;@deps zh_road_vars
;@endif
; A = pixel x, L = pixel y of the playfield: HL = the map's cell there
; (zs_map + ((world_y + y - PX0) >> 3) * 32 + x >> 3)
zh_cell:
    ld c,a
    ld a,l
    sub ZH_PX0
    ld e,a
    ld d,0
    ld hl,(zh_world_y)
    add hl,de
    ld a,l
    and 0xF8
    ld l,a
    if ZH_ROAD
    ld h,0                  ; the ring's row: (row & 31) * 32
    endif
    add hl,hl
    add hl,hl
    ld a,c
    rrca
    rrca
    rrca
    and 31
    or l
    ld l,a
    if ZH_ROAD
    ld de,zr_ring
    else
    ld de,zs_map
    endif
    add hl,de
    ret

;@@ zh_tile_at
;@deps zh_cell
; A = pixel x, L = pixel y: A = the map's tile there
zh_tile_at:
    call zh_cell
    ld a,(hl)
    ret

;@@ zh_flags_at
;@deps zh_cell
; A = pixel x, L = pixel y: A = the flags of the tile there (0 outside
; the playfield's lines)
zh_flags_at:
    ld c,a
    ld a,l
    sub ZH_PX0
    cp ZH_H8
    jr nc,.out
    ld a,c
    call zh_cell
    ld l,(hl)
    ld h,zw_flags >> 8
    ld a,(hl)
    ret
.out:
    xor a
    ret

;@@ zh_vaddr
;@deps zh_vars
; D = column, E = screen row: HL = the ring's address there (VRAM page
; ZH_RPAGE: ZH_RINGOFS + ((top + row - ROW0) & 31) * 32 + column)
zh_vaddr:
    ld a,e
    sub ZH_ROW0
    ld hl,(zh_top)
    add a,l
    and 31
    ld l,a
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
    ld bc,ZH_RINGOFS
    add hl,bc
    ret

;@@ zh_poke
;@deps zh_vaddr
; D = column, E = screen row, A = a tile: into the ring
zh_poke:
    push af
    call zh_vaddr
    pop bc
    di
    ld a,ZH_RPAGE
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    and 0x3F
    or 0x40
    out (VDP_CTRL),a
    ld a,b
    out (VDP_DATA),a
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ei
    ret

;@@ zh_put
;@deps zh_vaddr
; HL = bytes in ROM, D = column, E = screen row, B = their count: into the
; ring (a message, a picture's row)
zh_put:
    push hl
    push bc
    call zh_vaddr
    pop bc
    pop de
    ex de,hl
    di
    ld a,ZH_RPAGE
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld a,e
    out (VDP_CTRL),a
    ld a,d
    and 0x3F
    or 0x40
    out (VDP_CTRL),a
    ld c,VDP_DATA
.b: outi
    jp nz,.b
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ei
    ret

;@@ zh_refresh
;@deps zh_put_row
; E = a screen row, B = rows: those ring rows rewritten from the map
zh_refresh:
    ld a,b
    or a
    ret z
.row:
    push bc
    push de
    ld a,e
    sub ZH_ROW0
    ld l,a
    ld h,0
    ld de,(zh_top)
    add hl,de
    call zh_put_row
    pop de
    inc e
    pop bc
    djnz .row
    ret

;@@ zh_progress
;@deps zh_vars
; HL = whole map rows the view has moved up the map since zh_show
zh_progress:
    ld hl,(zh_from)
    ld de,(zh_world_y)
    or a
    sbc hl,de
    srl h
    rr l
    srl h
    rr l
    srl h
    rr l
    ret

;@@ zh_remaining
;@deps zh_vars
; HL = whole map rows above the view (the map's end: world_y 0)
zh_remaining:
    ld hl,(zh_top)
    ret

;@@ zh_at_end
;@deps zh_vars
; A = 1 at the map's end (world_y 0), else 0
zh_at_end:
    ld hl,(zh_world_y)
    ld a,h
    or l
    ld a,1
    ret z
    xor a
    ret

;@@ zh_sub_get
;@deps zh_vars
; A = the pixel line inside the top map row (world_y & 7)
zh_sub_get:
    ld a,(zh_sub)
    ret

;@@ zh_text
;@deps zh_vaddr
; HL = a string (0 ends it), D = column, E = screen row: into the ring (a
; message over the playfield; zh_refresh takes it away)
zh_text:
    push hl
    call zh_vaddr
    pop de
    di
    ld a,ZH_RPAGE
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    and 0x3F
    or 0x40
    out (VDP_CTRL),a
.c: ld a,(de)
    or a
    jr z,.e
    out (VDP_DATA),a
    inc de
    jr .c
.e: ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ei
    ret

;@@ zh_screen_y
;@deps zh_vars
; HL = a world line (the map's pixel line): A = its screen y for a 16-line
; figure: PX0.. on the view (a figure partly above its top keeps the
; wrapped y, drawn in its visible part), 215 (GONE) more than a screen
; above the view, 214 (OFF) anywhere else; both hide the sprite
zh_screen_y:
    ld de,(zh_world_y)
    or a
    sbc hl,de
    ld de,ZH_H8
    or a
    sbc hl,de
    add hl,de
    jr c,.on
    ld de,0xFFF1
    or a
    sbc hl,de
    add hl,de
    jr nc,.on
    bit 7,h
    jr z,.off
    ld de,0x10000 - ZH_H8
    or a
    sbc hl,de
    add hl,de
    jr nc,.off
    ld a,215
    ret
.off:
    ld a,214
    ret
.on:
    ld a,l
    add a,ZH_PX0
    ret

;@@ zh_world_line
;@deps zh_vars
; A = a screen y: HL = its world line (zh_screen_y's inverse)
zh_world_line:
    ld hl,(zh_world_y)
    ld e,a
    ld d,0
    add hl,de
    ld de,ZH_PX0
    or a
    sbc hl,de
    ret

;@@ zh_span_v
;@deps zh_flags_at
;@ram zh_spor 1
; A = pixel x, D = y0, E = y1 (screen pixels, inclusive): A = the OR of the
; flags of the tiles of that column from y0's to y1's, as zh_flags_at (a
; tile every 8 lines from y0, then y1's: every row between is met)
zh_span_v:
    ld b,a
    xor a
    ld (zh_spor),a
.l: push bc
    push de
    ld a,b
    ld l,d
    call zh_flags_at
    ld hl,zh_spor
    or (hl)
    ld (hl),a
    pop de
    pop bc
    ld a,d
    add a,8
    jr c,.last
    ld d,a
    cp e
    jr c,.l
.last:
    ld a,b
    ld l,e
    call zh_flags_at
    ld hl,zh_spor
    or (hl)
    ret

;@@ zh_span_h
;@deps zh_flags_at
;@ram zh_spor 1
; D = x0, E = x1 (screen pixels, inclusive), A = pixel y: A = the OR of the
; flags of the tiles of that row from x0's to x1's
zh_span_h:
    ld b,a
    xor a
    ld (zh_spor),a
.l: push bc
    push de
    ld a,d
    ld l,b
    call zh_flags_at
    ld hl,zh_spor
    or (hl)
    ld (hl),a
    pop de
    pop bc
    ld a,d
    add a,8
    jr c,.last
    ld d,a
    cp e
    jr c,.l
.last:
    ld a,e
    ld l,b
    call zh_flags_at
    ld hl,zh_spor
    or (hl)
    ret

;@@ zh_world_y_get
;@deps zh_vars
; HL = the view's first line in the map (world_y)
zh_world_y_get:
    ld hl,(zh_world_y)
    ret

;@@ zh_top_get
;@deps zh_vars
; HL = the map row at the view's top
zh_top_get:
    ld hl,(zh_top)
    ret
