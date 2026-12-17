; zxfig.asm: large sprites on the Spectrum 128K (SPEC B2: sprite S = txt
; "F" figure (w, h); mynos-4zav.9). A figure is drawn whole, through its
; mask: up to 64 pixels across. Its frames are kept once, unshifted, in
; banks at 0xC000 (each line: a mask byte and a picture byte for each 8
; pixels; the mask's bits the figure's, 1), and shifted to the pixel as
; they are drawn, through tables at the top of each figure bank (page 0xED
; + 2s: a byte shifted right s bits; 0xEE + 2s: the bits it pushes into
; the next byte). The background they move over is a copy of the screen
; (`backdrop`: its 6144 bytes at 0xC000 of the first figure bank); or, with
; `backdrop tiles`, the screen's tiles and characters themselves, redrawn
; from its cells' map (zx_map) and the glyph pages: no copy, no bank.
;
; Each frame (`flush sprites`) a figure drawn (`draw`, zf_put) is compared
; with what the screen shows of it; for each one that changed, the
; rectangle of its old and new places is drawn again in a buffer (the
; backdrop's bytes, then every figure over it, in their slots' order) and
; copied to the screen. A figure not drawn this frame goes. The bank that
; was at 0xC000 is put back.
;
; A sheet with `shifts N` (1, 2, 4, 8) has each frame in N copies made by
; the compiler, each shifted 8 / N pixels more (a byte wider): drawn as
; they are, twice as fast, the figure's x in steps of 8 / N. A frame's data
; then: dw its copies' addresses, then each copy, its lines as spans (db
; the first byte with something in it, how many; those bytes), the empty
; bytes at their ends neither kept nor drawn.
;
; Each frame is kept cropped to its figure: drawn that far right and down
; of the sprite's place.
;
; The compiler gives: ZF_N (the slots: one an actor that draws a figure),
; ZF_BBANK (the backdrop's bank) and zf_frames (each frame: db its bank,
; dw its address, db its bytes a line, its lines, its copies (0: shifted
; through the tables), 1 if it has no mask (nomask: its spans' bytes the
; picture's alone, drawn by OR), its crop's x mirrored (w - x - its
; width), db its crop's x and y: 10 bytes).
;
; S.turn() (zf_turn, ZFTURN; shifts 1): a sheet's frames mirrored in place,
; drawn the other way from then on at no cost (each line's bytes
; backwards, their bits reversed, its first byte counted from the other
; end; the crop's x and its mirrored x swapped). The bits reversed by a
; table at the start of each figure bank (the compiler's).
;
; A sheet with `clip N` (shifts 1; ZFCLIP, ZF_CLIP the N): its x biased by
; 64 (0 to 255 for -64 to 191: a frame starting left of the screen), each
; figure clipped to the screen's columns less N each side (a border there
; left alone), its column + 8 the 9 bits of x + its crop's x over 8.
;
;
; A sheet with `runs` (nomask, shifts 1; ZFRUNS): its frames' lines in
; runs, a run lines with the same first byte and count: a byte, first << 4
; | count - 1 (0xFF: lines with nothing), a byte, its lines, then their
; bytes; byte 6 of its frames' entries bit 2. What a run's lines draw (the
; clip to the strip's columns) is worked out once a run: its lines only
; copied, quicker than spans (Knossos's duel: a quarter of its frames'
; bytes less).
;
; A frame the same as an earlier one (a pose shown again) is kept once:
; its entry gives the earlier one's bytes. With S.turn() its byte 6 has
; bit 1 set: those bytes are mirrored as the earlier frame is turned (a
; sheet's same pictures turned together, as its own order turns them),
; each frame its own crop.

;@@ zf_vars
;@deps zt_bank_vars
;@ram zf_slots 128
;@if ZFIBUF
;@deps zi_ovars
;@else
;@ram zf_buf 2048
;@endif
;@ram zf_home 1
;@ram zf_rc0 1
;@ram zf_rc1 1
;@ram zf_rl0 1
;@ram zf_rl1 1
;@ram zf_end 1
;@ram zf_pitch 1
;@ram zf_strip 1
;@ram zf_src 2
;@ram zf_wb 1
;@ram zf_h 1
;@ram zf_r0 1
;@ram zf_rows 1
;@ram zf_i0 1
;@ram zf_k 1
;@ram zf_fin 1
;@ram zf_sl 2
;@ram zf_dl 2
;@ram zf_s 1
;@ram zf_extra 1
;@ram zf_x 1
;@ram zf_y 1
;@ram zf_pa 1
;@ram zf_nom 1
;@if ZFRUNS
;@ram zf_rnf 1
;@ram zf_ru 1
;@ram zf_rf 1
;@ram zf_rb 1
;@endif
ZFS_USED  equ 0             ; drawn this frame
ZFS_SHOWN equ 1             ; on the screen
ZFS_F     equ 2             ; drawn: its frame, x, y
ZFS_X     equ 3
ZFS_Y     equ 4
ZFS_OF    equ 5             ; shown: its frame, x, y
ZFS_OX    equ 6
ZFS_OY    equ 7
ZFS_DIRTY equ 8             ; a rectangle to draw again: columns [9, 10), lines [11, 12)
ZFS_C0    equ 9
ZFS_C1    equ 10
ZFS_L0    equ 11
ZFS_L1    equ 12
ZFS_SIZE  equ 16
ZF_BUF    equ 2048
;@if ZFIBUF
; (a game with an isometric world too: the figures' buffer its, zi_buf:
; the two never drawn at once, 2 KB of RAM saved)
zf_buf    equ zi_buf
;@endif
zf_vars:

;@@ zf_map
;@deps zt_bank_vars
; A = a bank, mapped at 0xC000 (rv_bank first: the interrupt's wrappers
; map back what they find there). A lost.
zf_map:
    ld (rv_bank),a
    or 0x10
    push bc
    ld bc,0x7FFD
    out (c),a
    pop bc
    ret

;@@ zf_mul
; HL = A x E (D lost)
zf_mul:
    ld hl,0
    ld d,0
    push bc
    ld b,8
.m:
    add hl,hl
    rla
    jr nc,.n
    add hl,de
.n:
    djnz .m
    pop bc
    ret

;@@ zf_fe
; A = a frame -> HL = its entry in zf_frames (DE lost)
zf_fe:
    ld l,a
    ld h,0
    add hl,hl
    ld e,l
    ld d,h
    add hl,hl
    add hl,hl
    add hl,de               ; 10 A
    ld de,zf_frames
    add hl,de
    ret

;@@ zf_put
;@deps zf_vars
; draw S in an actor: slot A shows frame B at (C, D) this frame
zf_put:
    add a,a
    add a,a
    add a,a
    add a,a
    push de
    ld e,a
    ld d,0
    ld ix,zf_slots
    add ix,de
    pop de
    ld (ix+ZFS_F),b
    ld (ix+ZFS_X),c
    ld (ix+ZFS_Y),d
    ld (ix+ZFS_USED),1
    ret

;@@ zf_backdrop
;@deps zf_vars zf_map
; backdrop: the screen as it is now, the figures' background (the figures
; are drawn again over it at the next flush); backdrop tiles: the screen's
; cells are (nothing copied)
zf_backdrop:
;@if ZFTILES
    jr .shown
;@endif
    ld a,(rv_bank)
    push af
    ld a,ZF_BBANK
    call zf_map
    ld hl,0x4000
    ld de,0xC000
    ld bc,6144
    ldir
    pop af
    call zf_map
.shown:
    ld ix,zf_slots
    ld b,ZF_N
.s:
    ld (ix+ZFS_SHOWN),0
    ld de,ZFS_SIZE
    add ix,de
    djnz .s
    ret

;@@ zf_unite
;@deps zf_vars zf_fe
; IX's rectangle grown to cover frame A at (C, B): columns x / 8 to
; x / 8 + its bytes (+ 1, the shift's, unless shifted copies), lines y to
; y + its lines (the screen's 32 x 192 at most)
zf_unite:
    push bc
    call zf_fe
    inc hl
    inc hl
    inc hl
    ld e,(hl)               ; bytes a line
    inc hl
    ld d,(hl)               ; lines
    inc hl
    ld a,(hl)
    or a
    jr nz,.pre
    inc e                   ; (shifted as drawn: a byte more)
.pre:
    inc hl
    inc hl
    inc hl
    pop bc
    ld a,c                  ; its crop's place (past 255: 255)
    add a,(hl)
;@if ZFCLIP
    rra                     ; (clip: x biased by 64, its 9 bits / 8: its
    rrca                    ; column + 8, 0 to 47)
    rrca
    and 63
;@else
    jr nc,.xo
    ld a,255
.xo:
;@endif
    ld c,a
    inc hl
    ld a,b
    add a,(hl)
    jr nc,.yo
    ld a,255
.yo:
    ld b,a
;@if ZFCLIP
    ld a,c                  ; c0, c1: within [ZF_CLIP, 32 - ZF_CLIP]
    call .cl
    cp (ix+ZFS_C0)
    jr nc,.c0
    ld (ix+ZFS_C0),a
.c0:
    ld a,c
    add a,e
    call .cl
;@else
    ld a,c
    rrca
    rrca
    rrca
    and 31
    ld c,a                  ; c0
    cp (ix+ZFS_C0)
    jr nc,.c0
    ld (ix+ZFS_C0),a
.c0:
    ld a,c
    add a,e
    cp 33
    jr c,.c1ok
    ld a,32
.c1ok:
;@endif
    cp (ix+ZFS_C1)
    jr c,.c1
    ld (ix+ZFS_C1),a
.c1:
    ld a,b
    cp (ix+ZFS_L0)
    jr nc,.l0
    ld (ix+ZFS_L0),a
.l0:
    ld a,b
    add a,d
    jr c,.big
    cp 193
    jr c,.l1ok
.big:
    ld a,192
.l1ok:
    cp (ix+ZFS_L1)
    ret c
    ld (ix+ZFS_L1),a
    ret
;@if ZFCLIP
.cl:                        ; A = a column + 8 -> within [ZF_CLIP, 32 - ZF_CLIP]
    sub 8 + ZF_CLIP         ; (the screen's columns less ZF_CLIP each side:
    jr nc,.cl0              ; a border there left alone)
    xor a
.cl0:
    add a,ZF_CLIP
    cp 33 - ZF_CLIP
    ret c
    ld a,32 - ZF_CLIP
    ret
;@endif

;@@ zf_flush
;@deps zf_vars zf_map zf_unite zf_compose
; flush sprites: each figure that changed drawn again with what it covers
zf_flush:
    ld a,(rv_bank)
    ld (zf_home),a
    ld ix,zf_slots
    ld b,ZF_N
.slot:
    push bc
    ld a,(ix+ZFS_USED)
    or (ix+ZFS_SHOWN)
    jr z,.next              ; neither drawn nor shown
    ld a,(ix+ZFS_USED)
    cp (ix+ZFS_SHOWN)
    jr nz,.changed
    ld a,(ix+ZFS_F)
    cp (ix+ZFS_OF)
    jr nz,.changed
    ld a,(ix+ZFS_X)
    cp (ix+ZFS_OX)
    jr nz,.changed
    ld a,(ix+ZFS_Y)
    cp (ix+ZFS_OY)
    jr z,.next
.changed:
;@if ZFTURN
    ld a,(ix+ZFS_DIRTY)     ; (a turned sheet's: its old place already in)
    or a
    jr nz,.kept
;@endif
    ld (ix+ZFS_C0),32       ; (nothing yet)
    ld (ix+ZFS_C1),0
    ld (ix+ZFS_L0),255
    ld (ix+ZFS_L1),0
.kept:
    ld (ix+ZFS_DIRTY),1
    ld a,(ix+ZFS_SHOWN)     ; where it was
    or a
    jr z,.new
    ld a,(ix+ZFS_OF)
    ld c,(ix+ZFS_OX)
    ld b,(ix+ZFS_OY)
    call zf_unite
.new:
    ld a,(ix+ZFS_USED)      ; where it is now
    ld (ix+ZFS_SHOWN),a
    or a
    jr z,.next
    ld a,(ix+ZFS_F)
    ld (ix+ZFS_OF),a
    ld c,(ix+ZFS_X)
    ld (ix+ZFS_OX),c
    ld b,(ix+ZFS_Y)
    ld (ix+ZFS_OY),b
    call zf_unite
.next:
    ld (ix+ZFS_USED),0
    ld de,ZFS_SIZE
    add ix,de
    pop bc
    djnz .slot
    ld ix,zf_slots
    ld b,ZF_N
.draw:
    push bc
    ld a,(ix+ZFS_DIRTY)
    or a
    jp z,.clean
    ld (ix+ZFS_DIRTY),0
    ld a,(ix+ZFS_C0)
    ld (zf_rc0),a
    ld a,(ix+ZFS_C1)
    ld (zf_rc1),a
    ld a,(ix+ZFS_L0)
    ld (zf_rl0),a
    ld a,(ix+ZFS_L1)
    ld (zf_rl1),a
    ; the later slots' rectangles it overlaps, into it (their figures
    ; drawn once)
    push ix
    pop iy
    ld a,b
    dec a
    jr z,.merged
    ld e,a
.mj:
    push de
    ld de,ZFS_SIZE
    add iy,de
    pop de
    ld a,(iy+ZFS_DIRTY)
    or a
    jr z,.mn
    ld hl,zf_rc1
    ld a,(iy+ZFS_C0)
    cp (hl)
    jr nc,.mn
    ld a,(zf_rc0)
    cp (iy+ZFS_C1)
    jr nc,.mn
    ld hl,zf_rl1
    ld a,(iy+ZFS_L0)
    cp (hl)
    jr nc,.mn
    ld a,(zf_rl0)
    cp (iy+ZFS_L1)
    jr nc,.mn
    ld (iy+ZFS_DIRTY),0
    ld hl,zf_rc0
    ld a,(iy+ZFS_C0)
    cp (hl)
    jr nc,.u1
    ld (hl),a
.u1:
    ld hl,zf_rc1
    ld a,(iy+ZFS_C1)
    cp (hl)
    jr c,.u2
    ld (hl),a
.u2:
    ld hl,zf_rl0
    ld a,(iy+ZFS_L0)
    cp (hl)
    jr nc,.u3
    ld (hl),a
.u3:
    ld hl,zf_rl1
    ld a,(iy+ZFS_L1)
    cp (hl)
    jr c,.mn
    ld (hl),a
.mn:
    dec e
    jr nz,.mj
.merged:
    push ix
    call zf_compose
    pop ix
.clean:
    ld de,ZFS_SIZE
    add ix,de
    pop bc
    dec b
    jp nz,.draw
    ld a,(zf_home)
    jp zf_map

;@@ zf_compose
;@deps zf_vars zf_map zf_blit zx_ula_addr zf_down
;@if ZFTILES
;@deps rt_txt_vars zx_glinit
;@endif
; the rectangle [zf_rc0, zf_rc1) x [zf_rl0, zf_rl1) drawn again, in strips
; the buffer holds: the backdrop, the figures, then the screen
zf_compose:
    ld a,(zf_rc0)
    ld b,a
    ld a,(zf_rc1)
    sub b
    ret c
    ret z
    ld (zf_pitch),a
    ld e,a                  ; lines a strip: ZF_BUF / pitch (192 at most)
    ld d,0
    ld hl,ZF_BUF
    ld b,0
.div:
    or a
    sbc hl,de
    jr c,.divd
    inc b
    ld a,b
    cp 192
    jr c,.div
.divd:
    ld a,b
    ld (zf_strip),a
    ld a,(zf_rl1)
    ld (zf_end),a
.strip:
    ld a,(zf_rl0)
    ld b,a
    ld a,(zf_end)
    sub b
    ret c
    ret z
    ld c,a                  ; the lines left
    ld a,(zf_strip)
    cp c
    jr c,.part
    ld a,c
.part:
    add a,b
    ld (zf_rl1),a           ; this strip: [rl0, rl1)
    call .one
    ld a,(zf_rl1)
    ld (zf_rl0),a
    jr .strip
.one:
;@if ZFTILES
    ; the backdrop: the cells' tiles and characters (zx_map), line by line
    ; from the glyph pages (row k of code c at ZX_GL + 256 k + c)
    ld de,zf_buf
    ld a,(zf_rl0)
.tline:
    push af
    ld c,a
    and 7
    add a,ZX_GL >> 8
    ld b,a                  ; B: the glyph page of this line
    ld a,c
    and 0xF8
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl               ; (line / 8) x 32
    ld a,(zf_rc0)
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    push de
    ld de,zx_map
    add hl,de
    pop de                  ; HL: the line's first cell in the map
    ld a,(zf_pitch)
    ld c,a
.tbyte:
    ld a,(hl)
    inc hl
    push hl
    ld l,a
    ld h,b
    ld a,(hl)
    pop hl
    ld (de),a
    inc de
    dec c
    jr nz,.tbyte
    pop af
    inc a
    ld hl,zf_rl1
    cp (hl)
    jr c,.tline
    jr .figs
;@else
    ; the backdrop's bytes (its copy of the screen: + 0x8000)
    ld a,ZF_BBANK
    call zf_map
    ld a,(zf_rl0)
    ld e,a
    ld a,(zf_rc0)
    call zx_ula_addr
    ld de,zf_buf
    ld a,(zf_rl0)
    ld b,a
    ld a,(zf_rl1)
    sub b
.bline:
    push af
    push hl
    ld a,h
    add a,0x80
    ld h,a
    ld a,(zf_pitch)
    ld c,a
    ld b,0
    ldir
    pop hl
    call zf_down
    pop af
    dec a
    jr nz,.bline
;@endif
.figs:
    ; the figures, in their slots' order
    ld ix,zf_slots
    ld b,ZF_N
.fig:
    push bc
    ld a,(ix+ZFS_SHOWN)
    or a
    call nz,zf_blit
    ld de,ZFS_SIZE
    add ix,de
    pop bc
    djnz .fig
    ; the buffer to the screen
    ld a,(zf_rl0)
    ld e,a
    ld a,(zf_rc0)
    call zx_ula_addr
    ex de,hl
    ld hl,zf_buf
    ld a,(zf_rl0)
    ld b,a
    ld a,(zf_rl1)
    sub b
.sline:
    push af
    push de
    ld a,(zf_pitch)
    ld c,a
    ld b,0
    ldir
    ex (sp),hl              ; the line's address
    call zf_down
    ex de,hl
    pop hl
    pop af
    dec a
    jr nz,.sline
    ret

;@@ zf_down
; HL, an address on the screen: the next line's (A lost)
zf_down:
    inc h
    ld a,h
    and 7
    ret nz
    ld a,l
    add a,32
    ld l,a
    ret c
    ld a,h
    sub 8
    ld h,a
    ret

;@@ zf_blit
;@deps zf_vars zf_map zf_fe zf_mul
; IX's figure (its frame shown, at its place shown) into the buffer,
; clipped to the strip [zf_rc0, zf_rc1) x [zf_rl0, zf_rl1)
zf_blit:
    ld a,(ix+ZFS_OF)
    call zf_fe
    push hl
    pop iy                  ; IY: the frame's entry
    ; where its crop is drawn: x + its x, y + its y (past 255: 255)
    ld a,(ix+ZFS_OX)
    add a,(iy+8)
;@if ZFCLIP
    rra                     ; (clip, shifts 1: x biased by 64, its 9 bits
    rrca                    ; / 8: its column + 8)
    rrca
    and 63
;@else
    jr nc,.xo
    ld a,255
.xo:
;@endif
    ld (zf_x),a
    ld a,(ix+ZFS_OY)
    add a,(iy+9)
    jr nc,.yo
    ld a,255
.yo:
    ld (zf_y),a
    ld l,(iy+1)
    ld h,(iy+2)
    ld (zf_src),hl
    ld a,(iy+3)
    ld (zf_wb),a
    ld a,(iy+4)
    ld (zf_h),a
    ld a,(iy+6)
;@if ZFTURN
    and 1                   ; (bit 1: its bytes another frame's, zf_turn)
;@endif
    ld (zf_nom),a           ; (no mask: drawn by OR)
;@if ZFRUNS
    ld a,(iy+6)
    and 4
    ld (zf_rnf),a           ; (its lines in runs)
;@endif
    ld a,(iy+0)             ; its bank (its copies' table is there)
    call zf_map
    ; shifted copies: copy (x & 7) N / 8, its address from the frame's
    ; table; its lines as spans, drawn as they are
    ld a,1
    ld (zf_extra),a         ; (shifted as drawn: its last column, the bits pushed out)
    ld a,(iy+5)
    or a
    jr z,.tables
    ld b,a                  ; N
    ld a,(zf_x)
    and 7
    ld c,a
    xor a
.nx:
    add a,c
    djnz .nx                ; (x & 7) N
    rrca
    rrca
    rrca
    and 31                  ; / 8: the copy
    add a,a
    ld e,a
    ld d,0
    ld hl,(zf_src)
    add hl,de
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    ld (zf_src),hl
    xor a
    ld (zf_extra),a
.tables:
    ; the lines: r0 = max(rl0, y), r1 = min(rl1, y + h)
    ld a,(zf_y)
    ld b,a
    ld a,(zf_rl0)
    cp b
    jr nc,.r0
    ld a,b
.r0:
    ld (zf_r0),a
    ld a,(zf_h)
    add a,b
    jr c,.r1big
    ld c,a
    ld a,(zf_rl1)
    cp c
    jr c,.r1
    ld a,c
    jr .r1
.r1big:
    ld a,(zf_rl1)
.r1:
    ld hl,zf_r0
    sub (hl)
    ret c
    ret z
    ld (zf_rows),a
    ; the shift's tables, into the loops (none: shifted copies)
    ld a,(zf_extra)
    or a
    jr z,.s0
    ld a,(zf_x)
    and 7
.s0:
    ld (zf_s),a
    add a,a
    add a,0xED
    ld (.hi+1),a
    inc a
    ld (.lo+1),a
    ; the columns: col0 = x / 8; i0 = max(0, rc0 - col0), i1 = min(wb + 1, rc1 - col0)
    ld a,(zf_x)
;@if ZFCLIP
    ld c,a                  ; (clip: col0 + 8; i0 = max(0, rc0 + 8 - it),
    ld a,(zf_rc0)           ; i1 = min(wb + 1, rc1 + 8 - it))
    add a,8
    sub c
    jr nc,.i0
    xor a
.i0:
    ld e,a                  ; i0
    ld a,(zf_rc1)
    add a,8
    sub c
;@else
    rrca
    rrca
    rrca
    and 31
    ld c,a
    ld a,(zf_rc0)
    sub c
    jr nc,.i0
    xor a
.i0:
    ld e,a                  ; i0
    ld a,(zf_rc1)
    sub c
;@endif
    ret c
    ret z
    ld d,a
    ld a,(zf_wb)
    ld hl,zf_extra
    add a,(hl)
    cp d
    jr c,.i1
    ld a,d
.i1:
    sub e                   ; n = i1 - i0, the columns written
    ret c
    ret z
    ld b,a
    ld a,e
    ld (zf_i0),a
    ; k = min(n, wb - i0) of them from the frame's bytes; then the last
    ; column (its bits pushed out of byte wb - 1) if i1 = wb + 1
    ld a,(zf_wb)
    sub e
    cp b
    jr c,.k
    ld a,b
.k:
    ld (zf_k),a
    ld h,a
    ld a,b
    sub h
    ld (zf_fin),a           ; 1: the last column too
    ; the destination: zf_buf + (r0 - rl0) x pitch + col0 + i0 - rc0
    ld a,c
    add a,e
    ld hl,zf_rc0
    sub (hl)
;@if ZFCLIP
    sub 8                   ; (col0 + 8)
;@endif
    push af
    ld a,(zf_rl0)
    ld b,a
    ld a,(zf_r0)
    sub b
    ld hl,zf_pitch
    ld e,(hl)
    call zf_mul
    pop af
    ld e,a
    ld d,0
    add hl,de
    ld de,zf_buf
    add hl,de
    ld (zf_dl),hl
    ld a,(zf_extra)
    or a
    jp z,.spans
    ; the source: its data + (r0 - y) x 2 wb + 2 i0
    ld a,(zf_y)
    ld b,a
    ld a,(zf_r0)
    sub b
    ld e,a
    ld a,(zf_wb)
    add a,a
    call zf_mul
    ld de,(zf_src)
    add hl,de
    ld a,(zf_i0)
    add a,a
    ld e,a
    ld d,0
    add hl,de
    ld (zf_sl),hl
.line:
    ld de,(zf_sl)
    ld a,(zf_s)
    or a
    jr nz,.shifted
    ; on a byte's edge: the frame's bytes as they are (nothing pushed into
    ; the last column)
    ld hl,(zf_dl)
    ld a,(zf_k)
    or a
    jr z,.next
    ld b,a
.c0:
    ld a,(de)               ; the mask
    inc de
    cpl
    and (hl)
    ld c,a
    ld a,(de)               ; the picture
    inc de
    or c
    ld (hl),a
    inc hl
    djnz .c0
    jr .next
.shifted:
    ld bc,0                 ; the bits pushed on: B the picture's, C the mask's
    ld a,(zf_i0)
    or a
    jr z,.first
    dec de                  ; (from byte i0 - 1)
    dec de
    ld a,(de)
    ld l,a
.lo:
    ld h,0                  ; (the shift's second page)
    ld c,(hl)
    inc de
    ld a,(de)
    ld l,a
    ld b,(hl)
    inc de
.first:
    exx
    ld hl,(zf_dl)           ; HL': the buffer
    ld a,(zf_k)
    or a
    jr z,.fin
    ld b,a                  ; B': the columns
.col:
    exx
    ld a,(de)               ; the mask
    inc de
    ld l,a
.hi:
    ld h,0                  ; (the shift's first page)
    ld a,(hl)
    or c
    inc h
    ld c,(hl)
    exx
    cpl
    and (hl)
    ld e,a                  ; E': the buffer, where the figure is not
    exx
    ld a,(de)               ; the picture
    inc de
    ld l,a
    dec h
    ld a,(hl)
    or b
    inc h
    ld b,(hl)
    exx
    or e
    ld (hl),a
    inc hl
    djnz .col
.fin:
    ld a,(zf_fin)
    or a
    jr z,.eol
    exx
    push bc
    exx
    pop bc
    ld a,c
    cpl
    and (hl)
    or b
    ld (hl),a
.eol:
    exx
.next:
    ld hl,(zf_sl)           ; the next line
    ld a,(zf_wb)
    add a,a
    ld e,a
    ld d,0
    add hl,de
    ld (zf_sl),hl
    ld hl,(zf_dl)
    ld a,(zf_pitch)
    ld e,a
    add hl,de
    ld (zf_dl),hl
    ld a,(zf_rows)
    dec a
    ld (zf_rows),a
    jp nz,.line
    ret
.spans:
;@if ZFRUNS
    ld a,(zf_rnf)
    or a
    jp nz,.runs
;@endif
    ; a shifted copy: each line its first byte with something in it, how
    ; many, those bytes (mask, picture); line r0 - y, from its first
    ld hl,(zf_src)
    ld a,(zf_y)
    ld b,a
    ld a,(zf_r0)
    sub b
    jr z,.sp0
    ld b,a
.skip:
    inc hl
    ld e,(hl)
    inc hl
    ld d,0
    add hl,de
    ld a,(zf_nom)
    or a
    jr nz,.skip1
    add hl,de
.skip1:
    djnz .skip
.sp0:
    ld (zf_sl),hl
.pline:
    ld hl,(zf_sl)
    ld c,(hl)               ; its first byte
    inc hl
    ld b,(hl)               ; how many
    inc hl
    push hl
    ld a,(zf_nom)
    or a
    ld a,b
    jr nz,.pn1
    add a,a
.pn1:
    ld e,a
    ld d,0
    add hl,de
    ld (zf_sl),hl           ; (the next line)
    pop de                  ; DE: its bytes
    ; drawn: [s, s + n) within [i0, i0 + k)
    ld a,(zf_i0)
    cp c
    jr nc,.pa
    ld a,c
.pa:
    ld (zf_pa),a
    ld a,c
    add a,b
    ld l,a                  ; s + n
    ld a,(zf_i0)
    ld h,a
    ld a,(zf_k)
    add a,h                 ; i0 + k
    cp l
    jr c,.pb
    ld a,l
.pb:
    ld hl,zf_pa
    sub (hl)
    jr c,.pnext
    jr z,.pnext
    ld b,a                  ; the bytes drawn
    ld a,(zf_nom)
    or a
    ld a,(hl)
    sub c
    jr nz,.pn2
    add a,a
.pn2:
    add a,e
    ld e,a
    adc a,d
    sub e
    ld d,a                  ; DE: its byte pa
    ld a,(hl)
    ld hl,zf_i0
    sub (hl)                ; pa - i0: its column in the line drawn
    ld hl,(zf_dl)
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld a,(zf_nom)
    or a
    jr z,.pc
.po:
    ld a,(de)               ; no mask: the picture, by OR
    inc de
    or (hl)
    ld (hl),a
    inc hl
    djnz .po
    jr .pnext
.pc:
    ld a,(de)               ; the mask
    inc de
    cpl
    and (hl)
    ld c,a
    ld a,(de)               ; the picture
    inc de
    or c
    ld (hl),a
    inc hl
    djnz .pc
.pnext:
    ld hl,(zf_dl)
    ld a,(zf_pitch)
    ld e,a
    ld d,0
    add hl,de
    ld (zf_dl),hl
    ld a,(zf_rows)
    dec a
    ld (zf_rows),a
    jp nz,.pline
    ret
;@if ZFRUNS
.runs:
    ; lines in runs: the runs before line r0 - y passed, a run's what is
    ; drawn worked out at its header (.rclip), its lines then copied
    ld a,(zf_pitch)
    ld (.rp+1),a
    ld hl,(zf_src)
    ld a,(zf_y)
    ld b,a
    ld a,(zf_r0)
    sub b
    ld (zf_ru),a            ; (for now: the lines to pass)
.rsk:
    call .rhd               ; C its bytes a line, A its lines
    ld b,a
    ld a,(zf_ru)
    cp b
    jr c,.rin
    sub b
    ld (zf_ru),a
    ld a,c
    or a
    jr z,.rsk
    ld e,c
    ld d,0
.rpast:
    add hl,de
    djnz .rpast
    jr .rsk
.rin:
    ld e,a                  ; its lines passed, B - E left
    ld a,b
    sub e
    ld (zf_ru),a
    ld a,e
    or a
    jr z,.rset
    ld a,c
    or a
    jr z,.rset
    ld b,e
    ld e,c
    ld d,0
.rpast2:
    add hl,de
    djnz .rpast2
.rset:
    ld (zf_sl),hl
    call .rclip
.rl:
    ld de,(zf_sl)           ; DE: this line's bytes
.rn:
    ld hl,0                 ; (its bytes: .rhd's)
    add hl,de
    ld (zf_sl),hl           ; (the next line)
.rk:
    ld b,0                  ; (the bytes drawn: .rclip's; 0 none)
    inc b
    dec b
    jr z,.rnx
.ro:
    ld hl,0                 ; (the first drawn, in the line)
    add hl,de
    ex de,hl
    ld hl,(zf_dl)
.rd:
    ld a,0                  ; (its column in the buffer's line)
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
.rcp:
    ld a,(de)
    inc de
    or (hl)
    ld (hl),a
    inc hl
    djnz .rcp
.rnx:
    ld hl,(zf_dl)
.rp:
    ld de,0                 ; (the pitch)
    add hl,de
    ld (zf_dl),hl
    ld hl,zf_rows
    dec (hl)
    ret z
    ld hl,zf_ru
    dec (hl)
    jr nz,.rl
    ld hl,(zf_sl)           ; the next run
    call .rhd
    ld (zf_ru),a
    ld (zf_sl),hl
    call .rclip
    jr .rl
.rhd:
    ; HL: a run's header -> C its bytes a line (0 none), zf_rf its first,
    ; A its lines; HL its first line
    ld a,(hl)
    inc hl
    ld c,0
    cp 0xFF
    jr z,.rh0
    ld c,a
    rrca
    rrca
    rrca
    rrca
    and 15
    ld (zf_rf),a
    ld a,c
    and 15
    inc a
    ld c,a
.rh0:
    ld a,c
    ld (.rn+1),a
    ld a,(hl)
    inc hl
    ret
.rclip:
    ; a run's lines' bytes [f, f + c) drawn within [i0, i0 + k): pa =
    ; max(i0, f), pb = min(i0 + k, f + c); pb - pa of them, from pa - f in
    ; the line, at column pa - i0
    ld a,(.rn+1)
    or a
    jr z,.rc0
    ld c,a
    ld a,(zf_rf)
    ld b,a                  ; f
    add a,c
    ld e,a                  ; f + c
    ld a,(zf_i0)
    ld d,a                  ; i0
    ld hl,zf_k
    add a,(hl)              ; i0 + k
    cp e
    jr c,.rcb
    ld a,e
.rcb:
    ld e,a                  ; pb
    ld a,d
    cp b
    jr nc,.rca
    ld a,b
.rca:
    ld c,a                  ; pa
    ld a,e
    sub c
    jr c,.rc0
    jr z,.rc0
    ld (.rk+1),a
    ld a,c
    sub b
    ld (.ro+1),a
    ld a,c
    sub d
    ld (.rd+1),a
    ret
.rc0:
    xor a
    ld (.rk+1),a
    ret
;@endif

;@@ zf_turn
;@deps zf_vars zf_map zf_fe zf_unite
; S.turn([f, n]): frames A .. A + B - 1 mirrored in place (shifts 1: each
; line's spans), drawn the other way from now on (a sheet's all, or some
; of them: a turn spread over steps); the figures that show one of them
; drawn again at the next flush (their old places taken now, while the
; crops are as they were). The bits reversed through the table at the
; start of each figure bank (ZF_REVP; the backdrop's, ZF_REVB). About 225 T a line and 47 a byte: a
; frame of 80 lines, 250 bytes, 30000 T.
zf_turn:
    ld (zf_i0),a            ; the first
    ld c,a
    ld a,b
    ld (zf_k),a             ; how many
    add a,c
    ld (zf_fin),a           ; past the last
    ld ix,zf_slots
    ld b,ZF_N
.sl:
    push bc
    ld a,(ix+ZFS_SHOWN)
    or a
    jr z,.sn
    ld a,(zf_i0)
    ld c,a
    ld a,(ix+ZFS_OF)
    cp c
    jr c,.sn
    ld hl,zf_fin
    cp (hl)
    jr nc,.sn
    ld a,(ix+ZFS_DIRTY)
    or a
    jr nz,.sd
    ld (ix+ZFS_C0),32
    ld (ix+ZFS_C1),0
    ld (ix+ZFS_L0),255
    ld (ix+ZFS_L1),0
.sd:
    ld (ix+ZFS_DIRTY),1
    ld a,(ix+ZFS_OF)
    ld c,(ix+ZFS_OX)
    ld b,(ix+ZFS_OY)
    call zf_unite
    ld (ix+ZFS_SHOWN),0
.sn:
    ld de,ZFS_SIZE
    add ix,de
    pop bc
    djnz .sl
    ld a,(rv_bank)
    ld (zf_home),a
.fr:
    ld a,(zf_i0)
    call zf_fe
    push hl
    pop iy
    ld a,(iy+7)             ; its crop's x and its mirrored x, swapped
    ld c,(iy+8)
    ld (iy+8),a
    ld (iy+7),c
    ld a,(iy+6)             ; its bytes another frame's (the same picture,
    and 2                   ; kept once): mirrored as that one is turned
    jp nz,.frn
    ld a,(iy+3)
    ld ixh,a                ; IXH: its bytes a line
    ld a,(iy+4)
    ld ixl,a                ; IXL: its lines
    ld a,(iy+0)
    call zf_map
    ld l,(iy+1)             ; its copy (the one: shifts 1)
    ld h,(iy+2)
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    ld b,ZF_REVP            ; the bits reversed: this bank's table
    ld a,(iy+0)
    cp ZF_BBANK
    jr nz,.rp
    ld b,ZF_REVB            ; (the backdrop's bank: after its copy)
.rp:
;@if ZFRUNS
    ld a,(iy+6)
    and 4
    jp nz,.rtn
;@endif
    ld a,(iy+6)
    or a
    jr z,.mln
.ln:
    ; no mask: a line's first byte (wb - s - n), its n bytes backwards
    ld a,ixh
    sub (hl)
    inc hl
    ld c,(hl)
    sub c
    dec hl
    ld (hl),a
    inc hl
    inc hl
    ld a,c
    or a
    jr z,.lnx
    ld d,h
    ld e,l
    dec a
    add a,e
    ld e,a
    adc a,d
    sub e
    ld d,a                  ; DE: its last
    push de
    ld a,c
    srl a
    jr z,.nm
    ld iyl,a                ; the pairs, swapped
.np:
    ld c,(hl)
    ld a,(bc)
    ld iyh,a
    ld a,(de)
    ld c,a
    ld a,(bc)
    ld (hl),a
    ld a,iyh
    ld (de),a
    inc hl
    dec de
    dec iyl
    jr nz,.np
.nm:
    ld a,l                  ; (n odd: the middle one, in place)
    cp e
    jr nz,.nd
    ld c,(hl)
    ld a,(bc)
    ld (hl),a
.nd:
    pop hl
    inc hl                  ; the next line
.lnx:
    dec ixl
    jr nz,.ln
;@if ZFRUNS
    jp .frn                 ; (the runs' turn in between: far)
;@else
    jr .frn
;@endif
.mln:
    ; masked: each of the n a mask byte and a picture byte
    ld a,ixh
    sub (hl)
    inc hl
    ld c,(hl)
    sub c
    dec hl
    ld (hl),a
    inc hl
    inc hl
    ld a,c
    or a
    jr z,.mlnx
    ld d,h
    ld e,l
    dec a
    add a,a
    add a,e
    ld e,a
    adc a,d
    sub e
    ld d,a                  ; DE: its last (its mask byte)
    inc de
    push de
    dec de
    ld a,c
    srl a
    jr z,.mm
    ld iyl,a
.mp:
    ld c,(hl)               ; the masks
    ld a,(bc)
    ld iyh,a
    ld a,(de)
    ld c,a
    ld a,(bc)
    ld (hl),a
    ld a,iyh
    ld (de),a
    inc hl
    inc de
    ld c,(hl)               ; the pictures
    ld a,(bc)
    ld iyh,a
    ld a,(de)
    ld c,a
    ld a,(bc)
    ld (hl),a
    ld a,iyh
    ld (de),a
    inc hl
    dec de
    dec de
    dec de
    dec iyl
    jr nz,.mp
.mm:
    ld a,l
    cp e
    jr nz,.md
    ld c,(hl)
    ld a,(bc)
    ld (hl),a
    inc hl
    ld c,(hl)
    ld a,(bc)
    ld (hl),a
.md:
    pop hl
    inc hl
.mlnx:
    dec ixl
    jr nz,.mln
;@if ZFRUNS
    jp .frn
.rtn:
    ; in runs: each run's first mirrored (wb - f - n), its lines' bytes
    ; backwards, their bits reversed
    ld a,(hl)
    inc hl
    ld c,0
    cp 0xFF
    jr z,.rte
    ld c,a                  ; the header
    and 15
    inc a
    ld e,a                  ; n
    ld a,c
    rrca
    rrca
    rrca
    rrca
    and 15
    add a,e
    ld d,a                  ; f + n
    ld a,ixh
    sub d                   ; wb - f - n
    rlca
    rlca
    rlca
    rlca
    ld d,a
    ld a,c
    and 15
    or d
    dec hl
    ld (hl),a
    inc hl
    ld c,e
.rte:
    ld a,c
    ld (zf_rb),a            ; its lines' bytes
    ld a,(hl)               ; its lines
    inc hl
    ld (zf_ru),a
    ld e,a
    ld a,ixl
    sub e
    ld ixl,a
    ld a,(zf_rb)
    or a
    jr z,.rtz
.rtl:
    ld a,(zf_rb)
    ld c,a
    ld d,h
    ld e,l
    dec a
    add a,e
    ld e,a
    adc a,d
    sub e
    ld d,a                  ; DE: its last
    push de
    ld a,c
    srl a
    jr z,.rtm
    ld iyl,a                ; the pairs, swapped
.rtp:
    ld c,(hl)
    ld a,(bc)
    ld iyh,a
    ld a,(de)
    ld c,a
    ld a,(bc)
    ld (hl),a
    ld a,iyh
    ld (de),a
    inc hl
    dec de
    dec iyl
    jr nz,.rtp
.rtm:
    ld a,l                  ; (n odd: the middle one, in place)
    cp e
    jr nz,.rtd
    ld c,(hl)
    ld a,(bc)
    ld (hl),a
.rtd:
    pop hl
    inc hl                  ; the next line
    ld a,(zf_ru)
    dec a
    ld (zf_ru),a
    jr nz,.rtl
.rtz:
    ld a,ixl
    or a
    jr nz,.rtn
;@endif
.frn:
    ld hl,zf_i0
    inc (hl)
    ld hl,zf_k
    dec (hl)
    jp nz,.fr
    ld a,(zf_home)
    jp zf_map
