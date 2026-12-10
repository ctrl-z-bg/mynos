; Scroller cells, axis x (LIBRARY L5): horizontal scrolling over the two
; name tables, msxdsl's HScroller (msxdsl/game/scroller.py, without the
; smooth maps) as routines. The map is the view's rows high and at least
; 32 columns wide, row-major (ZSX_W columns); the view is 32 columns from
; zsx_left. A step refills the table behind with the view one column
; further, whole rows at a time (the rows are contiguous in VRAM: one
; address set-up a frame, the source jumping by the map's width between
; rows), ZSX_RPF rows a frame, then the swap at the start of the next
; step, as the vertical scroller's (zs_vars, zs_names, zs_copy_hud).

;@@ zsx_vars
;@deps zs_vars
;@ram zsx_left 2
;@ram zsx_tleft 2
;@ram zsx_start 2
;@ram zsx_world_x 2
;@ram zsx_ahead_x 2
;@ram zsx_acol 2
;@ram zsx_tmax 1
;@ram zsx_shift 1
;@ram zsx_sub 1
;@ram zsx_tsub 1
;@ram zsx_off 1
; left: the map column at screen column 0; world_x = left * 8; the view
; the next frame shows: acol (ahead_x = acol * 8), tmax (its columns
; inside the map); shift: the pixels the scenery moves at the next frame
; (-8 / +8 on the frame step gives 1, else 0)
zsx_vars:

;@@ zsx_fill
;@deps zsx_vars
; B = rows: from the map at offset zs_src to the VRAM at zs_dst (29 T a
; byte, one address set-up; a smooth map's ~31, its row unrolled by 8:
; 42 before, 2026-12-05)
zsx_fill:
    ld hl,(zs_dst)
    di
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    and 0x3F
    or 0x40
    out (VDP_CTRL),a
    ld de,(zs_src)
    ld hl,zs_map
    add hl,de
;@if SMOOTH
    ld d,b                  ; a smooth map: each pair plus the shift's s * P
    ld a,(zsx_off)
    ld e,a
    ld c,VDP_DATA
.r: ld b,4                  ; 8 bytes a loop: 29 T between outs (30 at the loop)
.c:
    ld a,(hl)
    add a,e
    out (c),a
    inc hl
    ld a,(hl)
    add a,e
    out (c),a
    inc hl
    ld a,(hl)
    add a,e
    out (c),a
    inc hl
    ld a,(hl)
    add a,e
    out (c),a
    inc hl
    ld a,(hl)
    add a,e
    out (c),a
    inc hl
    ld a,(hl)
    add a,e
    out (c),a
    inc hl
    ld a,(hl)
    add a,e
    out (c),a
    inc hl
    ld a,(hl)
    add a,e
    out (c),a
    inc hl
    djnz .c
    push de
    ld de,ZSX_SKIP
    add hl,de
    pop de
    dec d
    jp nz,.r
;@else
    ld de,ZSX_SKIP
    ld a,b
    ld c,VDP_DATA
.r: ld b,32
.c: outi
    jp nz,.c
    add hl,de
    dec a
    jp nz,.r
;@endif
    ei
    ret

;@@ zsx_aim
;@deps zsx_vars
; HL = the map column the next frame shows: acol, ahead_x, tmax (BC kept)
zsx_aim:
    ld (zsx_acol),hl
    push hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld (zsx_ahead_x),hl
    pop de
    ld hl,ZSX_W1
    or a
    sbc hl,de
    ld a,h
    or a
    jr nz,.big
    ld a,l
    cp 33
    jr c,.ok
.big:
    ld a,32
.ok:
    ld (zsx_tmax),a
;@if SMOOTH
    push bc
    ld a,(zsx_tsub)         ; the step's pixels within the column
    ld e,a
    ld d,0
    ld hl,0
    ld b,ZSX_PX
.px: add hl,de
    djnz .px
    ld de,(zsx_ahead_x)
    add hl,de
    ld (zsx_ahead_x),hl
    pop bc
;@endif
    ret

;@@ zsx_show
;@deps zsx_vars zsx_fill zsx_aim zs_names
;@if ONEBANK
;@deps zs_onebank
;@endif
;@if FAR
;@deps zsx_far
;@endif
; HL = a map column: the view from it, in the first name table, shown
zsx_show:
;@if ONEBANK
    push hl
    call zs_onebank
    pop hl
;@endif
;@if SMOOTH
    xor a
    ld (zsx_sub),a
    ld (zsx_tsub),a
    ld (zsx_off),a
;@endif
    ld (zsx_left),hl
    ld (zsx_start),hl
    ld (zs_src),hl
    push hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld (zsx_world_x),hl
;@if FAR
    xor a                   ; the far layer at world_x, block 0
    call zsx_far
;@endif
    pop hl
    call zsx_aim
    xor a
    ld (zsx_shift),a
    ld (zs_front),a
    ld (zs_state),a
    call zs_names
    ld hl,0x1800 + ZSX_OFS0
    ld (zs_dst),hl
    ld b,ZSX_ROWS
    jp zsx_fill

;@@ zsx_far
;@deps zsx_vars
;@if FAR
; parallax (Scroller smooth … parallax T / d): HL = world_x, A = the block
; shown (zsx_off: sub * P). The far tile's pair with itself in that block
; (pattern ZSX_FARP + A) rolled by (world_x >> ZSX_FARK) & 7: its 8 rows
; from zsx_far_t, in the three thirds (one with a single bank: the second
; name table is in the others). ~1.1 kT.
zsx_far:
    ld e,a
    ld b,ZSX_FARK
    inc b
    jr .k1
.k0:
    srl h
    rr l
.k1:
    djnz .k0
    ld a,l
    and 7
    add a,a
    add a,a
    add a,a
    ld c,a                  ; C = the roll's rows in zsx_far_t
    ld a,e
    add a,ZSX_FARP
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl               ; HL = the pattern in the first third
;@if ONEBANK
    ld d,1
;@else
    ld d,3
;@endif
.third:
    di
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    or 0x40
    out (VDP_CTRL),a
    push hl
    ld hl,zsx_far_t
    ld a,c
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld b,8
.r:
    ld a,(hl)
    out (VDP_DATA),a
    inc hl
    djnz .r
    ei
    pop hl
    ld a,h
    add a,8                 ; the next third (+ 0x800)
    ld h,a
    dec d
    jr nz,.third
    ret
;@endif

;@@ zs_stage_vars
;@ram rv_sbank 1
; Scroller smooth … stages: the bank of the stage played (its data there;
; the trampolines to the scroller's routines map it)
zs_stage_vars:

;@@ zs_stage
;@deps zs_stage_vars
; view.stage(k): stage k (0 the first) from now on (then start or show)
zs_stage:
    add a,ZS_SBANK
    ld (rv_sbank),a
    ret

;@@ zsx_begin
;@deps zsx_show zw_tiles
; the tiles loaded, the view at the map's first column
zsx_begin:
    call zw_tiles
    ld hl,0
    jp zsx_show

;@@ zsx_step
;@deps zsx_vars zsx_fill zsx_aim zs_names zs_copy_hud
;@if FAR
;@deps zsx_far
;@endif
; A = dx (+1 right in the map, the terrain moves left; -1 left; 0 holds),
; first thing in a frame: A = 2 the view moved a column (the tables
; swapped), 1 the table behind complete (what is fixed to the ground
; moves now: zsx_shift), 0 otherwise
zsx_step:
    ld c,a
    xor a
    ld (zsx_shift),a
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
    ld hl,(zsx_tleft)
    ld (zsx_left),hl
    add hl,hl
    add hl,hl
    add hl,hl
;@if SMOOTH
    ld a,(zsx_tsub)
    ld (zsx_sub),a
    ld e,a
    ld d,0
    ld b,ZSX_PX
.wx: add hl,de
    djnz .wx
;@endif
    ld (zsx_world_x),hl
;@if FAR
    ld a,(zsx_off)          ; the far layer of the block now shown
    call zsx_far
;@endif
    xor a
    ld (zs_state),a
    pop bc
    ld b,2
.moving:
    ld a,c
    or a
    jp z,.ret
    ld hl,(zsx_left)
    jp p,.right
    ld a,h
    or l
;@if SMOOTH
    jr nz,.go
    ld a,(zsx_sub)          ; a smooth map: the first column's first step
    or a
    jp z,.stop
    jr .go
;@else
    jp z,.stop
    jr .go
;@endif
.right:
    ld de,ZSX_LAST
    or a
    sbc hl,de
;@if SMOOTH
    jr c,.go
    ld a,(zsx_sub)          ; the last column's last step
    cp ZSX_SMAX
    jp z,.stop
;@else
    jp nc,.stop
;@endif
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
;@if SMOOTH
    ; the next step: the sub-step on, a column on past the last (msxdsl)
    or a
    ld a,(zsx_sub)
    jp m,.back
    cp ZSX_SMAX
    jr z,.ncol
    inc a
    jr .tsub
.ncol:
    inc hl
    xor a
    jr .tsub
.back:
    or a
    jr nz,.bsub
    dec hl
    ld a,ZSX_SMAX + 1
.bsub:
    dec a
.tsub:
    ld (zsx_tsub),a
    ld e,a                  ; the patterns' offset: tsub * P
    xor a
    inc e
    jr .o1
.o0:
    add a,ZSX_P
.o1:
    dec e
    jr nz,.o0
    ld (zsx_off),a
;@else
    inc hl
    or a
    jp p,.t
    dec hl
    dec hl
;@endif
.t:
    ld (zsx_tleft),hl
    ld (zs_src),hl
    ld a,(zs_front)
    or a
    ld hl,ZS_NT1 + ZSX_OFS0
    jr z,.d
    ld hl,0x1800 + ZSX_OFS0
.d:
    ld (zs_dst),hl
    xor a
    ld (zs_done),a
    inc a
    ld (zs_state),a
.fill:
    ld a,(zs_done)
    ld e,a
    ld a,ZSX_ROWS
    sub e
    cp ZSX_RPF
    jr c,.n
    ld a,ZSX_RPF
.n:
    push bc
    ld e,a
    push de
    ld b,a
    call zsx_fill
    pop de
    ; src += n * W, dst += n * 32, done += n
    ld hl,(zs_src)
    ld bc,ZSX_W
    ld a,e
.mw:
    add hl,bc
    dec a
    jr nz,.mw
    ld (zs_src),hl
    ld l,e
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld bc,(zs_dst)
    add hl,bc
    ld (zs_dst),hl
    ld a,(zs_done)
    add a,e
    ld (zs_done),a
    pop bc
    cp ZSX_ROWS
    jp c,.ret
    ld a,2
    ld (zs_state),a
    ld hl,(zsx_tleft)
    call zsx_aim
    ld a,c
    or a
;@if SMOOTH
    ld a,-ZSX_PX
    jp p,.sh
    ld a,ZSX_PX
;@else
    ld a,-8
    jp p,.sh
    ld a,8
;@endif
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

;@@ zsx_col_tile
;@deps zsx_vars
; D = a screen column, E = a screen row of the view: A = the map's tile
; there, in the view shown
zsx_col_tile:
    ld a,e
    sub ZS_ROW0
    add a,a
    ld l,a
    ld h,0
    ld bc,zsx_rowaddr
    add hl,bc
    ld c,(hl)
    inc hl
    ld b,(hl)
    ld hl,(zsx_left)
    ld e,d
    ld d,0
    add hl,de
    add hl,bc
    ld a,(hl)
    ret

;@@ zsx_tile_at
;@deps zsx_vars
; A = pixel x, L = pixel y: A = the map's tile there, in the view shown
; (0 outside the view's rows)
zsx_tile_at:
    ld e,a
    ld a,l
    sub ZSX_TOP8
    cp ZSX_H8
    jr nc,.zero
    and 0xF8
    rrca
    rrca
    ld c,a
    ld b,0
    ld hl,zsx_rowaddr
    add hl,bc
    ld c,(hl)
    inc hl
    ld b,(hl)
    ld hl,(zsx_world_x)
    ld d,0
    add hl,de
    srl h
    rr l
    srl h
    rr l
    srl h
    rr l
    add hl,bc
    ld a,(hl)
    ret
.zero:
    xor a
    ret

;@@ zsx_flags_at
;@deps zsx_vars
;@if SMOOTH
;@deps zsx_phx
;@endif
; A = pixel x, L = pixel y: A = the flags of the tile there in the view
; the next frame shows (0 outside the view's rows, ~230 T)
zsx_flags_at:
;@if SMOOTH
    call zsx_phx
;@endif
    ld e,a
    ld a,l
    sub ZSX_TOP8
    cp ZSX_H8
    jr nc,.zero
    and 0xF8
    rrca
    rrca
    ld c,a
    ld b,0
    ld hl,zsx_rowaddr
    add hl,bc
    ld c,(hl)
    inc hl
    ld b,(hl)
    ld a,e
    rrca
    rrca
    rrca
    and 31
    ld hl,zsx_tmax
    cp (hl)
    jr c,.in
    ld a,(hl)
.in:
    ld hl,(zsx_acol)
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    add hl,bc
    ld l,(hl)
    ld h,zw_flags >> 8
    ld a,(hl)
    ret
.zero:
    xor a
    ret

;@@ zsx_span_v
;@deps zsx_vars
;@if SMOOTH
;@deps zsx_phx
;@endif
; A = pixel x, D = y0, E = y1 (screen pixels, inclusive; y1 < y0: to the
; view's bottom): A = the OR of the flags of the tiles of that column,
; as zsx_flags_at
zsx_span_v:
;@if SMOOTH
    call zsx_phx
;@endif
    push af
    ld a,d
    sub ZSX_TOP8
    ld c,a
    cp ZSX_H8
    jr nc,.zero
    ld a,e
    sub ZSX_TOP8
    cp c
    jr nc,.ok1
    ld a,255
.ok1:
    cp ZSX_H8
    jr c,.ok2
    ld a,ZSX_H8M1
.ok2:
    and 0xF8
    ld b,a
    ld a,c
    and 0xF8
    ld c,a
    ld a,b
    sub c
    rrca
    rrca
    rrca
    inc a
    ld b,a
    ld a,c
    rrca
    rrca
    ld c,a
    ld a,b
    ld b,0
    ld hl,zsx_rowaddr
    add hl,bc
    ld e,(hl)
    inc hl
    ld d,(hl)
    ld b,a
    pop af
    rrca
    rrca
    rrca
    and 31
    ld hl,zsx_tmax
    cp (hl)
    jr c,.in
    ld a,(hl)
.in:
    ld hl,(zsx_acol)
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    add hl,de
    ld c,0
    ld de,ZSX_W
.row:
    ld a,(hl)
    push hl
    ld l,a
    ld h,zw_flags >> 8
    ld a,(hl)
    or c
    ld c,a
    pop hl
    add hl,de
    djnz .row
    ld a,c
    ret
.zero:
    pop af
    xor a
    ret

;@@ zsx_span_h
;@deps zsx_vars
;@if SMOOTH
;@deps zsx_phx
;@endif
; D = x0, E = x1 (screen pixels, inclusive; x1 < x0: to the right edge),
; A = pixel y: A = the OR of the flags of the tiles of that row
zsx_span_h:
;@if SMOOTH
    push af
    ld a,d
    call zsx_phx
    ld d,a
    ld a,e
    call zsx_phx
    ld e,a
    pop af
;@endif
    sub ZSX_TOP8
    cp ZSX_H8
    jr nc,.zero
    and 0xF8
    rrca
    rrca
    ld c,a
    ld b,0
    ld hl,zsx_rowaddr
    add hl,bc
    ld c,(hl)
    inc hl
    ld b,(hl)
    push bc
    ld a,d
    cp e
    jr c,.ok
    jr z,.ok
    ld e,255
.ok:
    ld a,e
    rrca
    rrca
    rrca
    and 31
    ld c,a
    ld a,d
    rrca
    rrca
    rrca
    and 31
    ld b,a
    ld hl,zsx_tmax
    ld a,c
    cp (hl)
    jr c,.in1
    ld a,(hl)
.in1:
    ld c,a
    ld a,b
    cp (hl)
    jr c,.in0
    ld a,(hl)
.in0:
    ld b,a
    ld a,c
    sub b
    inc a
    ld c,a
    ld a,b
    ld hl,(zsx_acol)
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    pop de
    add hl,de
    ld b,c
    ld c,0
    ld d,zw_flags >> 8
.col:
    ld e,(hl)
    ld a,(de)
    or c
    ld c,a
    inc hl
    djnz .col
    ld a,c
    ret
.zero:
    xor a
    ret

;@@ zsx_left_get
;@deps zsx_vars
; HL = the map column at screen column 0
zsx_left_get:
    ld hl,(zsx_left)
    ret

;@@ zsx_world_x_get
;@deps zsx_vars
; HL = the view's first pixel column in the map
zsx_world_x_get:
    ld hl,(zsx_world_x)
    ret

;@@ zsx_shift_get
;@deps zsx_vars
; A = the pixels the scenery moves at the next frame (-8, 0, 8)
zsx_shift_get:
    ld a,(zsx_shift)
    ret

;@@ zsx_progress
;@deps zsx_vars
; HL = map columns the view has moved right since zsx_show
zsx_progress:
    ld hl,(zsx_left)
    ld de,(zsx_start)
    or a
    sbc hl,de
    ret

;@@ zsx_remaining
;@deps zsx_vars
; HL = map columns right of the view (to the map's end)
zsx_remaining:
    ld de,(zsx_left)
    ld hl,ZSX_LAST
    or a
    sbc hl,de
    ret

;@@ zsx_at_end
;@deps zsx_vars
; A = 1 when the view is at the map's last column, else 0
zsx_at_end:
    ld hl,(zsx_left)
    ld de,ZSX_LAST
    or a
    sbc hl,de
    ld a,0
    ret c
;@if SMOOTH
    ld a,(zsx_sub)          ; and its last step
    cp ZSX_SMAX
    ld a,0
    ret nz
;@endif
    inc a
    ret

;@@ zsx_phx
;@deps zsx_vars
; a smooth map: A = a screen pixel x of the next frame's view, plus the
; view's pixels within its first column (ahead_x & 7; at most 255)
zsx_phx:
    push bc
    ld b,a
    ld a,(zsx_ahead_x)
    and 7
    add a,b
    jr nc,.ok
    ld a,255
.ok:
    pop bc
    ret

;@@ zsx_ahead_x_get
;@deps zsx_vars
; HL = the next frame's view's world pixel x (its screen pixel 0)
zsx_ahead_x_get:
    ld hl,(zsx_ahead_x)
    ret

;@@ zsx_phase_get
;@deps zsx_vars
; A = the next frame's view's pixels within its first column (ahead_x &
; 7): a tile's left edge on the screen is at 8k - A (a smooth map's)
zsx_phase_get:
    ld a,(zsx_ahead_x)
    and 7
    ret

;@@ zsx_sub_get
;@deps zsx_vars
; A = the view's step within its first column (0 .. steps - 1)
zsx_sub_get:
    ld a,(zsx_sub)
    ret
