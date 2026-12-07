; zxbeam.asm: Zeta's masked sprites on the Spectrum's single screen
; (sprites masked, mynos-3rsx.53.3.2): the flush of the display list
; timed against the beam, so that no sprite is ever seen half drawn.
;
; The sprites of the last frame (old) and of this one (new), each kept
; as its info (its lines, its top line's screen address, its pairs, its
; bytes, its costs), sorted by their top lines, are taken in that order
; in clusters: a sprite joins the cluster when its first line is not
; below the cluster's last (the clusters' lines never overlap). A
; cluster's work: its old sprites' bytes drawn again from the map
; (zx_map and the glyph pages; the sprites never touch the attributes),
; then its new sprites drawn masked (the screen ANDed with the mask, ORed
; with the image), so that overlapping sprites come out right.
;
; The flush begins right after the frame interrupt (the loop's wait, then
; the flush, then the step), its clock (zbm_now, in units of 8 T-states)
; set to ZBM_T0 and advanced by the estimated costs. A cluster is done
; when its work ends before the beam reaches its first line (ahead), or
; when the beam has passed its last (behind); else it is put off to the
; start of the next flush, the beam then far above it (its sprites a
; frame late, never torn).
;
; The data (gen.ml, sprites masked): spr_zm_desc, each frame's 4 shifts
; (x & 6) of 8 bytes: where its pairs are, the first byte (0-2) and how
; many (1-3), the box's first row and rows - 1 (255: empty), the
; drawing's cost and the erase's first row's (units of 16 T); the box the
; mask's (the image with its holes filled, grown by a pixel); the pairs
; (mask, image) row by row, left to right on the box's even rows, right
; to left on its odd ones (the drawing goes down in a zigzag, its column
; never reset).
;
; Equates from the compiler: ZBM_T0 (the clock at the flush's start),
; ZBM_S0 (the beam at the picture's first line), ZBM_RU (a character
; row: 8 lines), ZBM_MARGIN (and a 16th of the time gone: zbm_margin);
; all in units of 8 T-states. 16 sprites at most; a sprite past the
; right edge is clipped there (zbm_d21, zbm_d31, zbm_d32: the pairs beyond
; it popped and left), one past the bottom cut at line 191.

;@@ zbm_vars
;@ram zbm_now 2
;@ram zbm_sp 2
;@ram zbm_new 2
;@ram zbm_old 2
;@ram zbm_a 352
;@ram zbm_b 352
;@ram zbm_nd 1
;@ram zbm_dq 160
; a buffer (zbm_a, zbm_b: the new one this frame's, the old one the
; last's): its sprites (1), their order by top line (16 pairs: top,
; index), their bottom lines (16), their drawings' costs (16), their
; erases' (16; units of 16 T-states), from 96 their infos (16 x 16: top
; line, bottom line, the top line's screen address at the first column
; (L, H), the pairs, the bytes, the first column). zbm_dq: the clusters that waited (10 bytes each: the
; old sprites' first pair and count, the new ones', the cluster's first
; and last lines, its cost)
ZBM_BOT equ 33
ZBM_DCO equ 49
ZBM_ECO equ 65
ZBM_INF equ 96
; the costs, units of 8 T-states (measured with tmp/zx/beamcal.ml)
ZBM_ONE0 equ 40                 ; a sprite of the display list not seen (zbm_one)
ZBM_ONE equ 205                 ; a sprite's info (zbm_one), when seen
ZBM_MOVE equ 15                 ; a sprite moved on in the order
ZBM_ITEM equ 92                 ; a sprite taken into a cluster (zbm_cluster)
ZBM_CL equ 100                  ; a cluster's decision (zbm_cluster), done or not
ZBM_OFF equ 40                  ; a cluster put off (its record kept)
ZBM_PEND equ 30                 ; a cluster put off, done in the next flush
zbm_vars:
; the beam at each character row's first line (S0 + RU row), then at a
; line of a row (lines x RU / 8)
zbm_srow:
    dw ZBM_S0, ZBM_S0+ZBM_RU, ZBM_S0+2*ZBM_RU, ZBM_S0+3*ZBM_RU, ZBM_S0+4*ZBM_RU, ZBM_S0+5*ZBM_RU
    dw ZBM_S0+6*ZBM_RU, ZBM_S0+7*ZBM_RU, ZBM_S0+8*ZBM_RU, ZBM_S0+9*ZBM_RU, ZBM_S0+10*ZBM_RU, ZBM_S0+11*ZBM_RU
    dw ZBM_S0+12*ZBM_RU, ZBM_S0+13*ZBM_RU, ZBM_S0+14*ZBM_RU, ZBM_S0+15*ZBM_RU, ZBM_S0+16*ZBM_RU, ZBM_S0+17*ZBM_RU
    dw ZBM_S0+18*ZBM_RU, ZBM_S0+19*ZBM_RU, ZBM_S0+20*ZBM_RU, ZBM_S0+21*ZBM_RU, ZBM_S0+22*ZBM_RU, ZBM_S0+23*ZBM_RU
    dw ZBM_S0+24*ZBM_RU
zbm_sline:
    db 0, ZBM_RU/8, 2*ZBM_RU/8, 3*ZBM_RU/8, 4*ZBM_RU/8, 5*ZBM_RU/8, 6*ZBM_RU/8, 7*ZBM_RU/8

;@@ zbm_margin
;@deps zbm_vars
; DE = the clock's margin: ZBM_MARGIN and a 16th of the time gone (its
; error grows with it); HL kept
zbm_margin:
    push hl
    ld hl,(zbm_now)
    srl h
    rr l
    srl h
    rr l
    srl h
    rr l
    srl h
    rr l
    ld de,ZBM_MARGIN
    add hl,de
    ex de,hl
    pop hl
    ret

;@@ zbm_beam
;@deps zbm_vars
; A = a line (0-192): HL = the beam's time at its start (units of 8 T)
zbm_beam:
    ld e,a
    rrca
    rrca
    and 0x3E
    ld l,a
    ld h,0
    push de
    ld de,zbm_srow
    add hl,de
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    pop de
    ld a,e
    and 7
    ld e,a
    ld d,0
    push hl
    ld hl,zbm_sline
    add hl,de
    ld e,(hl)
    pop hl
    add hl,de
    ret

;@@ zbm_flush
;@deps zbm_vars zbm_build zbm_cluster zbm_work zbm_wait zbm_beam zbm_margin rt_dl_vars
;@ram zbm_op 2
;@ram zbm_ol 1
;@ram zbm_np 2
;@ram zbm_nl 1
; the flush: the clusters the last one put off done first; the new
; sprites' infos built, then the clusters of old and new ones in their
; order, each done when the beam is far from it, or put off to the next
; flush (those sprites a frame late, never torn); the buffers swapped
zbm_flush:
    ld hl,(zbm_new)
    ld a,h
    or l
    jr nz,.go
    ld hl,zbm_b                 ; the first time
    ld (zbm_old),hl
    ld hl,zbm_a
    ld (zbm_new),hl
.go:
    ld hl,ZBM_T0
    ld (zbm_now),hl
    ; the clusters put off in the last frame (its old sprites in the buffer
    ; now new, its new ones in the old: swapped meanwhile), each done
    ; ahead of the beam or once it passed it
    ld a,(zbm_nd)
    or a
    jr z,.b
    call zbm_swap
    ld b,a
    ld ix,zbm_dq
.q: push bc
    ld hl,(zbm_now)
    ld de,ZBM_PEND
    add hl,de
    ld (zbm_now),hl
    ld l,(ix+8)
    ld h,(ix+9)
    ld de,(zbm_now)
    add hl,de
    call zbm_margin
    add hl,de
    push hl
    ld a,(ix+6)
    call zbm_beam
    pop de
    or a
    sbc hl,de
    jr nc,.now                  ; ahead
    ld a,(ix+7)                 ; else once the beam passed its last line
    inc a
    call zbm_beam
    ld de,(zbm_now)
    or a
    sbc hl,de
    jr c,.now
    jr z,.now
    push hl
    add hl,de
    ld (zbm_now),hl
    pop hl
    call zbm_wait
.now:
    push ix
    call zbm_work
    pop ix
    ld de,10
    add ix,de
    pop bc
    djnz .q
    call zbm_swap
    xor a
    ld (zbm_nd),a
.b: call zbm_build
    ld hl,(zbm_old)             ; the next old and new pairs, how many left
    ld a,(hl)
    ld (zbm_ol),a
    inc hl
    ld (zbm_op),hl
    ld hl,(zbm_new)
    ld a,(hl)
    ld (zbm_nl),a
    inc hl
    ld (zbm_np),hl
.cl:
    call zbm_cluster            ; the next cluster: Z when there is none
    jr nz,.cl
zbm_swap:
    ld hl,(zbm_new)
    ld de,(zbm_old)
    ld (zbm_new),de
    ld (zbm_old),hl
    ret

;@@ zbm_wait
; HL units of 8 T-states waited (32 T-states a turn)
zbm_wait:
    srl h
    rr l
    srl h
    rr l
    inc hl
.w: dec hl
    ld a,h
    or l
    nop
    nop
    jp nz,.w
    ret

;@@ zbm_cluster
;@deps zbm_vars zbm_beam zbm_work zbm_peek zbm_margin
;@ram zbm_c 10
; the next cluster from the old and new sprites in order (zbm_op, zbm_np:
; their next pairs; zbm_ol, zbm_nl: how many left): in zbm_c (the old
; ones' first pair and count, the new ones', the first and last lines,
; the cost); done if the beam is far from its lines, else put off to
; the next flush (zbm_dq). Z when no sprite is left
zbm_cluster:
    call zbm_peek               ; B its top, C 0 old, 1 new; Z: none
    ret z
    ld hl,(zbm_op)
    ld (zbm_c + 0),hl
    ld hl,(zbm_np)
    ld (zbm_c + 3),hl
    xor a
    ld (zbm_c + 2),a
    ld (zbm_c + 5),a
    ld (zbm_c + 7),a
    ld (zbm_c + 8),a
    ld (zbm_c + 9),a
    ld a,b
    ld (zbm_c + 6),a            ; the first line: the first's top
    jr .join
.take:
    call zbm_peek
    jr z,.end
    ld a,(zbm_c + 7)
    cp b
    jr c,.end                   ; below the cluster's last line: not its
.join:
    ; taken: its pair passed, counted; HL = its buffer, A its index
    ld a,c
    or a
    jr nz,.jn
    ld hl,(zbm_op)
    inc hl
    ld a,(hl)
    inc hl
    ld (zbm_op),hl
    ld hl,zbm_ol
    dec (hl)
    ld hl,zbm_c + 2
    inc (hl)
    ld hl,(zbm_old)
    ld de,ZBM_BOT + 32          ; an old one's cost: its erase
    jr .jc
.jn:ld hl,(zbm_np)
    inc hl
    ld a,(hl)
    inc hl
    ld (zbm_np),hl
    ld hl,zbm_nl
    dec (hl)
    ld hl,zbm_c + 5
    inc (hl)
    ld hl,(zbm_new)
    ld de,ZBM_BOT + 16          ; a new one's: its drawing
.jc:push hl                     ; its cost (units of 16 T)
    add hl,de
    ld e,a
    ld d,0
    add hl,de
    ld c,(hl)
    pop hl
    push de
    ld de,ZBM_BOT
    add hl,de
    pop de
    add hl,de
    ld a,(hl)                   ; its bottom: the last line, the max
    ld hl,zbm_c + 7
    cp (hl)
    jr c,.j1
    ld (hl),a
.j1:ld hl,(zbm_c + 8)
    ld b,0
    add hl,bc
    add hl,bc
    ld (zbm_c + 8),hl
    ld hl,(zbm_now)
    ld bc,ZBM_ITEM
    add hl,bc
    ld (zbm_now),hl
    jr .take
.end:
    ; the decision's own time; ahead: now + cost + margin <= the beam at
    ; the first line
    ld hl,(zbm_now)
    ld de,ZBM_CL
    add hl,de
    ld (zbm_now),hl
    ld hl,(zbm_c + 8)
    ld de,(zbm_now)
    add hl,de
    call zbm_margin
    add hl,de
    push hl
    ld a,(zbm_c + 6)
    call zbm_beam
    pop de
    or a
    sbc hl,de
    jr nc,.do
    ld a,(zbm_c + 7)            ; behind: now >= the beam after the last line
    inc a
    call zbm_beam
    call zbm_margin
    add hl,de
    ex de,hl
    ld hl,(zbm_now)
    or a
    sbc hl,de
    jr nc,.do
    ld hl,(zbm_now)             ; put off
    ld de,ZBM_OFF
    add hl,de
    ld (zbm_now),hl
    ld hl,zbm_nd
    ld a,(hl)
    inc (hl)
    ld e,a
    add a,a
    add a,a
    add a,e
    add a,a                     ; 10 a record
    ld e,a
    ld d,0
    ld hl,zbm_dq
    add hl,de
    ex de,hl
    ld hl,zbm_c
    ld bc,10
    ldir
    or 1                        ; NZ
    ret
.do:
    ld ix,zbm_c
    call zbm_work
    or 1
    ret

;@@ zbm_peek
;@deps zbm_vars
; the next sprite in order of the old ones and the new ones, not taken:
; B its top, C 0 an old one, 1 a new one; Z when none is left
zbm_peek:
    ld a,(zbm_ol)
    or a
    jr z,.n
    ld hl,(zbm_op)
    ld b,(hl)                   ; the old one's top
    ld c,0
    ld a,(zbm_nl)
    or a
    jr z,.x
    ld hl,(zbm_np)
    ld a,(hl)
    cp b
    jr nc,.x                    ; the old one's top first (ties: the old one)
    ld b,a
    inc c
.x: or 1
    ret
.n: ld a,(zbm_nl)
    or a
    ret z
    ld hl,(zbm_np)
    ld b,(hl)
    ld c,1
    ret

;@@ zbm_build
;@deps zbm_vars zbm_one rt_dl_vars
;@ram zbm_i 1
; the display list's sprites (16 at most) into the new buffer: each
; visible one's info, its place in the order by top line; the clock
; advanced
zbm_build:
    ld hl,(zbm_new)
    ld (hl),0
    ld a,(rv_dl_len)
    rrca
    rrca
    and 63
    ret z
    cp 17
    jr c,.n
    ld a,16
.n: ld b,a
    ld hl,(rv_dl_front)
.l: push bc
    push hl
    call zbm_one
    pop hl
    pop bc
    inc hl
    inc hl
    inc hl
    inc hl
    djnz .l
    ret

;@@ zbm_one
;@deps zbm_vars
;@ram zbm_tb 2
;@ram zbm_rt 1
;@ram zbm_v 1
; HL -> a display list's entry (y - 1, x, pattern, colour): when it is
; seen, its info (the new buffer's next), its bottom and costs, its
; place in the order; the clock advanced
zbm_one:
    ld a,(hl)
    inc a
    ld d,a                      ; y
    inc hl
    ld e,(hl)                   ; x
    inc hl
    ld l,(hl)                   ; the pattern: 4 frame
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl                   ; 32 frame
    ld a,e
    and 6
    add a,a
    add a,a                     ; 8 (x & 6) / 2
    add a,l
    ld l,a
    jr nc,.d
    inc h
.d: ld bc,spr_zm_desc
    add hl,bc                   ; its descriptor
    push hl
    inc hl
    inc hl
    ld a,e
    rrca
    rrca
    rrca
    and 31
    add a,(hl)
    ld c,a                      ; C = the first column
    inc hl
    ld b,(hl)                   ; B = the bytes
    ; past the right edge: the bytes seen only (zbm_rt: the routine, a
    ; clipped one skipping the pairs beyond the edge), none: not drawn
    add a,b
    cp 33
    ld a,b
    dec a
    jr c,.fit
    ld a,c
    cp 32
    jp nc,.out
    ld a,32
    sub c                       ; the bytes seen: 1 or 2
    add a,b                     ; n 2, 1 seen: 3; n 3, 2 seen: 5; n 3, 1 seen: 4
    ld b,a
    ld a,32
    sub c
    ld (zbm_v),a
    ld a,b
    ld b,0                      ; (B: the bytes seen, set below)
    cp 5
    jr nz,.r4
    ld a,4                      ; n 3, 2 seen: routine 4
    jr .cr
.r4:cp 4
    jr nz,.cr
    ld a,5                      ; n 3, 1 seen: routine 5
.cr:ld (zbm_rt),a
    ld a,(zbm_v)
    ld b,a
    jr .sn
.fit:
    ld (zbm_rt),a               ; n - 1: the whole routine
.sn:
    inc hl
    ld a,(hl)
    add a,d
    jp c,.out
    cp 192
    jp nc,.out
    ld d,a                      ; D = the top line
    inc hl
    ld a,(hl)
    inc a
    jp z,.out                   ; an empty frame
    dec a
    add a,d
    jr c,.cl
    cp 192
    jr c,.ok
.cl:ld a,191
.ok:ld e,a                      ; E = the bottom line
    ld (zbm_tb),de
    ; its info: new + ZBM_INF + 16 index (top, bottom, L, H, pairs, bytes, column)
    ld hl,(zbm_new)
    ld a,(hl)
    ld (zbm_i),a
    add a,a
    add a,a
    add a,a
    add a,a
    push de
    ld e,a
    ld d,0
    add hl,de
    ld de,ZBM_INF
    add hl,de
    pop de
    ld (hl),d
    inc hl
    ld (hl),e
    inc hl
    ld a,d                      ; L = (top & 0x38) << 2 + column
    and 0x38
    rlca
    rlca
    add a,c
    ld (hl),a
    inc hl
    ld a,d                      ; H = 0x40 | (top & 0xC0) >> 3 | top & 7
    and 0xC0
    rrca
    rrca
    rrca
    or 0x40
    ld e,a
    ld a,d
    and 7
    or e
    ld (hl),a
    inc hl
    ex de,hl
    pop hl                      ; the descriptor
    ld a,(hl)
    ld (de),a
    inc hl
    inc de
    ld a,(hl)
    ld (de),a                   ; the pairs
    inc de
    ld a,b
    ld (de),a                   ; the bytes seen
    inc de
    ld a,c
    ld (de),a
    inc de
    ld a,(zbm_rt)
    ld (de),a                   ; the routine
    dec de
    ld de,5
    add hl,de
    ld c,(hl)                   ; the drawing's cost
    inc hl
    ld a,(hl)                   ; the erase's, its first row
    ; its other rows: (bottom >> 3) - (top >> 3), zbm_er[bytes - 1] each
    ld hl,(zbm_tb)
    ld e,a
    ld a,l
    rrca
    rrca
    rrca
    and 31
    ld d,a
    ld a,h
    rrca
    rrca
    rrca
    and 31
    neg
    add a,d
    jr z,.c2
    push bc
    ld d,a
    ld a,b
    ld hl,zbm_er - 1
    add a,l
    ld l,a
    jr nc,.c1
    inc h
.c1:ld a,e
.c3:add a,(hl)
    dec d
    jr nz,.c3
    ld e,a
    pop bc
.c2:; its bottom and costs: new + ZBM_BOT (+ 16, + 32) + index
    ld hl,(zbm_new)
    ld a,(zbm_i)
    add a,ZBM_BOT
    add a,l
    ld l,a
    jr nc,.c4
    inc h
.c4:ld a,(zbm_tb)
    ld (hl),a
    ld a,l
    add a,16
    ld l,a
    jr nc,.c5
    inc h
.c5:ld (hl),c
    ld a,l
    add a,16
    ld l,a
    jr nc,.c6
    inc h
.c6:ld (hl),e
    ; its place in the order (pairs top, index): the later ones moved on
    ld hl,(zbm_new)
    ld a,(hl)
    inc (hl)
    ld b,a                      ; the ones before it
    add a,a
    inc a
    ld e,a
    ld d,0
    add hl,de                   ; HL -> the pair after the last
    ld a,(zbm_tb + 1)
    ld c,a                      ; the top
.mv:ld a,b
    or a
    jr z,.put
    dec hl
    dec hl                      ; the pair before
    ld a,(hl)
    cp c
    jr c,.bk
    jr z,.bk
    inc hl
    inc hl
    ld (hl),a                   ; moved on: its top
    dec hl
    ld a,(hl)
    inc hl
    inc hl
    ld (hl),a                   ; its index
    dec hl
    dec hl
    dec hl
    dec b
    jr .mv
.bk:inc hl
    inc hl
.put:
    ld (hl),c
    inc hl
    ld a,(zbm_i)
    ld (hl),a
    ; the clock: ZBM_ONE, ZBM_MOVE for each moved on (zbm_i - B)
    sub b
    ld hl,(zbm_now)
    ld de,ZBM_ONE
    add hl,de
    jr z,.t
    ld de,ZBM_MOVE
.mt:add hl,de
    dec a
    jr nz,.mt
.t: ld (zbm_now),hl
    ret
.out:
    pop hl
    ld hl,(zbm_now)
    ld de,ZBM_ONE0
    add hl,de
    ld (zbm_now),hl
    ret

; an erase's cost (units of 16 T) for each row past the first, by bytes
; (1-3); the rest of the costs are the descriptors' (gen.ml)
zbm_er:
    db 24,30,36

;@@ zbm_work
;@deps zbm_vars zbm_erase zbm_draw
;@ram zbm_k 1
;@ram zbm_pp 2
; IX -> a cluster (zbm_c, zbm_dq): its old sprites erased, then its new
; ones drawn; the clock advanced by its cost
zbm_work:
    ld l,(ix+8)
    ld h,(ix+9)
    ld de,(zbm_now)
    add hl,de
    ld (zbm_now),hl
    ld a,(ix+2)
    or a
    jr z,.nw
    ld (zbm_k),a
    ld l,(ix+0)
    ld h,(ix+1)
.o: push ix
    ld a,(hl)
    inc hl
    ld a,(hl)                   ; its index
    inc hl
    ld (zbm_pp),hl
    ld hl,(zbm_old)
    call .info
    call zbm_erase
    pop ix
    ld hl,zbm_k
    dec (hl)
    ld hl,(zbm_pp)
    jr nz,.o
.nw:
    ld a,(ix+5)
    or a
    ret z
    ld (zbm_k),a
    ld l,(ix+3)
    ld h,(ix+4)
.n: push ix
    inc hl
    ld a,(hl)
    inc hl
    ld (zbm_pp),hl
    ld hl,(zbm_new)
    call .info
    call zbm_draw
    pop ix
    ld hl,zbm_k
    dec (hl)
    ld hl,(zbm_pp)
    jr nz,.n
    ret
.info:
    ; A = an index, HL = its buffer: IX -> its info
    add a,a
    add a,a
    add a,a
    add a,a
    ld e,a
    ld d,0
    add hl,de
    ld de,ZBM_INF
    add hl,de
    push hl
    pop ix
    ret

;@@ zbm_erase
;@deps zbm_vars zx_glinit
;@ram zbm_l 1
;@ram zbm_mp 2
; IX -> an old sprite's info: its bytes drawn again from the map, a
; character row at a time, a column at a time (zbm_col)
zbm_erase:
    ld a,(ix+0)
    ld (zbm_l),a                ; the line
    and 0xF8                    ; its map: zx_map + 32 (top >> 3) + column
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    ld a,(ix+7)
    add a,l
    ld l,a
    ld de,zx_map
    add hl,de
    ld (zbm_mp),hl
    ld l,(ix+2)
    ld h,(ix+3)                 ; the screen
.row:
    ; the row's lines: min(bottom, line | 7) - line + 1; its column
    ; routine zbm_col + 32 - 4 lines; its glyph page
    ld a,(zbm_l)
    ld d,a
    and 7
    add a,ZX_GL >> 8
    ld (.pg + 1),a
    ld a,d
    or 7
    cp (ix+1)
    jr c,.b
    ld a,(ix+1)
.b: sub d
    inc a
    add a,a
    add a,a
    ld e,a
    ld a,32
    sub e
    add a,zbm_col & 255
    ld (.call + 1),a
    ld a,zbm_col >> 8
    adc a,0
    ld (.call + 2),a
    push hl
    ld de,(zbm_mp)
    ld a,(ix+6)
.c: push hl
    ex af,af'
    ld a,(de)
    ld c,a
.pg:ld b,0                      ; patched: the glyph page
.call:
    call 0                      ; patched: the column's lines
    ex af,af'
    pop hl
    inc l
    inc de
    dec a
    jr nz,.c
    pop hl
    ; the next row: its first line, its map, its screen (L + 32, H of line 0)
    ld a,(zbm_l)
    or 7
    inc a
    ld (zbm_l),a
    ld d,a
    ld a,(ix+1)
    cp d
    ret c
    ld a,l
    add a,32
    ld l,a
    ld a,d
    and 0xC0
    rrca
    rrca
    rrca
    or 0x40
    ld h,a
    push hl
    ld hl,(zbm_mp)
    ld de,32
    add hl,de
    ld (zbm_mp),hl
    pop hl
    jp .row
; a column's lines from its glyph (BC: its page and code, HL the screen):
; entered 8 - lines in
zbm_col:
    ld a,(bc)
    ld (hl),a
    inc b
    inc h
    ld a,(bc)
    ld (hl),a
    inc b
    inc h
    ld a,(bc)
    ld (hl),a
    inc b
    inc h
    ld a,(bc)
    ld (hl),a
    inc b
    inc h
    ld a,(bc)
    ld (hl),a
    inc b
    inc h
    ld a,(bc)
    ld (hl),a
    inc b
    inc h
    ld a,(bc)
    ld (hl),a
    inc b
    inc h
    ld a,(bc)
    ld (hl),a
    inc b
    inc h
    ret

;@@ zbm_draw
;@deps zbm_vars
; IX -> a new sprite's info: drawn masked, its pairs popped (interrupts
; off meanwhile), down its lines across the character rows
zbm_draw:
    ld a,(ix+8)
    add a,a
    ld hl,zbm_entries
    add a,l
    ld l,a
    jr nc,.e
    inc h
.e: ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    ld (zbm_jp + 1),hl
    ld a,(ix+1)
    sub (ix+0)
    inc a
    ld b,a                      ; the lines
    ld e,(ix+4)
    ld d,(ix+5)
    ld l,(ix+2)
    ld h,(ix+3)
    di
    ld (zbm_sp),sp
    ex de,hl
    ld sp,hl
    ex de,hl
zbm_jp:
    jp 0                        ; patched: the routine
zbm_back:
    ld sp,(zbm_sp)
    ei
    ret
zbm_entries:
    dw zbm_d1, zbm_d2, zbm_d3, zbm_d21, zbm_d32, zbm_d31
; B lines, HL the screen, SP the pairs (E the mask, D the image); after
; a line, the next: a character row's 8th, L + 32 (H - 8 unless a third
; was passed)
zbm_d1:
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc h
    ld a,h
    and 7
    jr nz,.n
    ld a,l
    add a,32
    ld l,a
    jr c,.n
    ld a,h
    sub 8
    ld h,a
.n: djnz zbm_d1
    jp zbm_back
zbm_d2:
.e: pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc l
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc h
    ld a,h
    and 7
    jr nz,.e1
    ld a,l
    add a,32
    ld l,a
    jr c,.e1
    ld a,h
    sub 8
    ld h,a
.e1:dec b
    jp z,zbm_back
.o: pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    dec l
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc h
    ld a,h
    and 7
    jr nz,.o1
    ld a,l
    add a,32
    ld l,a
    jr c,.o1
    ld a,h
    sub 8
    ld h,a
.o1:djnz .e
    jp zbm_back
zbm_d3:
.e: pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc l
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc l
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc h
    ld a,h
    and 7
    jr nz,.e1
    ld a,l
    add a,32
    ld l,a
    jr c,.e1
    ld a,h
    sub 8
    ld h,a
.e1:dec b
    jp z,zbm_back
.o: pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    dec l
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    dec l
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc h
    ld a,h
    and 7
    jr nz,.o1
    ld a,l
    add a,32
    ld l,a
    jr c,.o1
    ld a,h
    sub 8
    ld h,a
.o1:djnz .e
    jp zbm_back
; clipped at the right edge: n bytes a row in the data, the ones seen
; drawn, the pairs beyond the edge popped and left (on the odd rows,
; right to left, they come first)
zbm_d21:
.e:
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    pop de                      ; beyond the edge: left
    inc h
    ld a,h
    and 7
    jr nz,.e1
    ld a,l
    add a,32
    ld l,a
    jr c,.e1
    ld a,h
    sub 8
    ld h,a
.e1:dec b
    jp z,zbm_back
.o:
    pop de                      ; beyond the edge: left
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc h
    ld a,h
    and 7
    jr nz,.o1
    ld a,l
    add a,32
    ld l,a
    jr c,.o1
    ld a,h
    sub 8
    ld h,a
.o1:djnz .e
    jp zbm_back
zbm_d31:
.e:
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    pop de                      ; beyond the edge: left
    pop de                      ; beyond the edge: left
    inc h
    ld a,h
    and 7
    jr nz,.e1
    ld a,l
    add a,32
    ld l,a
    jr c,.e1
    ld a,h
    sub 8
    ld h,a
.e1:dec b
    jp z,zbm_back
.o:
    pop de                      ; beyond the edge: left
    pop de                      ; beyond the edge: left
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc h
    ld a,h
    and 7
    jr nz,.o1
    ld a,l
    add a,32
    ld l,a
    jr c,.o1
    ld a,h
    sub 8
    ld h,a
.o1:djnz .e
    jp zbm_back
zbm_d32:
.e:
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc l
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    pop de                      ; beyond the edge: left
    inc h
    ld a,h
    and 7
    jr nz,.e1
    ld a,l
    add a,32
    ld l,a
    jr c,.e1
    ld a,h
    sub 8
    ld h,a
.e1:dec b
    jp z,zbm_back
.o:
    pop de                      ; beyond the edge: left
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    dec l
    pop de
    ld a,(hl)
    and e
    or d
    ld (hl),a
    inc h
    ld a,h
    and 7
    jr nz,.o1
    ld a,l
    add a,32
    ld l,a
    jr c,.o1
    ld a,h
    sub 8
    ld h,a
.o1:djnz .e
    jp zbm_back
