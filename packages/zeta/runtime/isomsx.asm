; Zeta's isometric worlds on the MSX (SPEC C14, mynos-3rsx.54): the
; routines that differ from iso.asm's, which these replace (gen.ml reads
; this file after it, on the MSX only).
;
; The same picture as iso.asm's zi_rect, byte for byte, in less time:
; - only the cells whose picture meets the rectangle are looked at: each
;   diagonal's lines and columns are bounded before its cells are read;
; - a block's empty first and last lines are not drawn (zi_btrim, made by
;   zt: its first line with something, how many, where they are);
; - they are looked for once: the flat ones drawn as they are found, the
;   others listed (in the end of zi_buf, when the rectangle leaves room:
;   no RAM of its own), then drawn with the objects; a rectangle too large
;   for that (a whole room's) in two passes, as iso.asm's;
; - the objects of a diagonal are looked for only where there are some;
; - a picture's lines are read with pop (a mask and a picture at a time),
;   one loop for each width, the interrupts off meanwhile (a picture at
;   a time: 10,000 T for the largest, 48 lines of 4 bytes).

;@@ zi_rect
;@deps zi_vars zi_ovars zi_mul zi_blk zi_robjs zi_rupto zi_vout
;@ram zi_u0 2
;@ram zi_u 2
;@ram zi_ps 2
;@ram zi_h 1
;@ram zi_h28 1
;@ram zi_lo 1
;@ram zi_hi 1
;@ram zi_ul 1
;@ram zi_cn 1
;@ram zi_x 1
;@ram zi_onx 1
;@ram zi_lp 2
; the rectangle [zi_rc0, zi_rc1) x [zi_rl0, zi_rl1) drawn again: in
; zi_buf, the flat blocks, then the others and the objects by depth, then
; copied to the screen. Clobbers IX, IY, the other set
zi_rect:
    ld a,(zi_rc0)
    ld b,a
    ld a,(zi_rc1)
    sub b
    ret c
    ret z
    ld (zi_pitch),a
    ld c,a
    ld a,(zi_rl0)
    ld b,a
    ld a,(zi_rl1)
    sub b
    ret c
    ret z
    ld e,a
    ld a,c
    call zi_mul             ; its bytes
    ld a,h                  ; (a rectangle larger than the buffer: cut)
    cp ZI_BUF/256
    jr c,.fits
    ld a,(zi_pitch)
    ld e,a
    ld hl,ZI_BUF
    ld b,0
.cut:
    or a
    sbc hl,de
    jr c,.cutted
    inc b
    jr .cut
.cutted:
    ld a,(zi_rl0)
    add a,b
    ld (zi_rl1),a
    ld hl,ZI_BUF
.fits:
    ld de,4*ZI_X*ZI_Y*ZI_Z+16-ZI_BUF ; room for the list after it?
    push hl
    add hl,de
    ld a,0
    jr c,.two
    ld a,2
.two:
    ld (zi_pass),a
    pop hl
    ld de,15                ; the buffer cleared (paper), 16 bytes at a time
    add hl,de
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld b,h                  ; B = the bytes / 16, rounded up
    ld l,h
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zi_buf
    add hl,de
    ld de,0
    ld (zi_sp),sp
    di
    ld sp,hl
.clr:
    push de
    push de
    push de
    push de
    push de
    push de
    push de
    push de
    djnz .clr
    ld sp,(zi_sp)
    ei
    ; u: a block's first line + 28 - rl0: it meets the rectangle's zi_h
    ; lines when 0 < u < zi_h + 28. The floor's block on the diagonal 0:
    ; OY - 12 + 28 - rl0; 8 more each diagonal, 12 less each layer
    ld a,(zi_rl0)
    ld c,a
    ld a,(zi_rl1)
    sub c
    ld (zi_h),a
    add a,28
    ld (zi_h28),a
    ld b,0
    ld hl,ZI_OY+16
    or a
    sbc hl,bc
    ld (zi_u0),hl
    ; the columns: a block's are [OXB - 2 + 2 d, OXB + 2 + 2 d), d = cx -
    ; cy = 2 cx - s: d from (rc0 - OXB) / 2 to (rc1 - OXB + 1) / 2 (down)
    ld a,(zi_rc0)
    sub ZI_OXB
    sra a
    inc a
    ld (zi_lo),a            ; (+ 1: cx's lowest rounds up)
    ld a,(zi_rc1)
    sub ZI_OXB-1
    sra a
    ld (zi_hi),a
    ld hl,zi_buf+ZI_BUF-4*ZI_X*ZI_Y*ZI_Z
    ld (zi_lp),hl
    ld a,255                ; no objects while the flat ones are drawn
    ld (zi_onx),a
    ; zi_pass: 0 the flat blocks; 1 the others and the objects; 2 the flat
    ; ones, the others listed
.pass:
    ld hl,(zi_cells)
    ld (zi_ps),hl
    ld hl,(zi_u0)
    xor a
    ld (zi_s),a
.first:                     ; the diagonals all above the rectangle
    bit 7,h
    jr nz,.above
    ld a,h
    or l
    jr nz,.s
.above:
    ld de,8
    add hl,de
    push hl
    ld hl,(zi_ps)
    ld e,ZI_X
    add hl,de
    ld (zi_ps),hl
    pop hl
    ld a,(zi_s)
    inc a
    ld (zi_s),a
    cp ZI_X+ZI_Y-1
    jr c,.first
    jp .done
.s:                         ; HL = its u
    ld (zi_u),hl
    ld a,(zi_s)             ; the objects on the diagonals before it
    ld hl,zi_onx
    cp (hl)
    call nc,zi_rupto
    ; the layers that meet the rectangle's lines: from the lowest whose
    ; u < zi_h + 28 while u > 0
    ld hl,(zi_u)
    ld b,ZI_Z               ; B = the layers left, HL = the cells (cy = s)
    ld de,ZI_X*ZI_Y
    ld a,h
    or a
    jr z,.u8
    push hl                 ; (u past 255: 16 bits)
    pop iy
    ld hl,(zi_ps)
.far:
    add hl,de
    dec b
    jp z,.done              ; all below it, and the next ones too
    push de
    ld de,-12
    add iy,de
    pop de
    ld a,iyh
    or a
    jr nz,.far
    ld a,(zi_h28)
    ld c,a
    ld a,iyl
    jr .z0
.u8:
    ld a,(zi_h28)
    ld c,a
    ld a,l
    ld hl,(zi_ps)
.z0:
    cp c
    jr c,.z1
    sub 12
    add hl,de
    djnz .z0
    jp .done
.z1:
    ld c,0
.n:
    inc c
    sub 12
    jr c,.n1
    jr z,.n1
    djnz .n
.n1:
    add a,12
    ld (zi_ul),a            ; the highest's u
    ld a,c
    ld (zi_cn),a            ; how many
    ; the columns: cx from max(0, s - Y + 1, (s + lo) / 2) to min(X - 1,
    ; s, (s + hi) / 2)
    ld a,(zi_s)
    ld b,a
    ld a,(zi_hi)
    add a,b
    sra a
    jp m,.objs
    cp b
    jr c,.h1
    ld a,b
.h1:
    cp ZI_X
    jr c,.h2
    ld a,ZI_X-1
.h2:
    ld c,a                  ; C = the last
    ld a,(zi_lo)
    add a,b
    sra a
    jp p,.l1
    xor a
.l1:
    ld e,a
    ld a,b
    sub ZI_Y-1
    jr nc,.l2
    xor a
.l2:
    cp e
    jr nc,.l3
    ld a,e
.l3:
    ld e,a                  ; E = the first
    ld a,c
    sub e
    jp c,.objs
    inc a
    ld c,a                  ; C = how many
    ; its first column in the rectangle: OXB - 2 + 4 cx - 2 s - rc0
    ld a,(zi_rc0)
    neg
    add a,ZI_OXB-2
    sub b
    sub b
    ld d,a
    ld a,e
    add a,a
    add a,a
    add a,d
    ld (zi_x),a
    ; its cells: cy X + cx = s X - cx (X - 1)
    ld b,c
    ld a,e
    ld de,1-ZI_X
    or a
    jr z,.col
.c0:
    add hl,de
    dec a
    jr nz,.c0
.col:
    push bc
    push hl
    ld a,(zi_cn)
    ld b,a
    ld de,ZI_X*ZI_Y
.cell:
    ld a,(hl)
    add hl,de
    or a
    jr nz,.hit
.back:
    djnz .cell
    pop hl
    ld de,1-ZI_X
    add hl,de
    ld a,(zi_x)
    add a,4
    ld (zi_x),a
    pop bc
    djnz .col
.objs:
    ld hl,(zi_ps)
    ld de,ZI_X
    add hl,de
    ld (zi_ps),hl
    ld hl,(zi_u)
    ld e,8
    add hl,de
    ld a,(zi_s)
    inc a
    ld (zi_s),a
    cp ZI_X+ZI_Y-1
    jp c,.s
.done:
    ld a,(zi_pass)
    dec a
    jr z,.last
    push af
    ld a,255                ; the first diagonal with an object
    call zi_robjs
    pop af
    jp p,.list
    ld a,1
    ld (zi_pass),a
    jp .pass
.list:                      ; the blocks listed, each after the objects of
    ld hl,(zi_lp)           ; the diagonals before its own
    ld (hl),255
    ld hl,zi_buf+ZI_BUF-4*ZI_X*ZI_Y*ZI_Z
.e:
    ld a,(hl)
    inc a
    jr z,.last
    dec a
    ld de,zi_onx
    ex de,hl
    cp (hl)
    ex de,hl
    push hl
    call nc,zi_rupto
    pop hl
    inc hl
    ld c,(hl)
    inc hl
    ld a,(hl)
    ld (zi_x),a
    inc hl
    ld a,(hl)
    inc hl
    push hl
    call zi_blk
    pop hl
    jr .e
.last:
    ld a,255                ; the objects left
    call zi_rupto
    jp zi_vout
.hit:
    ld c,a                  ; (B = the layers from it up, C = the block)
    push bc
    exx
    pop bc
    ld a,b                  ; its u: zi_ul + 12 (B - 1)
    dec a
    add a,a
    add a,a
    ld b,a
    add a,a
    add a,b
    ld b,a
    ld a,(zi_ul)
    add a,b
    ld b,a
    ld l,c
    ld h,0
    ld de,zi_bflags
    add hl,de
    bit 0,(hl)
    ld a,(zi_pass)
    jr nz,.flat
    dec a
    jr z,.draw
    jp m,.no
    ld hl,(zi_lp)           ; listed: its diagonal, itself, its column, its u
    ld a,(zi_s)
    ld (hl),a
    inc hl
    ld (hl),c
    inc hl
    ld a,(zi_x)
    ld (hl),a
    inc hl
    ld (hl),b
    inc hl
    ld (zi_lp),hl
.no:
    exx
    jp .back
.flat:
    dec a
    jr z,.no
.draw:
    ld a,b
    call zi_blk
    exx
    jp .back

;@@ zi_blk
;@deps zi_ovars zi_go
;@if ZIFACE
;@deps zi_fsel zi_fpaint zi_fvars
;@endif
;@if ZIBLK
;@deps zi_mapb
;@ram zi_kbank 1
;@endif
; a block, C (1 on), at the column zi_x of the rectangle, A its u (its
; first line + 28 - rl0): its lines with something (zi_btrim: db the
; first, how many; dw where they are) drawn in zi_buf. A painted one
; (ZIFACE, mynos-4zav.77.1): its base, then its face painted over it in
; the buffer (iso.asm's zi_fpaint, as the Spectrum's zi_rect)
zi_blk:
;@if ZIFACE
    ld b,a
    ld a,c
    cp ZI_FACE1
    ld a,b
    jr c,.b
    push af
    ld a,c
    call zi_fsel            ; A: its base
    ld c,a
    pop af
    push af
    call .b
    pop af
    ld l,a                  ; its top line: u - 28 + rl0 (signed)
    ld h,0
    ld de,-28
    add hl,de
    ld a,(zi_rl0)
    ld e,a
    ld d,0
    add hl,de
    ld (zi_ftop),hl
    ld a,1
    ld (zi_fmode),a
    ld a,(zi_rc0)           ; its column on the screen
    ld b,a
    ld a,(zi_x)
    add a,b
    jp zi_fpaint
.b:
;@endif
    ld b,a
    ld l,c
    ld h,0
    add hl,hl
    add hl,hl
    ld de,zi_btrim-4
    add hl,de
    ld a,b
    add a,(hl)              ; its first line with something
    inc hl
    ld c,(hl)               ; C = its lines
    inc hl
    ld e,(hl)
    inc hl
    ld d,(hl)               ; DE = its bytes
    sub 28
    jr nc,.in
    neg                     ; those above the rectangle left out
    ld b,a
    ld a,c
    sub b
    ret c
    ret z
    ld c,a
    ld a,b
    add a,a
    add a,a
    add a,a
    add a,e
    ld e,a
    jr nc,.nc
    inc d
.nc:
    ld b,0                  ; B = the rectangle's line
    jr .cols
.in:
    ld b,a
    ld a,(zi_h)             ; and those below it
    sub b
    ret c
    ret z
    cp c
    jr nc,.cols
    ld c,a
.cols:
    ld a,c
    or a
    ret z                   ; (nothing in it)
    ld a,(zi_x)
    ld h,4
;@if ZIBLK
    ; (the blocks' bank in page 2 as it is drawn, then the one there
    ; before: this runs in page 1, gen.ml)
    push af
    ld a,(rv_bank)
    ld (zi_kbank),a
    ld a,ZI_BLKB
    call zi_mapb
    pop af
    call zi_go
    ld a,(zi_kbank)
    jp zi_mapb
;@else
    jp zi_go
;@endif

;@@ zi_go
;@deps zi_ovars zi_mul
;@ram zi_sp 2
; a picture's C lines (1 on), H bytes wide (2-4), its bytes from DE (a mask,
; a picture), into zi_buf at the line B, the column A (signed: clipped to
; the rectangle's columns). Clobbers IX, IY
zi_go:
    ld ixl,c
    or a
    jp m,.left
    ld l,a                  ; L = the column
    ld a,(zi_pitch)
    sub l
    ret c
    ret z
    cp h
    jr c,.n                 ; A = the bytes drawn
    ld a,h
    jr .n
.left:
    ld l,a                  ; - the bytes left out
    add a,h
    ret z
    ret nc
    ld c,a                  ; (the bytes drawn)
    ld a,l
    neg
    add a,a
    add a,e
    ld e,a
    jr nc,.nc
    inc d
.nc:
    ld l,0
    ld a,(zi_pitch)         ; (a rectangle narrower than what is left)
    cp c
    jr c,.n
    ld a,c
.n:
    ld c,a                  ; the loop: .tab + 8 (H - 2) + 2 (A - 1)
    ld a,h
    add a,a
    add a,a
    add a,c
    add a,a
    push hl
    ld hl,.tab-18
    add a,l
    ld l,a
    jr nc,.nt
    inc h
.nt:
    ld a,(hl)
    ld iyl,a
    inc hl
    ld a,(hl)
    ld iyh,a
    pop hl
    ld a,(zi_pitch)         ; the destination: zi_buf + line x pitch + column
    ld h,c
    push hl
    push de
    cp 32
    jr z,.p32
    ld e,b
    call zi_mul
    jr .d
.p32:
    ld l,b
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
.d:
    ld de,zi_buf
    add hl,de
    pop de
    pop bc
    ld a,(zi_pitch)
    sub b
    inc a                   ; (the step to the next line)
    ld b,0
    add hl,bc
    ex de,hl
    ld (zi_sp),sp
    di
    ld sp,hl
    ex de,hl
    ld e,a
    ld d,b
    jp (iy)
.end:
    ld sp,(zi_sp)
    ei
    ret
.tab:
    dw .r11,.r20,0,0      ; 2 bytes wide
    dw .r12,.r21,.r30,0      ; 3 bytes wide
    dw .r13,.r22,.r31,.r40      ; 4 bytes wide
; (.rNK: N bytes drawn, K left out)
.r11:
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    pop bc
    add hl,de
    dec ixl
    jp nz,.r11
    jp .end
.r12:
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    pop bc
    pop bc
    add hl,de
    dec ixl
    jp nz,.r12
    jp .end
.r13:
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    pop bc
    pop bc
    pop bc
    add hl,de
    dec ixl
    jp nz,.r13
    jp .end
.r20:
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    inc hl
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    add hl,de
    dec ixl
    jp nz,.r20
    jp .end
.r21:
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    inc hl
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    pop bc
    add hl,de
    dec ixl
    jp nz,.r21
    jp .end
.r22:
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    inc hl
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    pop bc
    pop bc
    add hl,de
    dec ixl
    jp nz,.r22
    jp .end
.r30:
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    inc hl
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    inc hl
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    add hl,de
    dec ixl
    jp nz,.r30
    jp .end
.r31:
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    inc hl
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    inc hl
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    pop bc
    add hl,de
    dec ixl
    jp nz,.r31
    jp .end
.r40:
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    inc hl
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    inc hl
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    inc hl
    pop bc
    ld a,(hl)
    and c
    or b
    ld (hl),a
    add hl,de
    dec ixl
    jp nz,.r40
    jp .end

;@@ zi_rupto
;@deps zi_vars zi_ovars zi_robjs
; the objects on the diagonals before A, from the back to the front
zi_rupto:
    ld hl,zi_onx
    cp (hl)
    ret z
    ret c
    push af
    ld a,(hl)
    call zi_robjs
    pop af
    jr zi_rupto

;@@ zi_robjs
;@deps zi_vars zi_ovars zi_go zi_mul
;@if ZIBANKS
;@deps zi_mapb
;@ram zi_obank 1
;@ram zi_ohome 1
;@endif
;@ram zi_od 1
; the objects on the diagonal A (the last one: those past it too), into the
; buffer; zi_onx = the next diagonal with some (255: none). A 255: the
; first one only looked for
zi_robjs:
    ld (zi_od),a
    ld a,255
    ld (zi_onx),a
    ld ix,zi_objs
    ld b,ZI_OBJS
.o:
    ld a,(ix+ZIO_USED)
    or a
    jr z,.next
    ld a,(ix+ZIO_KEY)
    cp ZI_X+ZI_Y-1
    jr c,.k
    ld a,ZI_X+ZI_Y-1
.k:
    ld c,a
    ld a,(zi_od)
    inc a                   ; (from -1: the first one looked for)
    cp c
    jr z,.later
    jr c,.later
    dec a
    cp c
    jr z,.draw
    jr .next
.later:
    ld a,c
    ld hl,zi_onx
    cp (hl)
    jr nc,.next
    ld (hl),a
.next:
    ld de,ZIO_SIZE
    add ix,de
    djnz .o
    ret
.draw:
    push bc
    push ix
    call .one
    pop ix
    pop bc
    jr .next
.one:
    ld l,(ix+ZIO_PIC)       ; its width and height: zi_pics + 8 A + 2
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zi_pics+2
    add hl,de
    ld a,(hl)
    ld (zi_bw),a
    inc hl
    ld c,(hl)               ; C = its lines
;@if ZIBANKS
    inc hl                  ; (its bank: the entry's eighth byte)
    inc hl
    inc hl
    inc hl
    ld a,(hl)
    ld (zi_obank),a
;@endif
    ld l,(ix+ZIO_TOP)       ; its first line in the rectangle
    ld h,(ix+ZIO_TOP+1)
    ld a,(zi_rl0)
    ld e,a
    ld d,0
    or a
    sbc hl,de
    ld e,(ix+ZIO_SRC)
    ld d,(ix+ZIO_SRC+1)
    ld a,h
    or a
    jr z,.in
    inc a
    ret nz                  ; (far away)
    ld a,l                  ; those above the rectangle left out
    neg
    ret z
    cp c
    ret nc
    ld b,a
    ld a,c
    sub b
    ld c,a
    push de
    ld a,(zi_bw)            ; (their bytes: 2 bw each)
    add a,a
    ld e,b
    call zi_mul
    pop de
    add hl,de
    ex de,hl
    ld b,0
    jr .cols
.in:
    ld b,l
    ld a,(zi_h)             ; and those below it
    sub b
    ret c
    ret z
    cp c
    jr nc,.cols
    ld c,a
.cols:
    ld a,(zi_bw)
    ld h,a
    ld a,(zi_rc0)
    ld l,a
    ld a,(ix+ZIO_COL)
    sub l
;@if ZIBANKS
    ; (its bank in page 2 as it is drawn, then the one there before: this
    ; runs in page 1, gen.ml; a figure in two parts composed in RAM)
    push af
    ld a,(rv_bank)
    ld (zi_ohome),a
    ld a,(zi_obank)
    call zi_mapb
    pop af
    call zi_go
    ld a,(zi_ohome)
    jp zi_mapb
;@else
    jp zi_go
;@endif

;@@ zi_vout
;@deps zi_ovars zi_mul
;@ram zi_vsrc 2
;@ram zi_vl 1
;@ram zi_vn 1
; zi_buf, the rectangle [zi_rc0, zi_rc1) x [zi_rl0, zi_rl1), to
; screen 2's patterns (at 0; the names 0 to 255 three times, as the BIOS
; leaves them). A cell's 8 lines follow each other in the VRAM: a row of
; cells at a time, each cell's lines down the buffer (30 T a byte: what
; the TMS9918 takes while it shows the screen), the address set once a
; cell, the interrupts off meanwhile. Clobbers IX, the other set
zi_vout:
    ld hl,zi_buf
    ld a,(zi_rl0)
.row:                       ; A = the line, HL = its bytes
    ld (zi_vl),a
    ld (zi_vsrc),hl
    ld b,a
    and 7
    ld c,a
    ld a,8
    sub c
    ld c,a                  ; C = the lines to the cell's end
    ld a,(zi_rl1)
    sub b
    ret z
    cp c
    jr nc,.n
    ld c,a
.n:
    ld a,c
    ld (zi_vn),a
    ld a,8                  ; the way in: 3 bytes a line left out
    sub c
    ld e,a
    add a,a
    add a,e
    ld e,a
    ld d,0
    ld ix,.u
    add ix,de
    ld a,(zi_pitch)
    ld b,a                  ; B' = the cells
    ld a,(zi_vl)            ; HL' = the address: line / 8, column x 8 + line & 7
    ld d,a
    rrca
    rrca
    rrca
    and 31
    or 0x40                 ; (to write)
    ld h,a
    ld a,(zi_rc0)
    add a,a
    add a,a
    add a,a
    ld l,a
    ld a,d
    and 7
    or l
    ld l,a
    exx
    ld hl,(zi_vsrc)
    ld a,(zi_pitch)
    dec a
    ld e,a
    ld d,0                  ; DE = the pitch - 1 (outi steps HL)
    ld c,VDP_DATA
    exx
.cell:
    di
    ld a,l
    out (VDP_CTRL),a
    ld a,h
    out (VDP_CTRL),a
    ld a,l
    add a,8
    ld l,a
    exx
    push hl
    jp (ix)
.u:
    outi
    add hl,de
    outi
    add hl,de
    outi
    add hl,de
    outi
    add hl,de
    outi
    add hl,de
    outi
    add hl,de
    outi
    add hl,de
    outi
    add hl,de
    ei
    pop hl
    inc hl
    exx
    djnz .cell
    ld a,(zi_pitch)         ; the next row of cells
    ld e,a
    ld a,(zi_vn)
    call zi_mul
    ld de,(zi_vsrc)
    add hl,de
    ld a,(zi_vn)
    ld b,a
    ld a,(zi_vl)
    add a,b
    jp .row
