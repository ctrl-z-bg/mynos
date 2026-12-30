; figmsx.asm: large sprites on the MSX's screen 2 (SPEC B2: sprite S = txt
; "F" figure (w, h) shifts 1 nomask; mynos-3rsx.55), the counterpart of
; the Spectrum's zxfig.asm: the same statements (draw, flush sprites,
; backdrop, S.turn()), the same pixels, x in steps of 8.
;
; The screen is a bitmap: screen 2, its names 0 to 255 three times, as the
; BIOS leaves them; a figure's ink is the cells' first colour (a pattern's
; 1s), ORed over what is there; the cells' colours are not touched.
; `backdrop` copies the patterns into RAM (6 KB): what the figures move
; over.
;
; The VDP takes a byte each 29 T while it shows the screen: what is
; written is what costs. So a flush writes only the cells some figure has
; ink in, or had: each column of the screen, the rows of the changed
; figures' old and new ink in it; those cells composed in a column of RAM
; (the figures' ink) and written ORed with the backdrop, 38 T a byte.
;
; A frame is kept by columns, in a MegaROM's bank: its header, for each
; column db its first line with ink, how many lines to its last; dw their
; bytes; the header of the frame mirrored after it (S.turn(): the ROM has
; both, nothing is turned but a flag). zf_frames (the home), 8 bytes a
; frame: db its bank; dw its header; db its columns, its first column's
; pixel in the frame, the same mirrored, its first line, 0.
;
; What maps a bank in page 2 runs in page 1 (gen.ml), and reads the home's
; tables with the home's bank there.

;@@ zf_vars
;@deps zt_bank_vars
;@ram zf_slots 128
;@ram zf_d 64
;@ram zf_tn 255
;@ram zf_home 1
;@ram zf_any 1
;@ram zf_c 1
;@ram zf_r0 1
;@ram zf_n 1
;@ram zf_first 1
;@ram zf_sp 2
;@ram zf_area 6655
ZFS_USED  equ 0             ; drawn this frame
ZFS_SHOWN equ 1             ; on the screen
ZFS_F     equ 2             ; drawn: its frame, x, y
ZFS_X     equ 3
ZFS_Y     equ 4
ZFS_OF    equ 5             ; shown: its frame, x, y, turned or not
ZFS_OX    equ 6
ZFS_OY    equ 7
ZFS_OT    equ 8
ZFS_COL   equ 9             ; its first column on the screen (signed), how many
ZFS_WB    equ 10
ZFS_HDR   equ 11            ; its header, its bank
ZFS_BANK  equ 13
ZFS_TOP   equ 14            ; its first line on the screen
ZFS_SIZE  equ 16
zf_d0     equ zf_d          ; each column's rows to draw: the first (255 none), the one
zf_d1     equ zf_d+32       ; after the last
zf_bg     equ (zf_area+255)&0xFF00  ; the backdrop: the patterns' copy, at a page
zf_cb     equ zf_bg+6144    ; a column's 192 lines, at a page
;@if ZFCLIP
ZF_CL     equ ZF_CLIP
;@else
ZF_CL     equ 0
;@endif
zf_vars:

;@@ zf_map
;@deps zt_bank_vars
; A = a bank, in page 2
zf_map:
    ld (rv_bank),a
    ld (0x77FF),a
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

;@@ zf_turn
;@deps zf_vars
; S.turn([f, n]): frames A .. A + B - 1 drawn the other way from now on
zf_turn:
    ld e,a
    ld d,0
    ld hl,zf_tn
    add hl,de
.t:
    ld a,(hl)
    xor 1
    ld (hl),a
    inc hl
    djnz .t
    ret

;@@ zf_backdrop
;@deps zf_vars zf_clean
; backdrop: the screen's patterns as they are now (no figure on them), the
; figures' background; the figures are drawn again at the next flush
zf_backdrop:
    ld hl,zf_bg
    ld c,0
.p:
    di                      ; 256 bytes at a time
    xor a
    out (VDP_CTRL),a
    ld a,c
    out (VDP_CTRL),a
    ld b,0
    push hl                 ; (the VDP reads the first byte ahead: 29 T)
    pop hl
.b:
    in a,(VDP_DATA)
    ld (hl),a
    inc hl
    djnz .b
    ei
    inc c
    ld a,c
    cp 24
    jr c,.p
    jp zf_clean

;@@ zf_clean
;@deps zf_vars
; no figure shown (all drawn again at the next flush), no column to draw
zf_clean:
    ld ix,zf_slots
    ld de,ZFS_SIZE
    ld b,ZF_N
.s:
    ld (ix+ZFS_SHOWN),0
    add ix,de
    djnz .s
    ld hl,zf_d0             ; no column to draw
    ld b,32
.d0:
    ld (hl),255
    inc hl
    djnz .d0
    ld b,32
.d1:
    ld (hl),0
    inc hl
    djnz .d1
    ret

;@@ zf_mark
;@deps zf_vars zf_map
; IX's figure as shown: the rows of its ink in each column of the screen
; into zf_d0, zf_d1 (the first, the one after the last)
zf_mark:
    ld a,1
    ld (zf_any),a
    ld a,(ix+ZFS_BANK)
    call zf_map
    ld l,(ix+ZFS_HDR)
    ld h,(ix+ZFS_HDR+1)
    ld b,(ix+ZFS_WB)
    ld c,(ix+ZFS_COL)
.c:
    ld a,c
    sub ZF_CL
    cp 32-2*ZF_CL
    jr nc,.off
    ld d,(hl)               ; its first line, how many
    inc hl
    ld e,(hl)
    inc hl
    inc hl
    inc hl
    ld a,e
    or a
    jr z,.next
    push hl
    ld a,(ix+ZFS_TOP)
    add a,d
    jr c,.under
    ld d,a
    dec e
    add a,e
    jr c,.big
    cp 192
    jr c,.in
.big:
    ld a,191
.in:
    rrca
    rrca
    rrca
    and 31
    inc a
    ld e,a                  ; E = the row after its last
    ld a,d
    rrca
    rrca
    rrca
    and 31                  ; A = its first
    ld hl,zf_d0
    ld d,0
    push de
    ld e,c
    add hl,de
    pop de
    cp (hl)
    jr nc,.d0
    ld (hl),a
.d0:
    ld a,l
    add a,32
    ld l,a
    jr nc,.h
    inc h
.h:
    ld a,e
    cp (hl)
    jr c,.under
    ld (hl),a
.under:
    pop hl
.next:
    inc c
    djnz .c
    jr .end
.off:
    ld de,4
    add hl,de
    inc c
    djnz .c
.end:
    ld a,(zf_home)
    jp zf_map

;@@ zf_flush
;@deps zf_vars zf_map zf_mark zf_column
; flush sprites: the cells the figures that changed leave or take, drawn
; again
zf_flush:
    ld a,(rv_bank)
    ld (zf_home),a
;@if FIGTEXT
;@else
    xor a
    ld (zf_any),a
;@endif
    ld ix,zf_slots
    ld b,ZF_N
.slot:
    push bc
    ld a,(ix+ZFS_USED)
    or (ix+ZFS_SHOWN)
    jr z,.next              ; neither drawn nor shown
    ld e,(ix+ZFS_F)         ; C = its frame turned or not
    ld d,0
    ld hl,zf_tn
    add hl,de
    ld c,(hl)
    ld a,(ix+ZFS_USED)
    cp (ix+ZFS_SHOWN)
    jr nz,.changed
    ld a,e
    cp (ix+ZFS_OF)
    jr nz,.changed
    ld a,(ix+ZFS_X)
    cp (ix+ZFS_OX)
    jr nz,.changed
    ld a,(ix+ZFS_Y)
    cp (ix+ZFS_OY)
    jr nz,.changed
    ld a,c
    cp (ix+ZFS_OT)
    jr z,.next
.changed:
    ld a,(ix+ZFS_SHOWN)     ; where it was
    or a
    push bc
    call nz,zf_mark
    pop bc
    ld a,(ix+ZFS_USED)      ; where it is now
    ld (ix+ZFS_SHOWN),a
    or a
    jr z,.next
    call .place
    call zf_mark
.next:
    ld (ix+ZFS_USED),0
    ld de,ZFS_SIZE
    add ix,de
    pop bc
    djnz .slot
    ld a,(zf_any)
    or a
    ret z
;@if FIGTEXT
    xor a                   ; (the texts' columns marked before the flush, the
    ld (zf_any),a           ; clipped ones too)
    ld c,a
;@else
    ld c,ZF_CL              ; the columns, from the left
;@endif
.col:
    ld b,0
    ld hl,zf_d1
    add hl,bc
    ld a,(hl)
    or a
    call nz,zf_column
    inc c
    ld a,c
;@if FIGTEXT
    cp 32
;@else
    cp 32-ZF_CL
;@endif
    jr c,.col
    ld a,(zf_home)
    jp zf_map
.place:
    ld (ix+ZFS_OT),c
    ld a,(ix+ZFS_X)
    ld (ix+ZFS_OX),a
    ld a,(ix+ZFS_Y)
    ld (ix+ZFS_OY),a
    ld a,(ix+ZFS_F)
    ld (ix+ZFS_OF),a
    ld l,a                  ; its entry: zf_frames + 8 F
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zf_frames
    add hl,de
    ld a,(hl)
    ld (ix+ZFS_BANK),a
    inc hl
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld a,(hl)
    ld (ix+ZFS_WB),a
    inc hl
    ld b,(hl)               ; its first column's pixel
    inc hl
    bit 0,c
    jr z,.asis
    ld b,(hl)               ; turned: the mirrored frame's
    add a,a                 ; and header, 4 bytes a column further
    add a,a
    add a,e
    ld e,a
    jr nc,.asis
    inc d
.asis:
    ld (ix+ZFS_HDR),e
    ld (ix+ZFS_HDR+1),d
    inc hl
    ld a,(ix+ZFS_Y)
    add a,(hl)
    jr nc,.y
    ld a,255
.y:
    ld (ix+ZFS_TOP),a
    ld a,(ix+ZFS_X)
    add a,b
    rra                     ; (its 9 bits / 8)
    rrca
    rrca
    and 63
;@if ZFCLIP
    sub 8                   ; (x biased by 64)
;@endif
    ld (ix+ZFS_COL),a
    ret

;@@ zf_column
;@deps zf_vars zf_map
; the screen's column C, its rows zf_d0 to zf_d1 (HL = zf_d1 + C): the
; figures' ink in it, over the backdrop, to the VDP. C kept
zf_column:
    ld b,(hl)               ; the rows, taken
    ld (hl),0
    ld a,l
    sub 32
    ld l,a
    jr nc,.h
    dec h
.h:
    ld a,(hl)
    ld (hl),255
    ld (zf_r0),a
    ld e,a
    ld a,b
    sub e
    ret c
    ret z
    ld (zf_n),a
    ld a,c
    ld (zf_c),a
    ; those rows of the column cleared
    ld a,b
    add a,a
    add a,a
    add a,a
    ld l,a
    ld h,zf_cb/256
    ld a,(zf_n)
    ld b,a
    ld de,0
    ld (zf_sp),sp
    di
    ld sp,hl
.clr:
    push de
    push de
    push de
    push de
    djnz .clr
    ld sp,(zf_sp)
    ei
    xor a
    ld (zf_first),a
;@if FIGTEXT
    ld a,(zf_c)             ; (a clipped column: no figure in it)
    sub ZF_CL
    cp 32-2*ZF_CL
    jr nc,.cells
;@endif
    ; the figures, in their slots' order
    ld ix,zf_slots
    ld b,ZF_N
.fig:
    ld a,(ix+ZFS_SHOWN)
    or a
    jr z,.none
    ld a,(zf_c)
    sub (ix+ZFS_COL)
    cp (ix+ZFS_WB)
    jr nc,.none
    push bc
    call .ink
    pop bc
.none:
    ld de,ZFS_SIZE
    add ix,de
    djnz .fig
    ; the cells: the column ORed with the backdrop
.cells:
    ld a,(zf_r0)
    ld d,a
    add a,a
    add a,a
    add a,a
    ld l,a
    ld h,zf_cb/256
    ld a,d
    add a,zf_bg/256
    ld d,a
    ld a,(zf_c)
    add a,a
    add a,a
    add a,a
    ld e,a                  ; DE = the backdrop's; the VRAM's: D - zf_bg/256, E
    ld c,(0x40-zf_bg/256)&0xFF ; (to write)
    ld a,(zf_n)
    ld b,a
.cell:
    di
    ld a,e
    out (VDP_CTRL),a
    ld a,d
    add a,c
    out (VDP_CTRL),a
    nop
    dup 7
    ld a,(de)
    or (hl)
    out (VDP_DATA),a
    inc e
    inc l
    edup
    ld a,(de)
    or (hl)
    out (VDP_DATA),a
    ei
    inc l
    ld a,e
    sub 7
    ld e,a
    inc d
    djnz .cell
    ld a,(zf_c)
    ld c,a
    ld b,0
    ret
.ink:                       ; IX's column A into the column of RAM
    add a,a
    add a,a
    add a,(ix+ZFS_HDR)
    ld l,a
    ld a,(ix+ZFS_HDR+1)
    adc a,0
    ld h,a
    ld a,(ix+ZFS_BANK)
    call zf_map
    ld a,(hl)
    inc hl
    ld c,(hl)               ; C = its lines
    inc hl
    inc c
    dec c
    ret z
    add a,(ix+ZFS_TOP)
    ret c
    ld e,a                  ; E = its first line
    ld a,192                ; (the screen's last)
    sub e
    ret c
    ret z
    cp c
    jr nc,.all
    ld c,a
.all:
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a                  ; HL = its bytes
    ld d,zf_cb/256
    ld a,(zf_first)
    or a
    jr nz,.or
    inc a
    ld (zf_first),a
    ld b,0                  ; the first figure: copied
    ld a,c
    neg
    and 15
    add a,a
    push hl
    ld hl,.ldi
    add a,l
    ld l,a
    jr nc,.nc
    inc h
.nc:
    ex (sp),hl
    ret
.ldi:
    dup 16
    ldi
    edup
    jp pe,.ldi
    ret
.or:
    ld b,c                  ; one more: ORed
.o:
    ld a,(de)
    or (hl)
    ld (de),a
    inc hl
    inc e
    djnz .o
    ret

; ---- backdrop tiles (mynos-3rsx.56): the tiles and the texts of a tile
; screen as the figures' background, and the texts written after it.
; The first one makes the screen a bitmap: the 256 glyphs kept in the
; sprites' patterns (0x3800: a game with it has no hardware sprites), 1s
; for ink (a tile's line whose first colour is the paper, `color`'s second,
; turned over); the RAM's copy drawn from the names; the names 0 to 255;
; the colours all black, the program's to lay. From then on a text is drawn
; in the RAM's copy, its cells marked: the next flush sends them, under the
; figures. `cls` blacks the colours; a `screen` statement ends it.

;@@ zf_tvars
;@ram zf_on 1
; 1: the screen is that bitmap
zf_tvars:

;@@ zf_tiles
;@deps zf_vars zf_tvars zf_clean zf_show zf_draw zf_black rt_vram_rd rt_vram_wr
zf_tiles:
    ld a,(zf_on)
    or a
    jp nz,.again
    inc a
    ld (zf_on),a
    ld a,(BAKCLR)
    and 15
    ld (zf_first),a         ; the paper
    ld hl,0
.g:                         ; a glyph: its lines, their colours
    di
    call rt_vram_rd
    ld de,zf_cb
    ld b,8
    nop
.r1:
    in a,(VDP_DATA)
    ld (de),a
    inc e
    djnz .r1
    set 5,h
    call rt_vram_rd
    res 5,h
    push hl
    ld hl,zf_cb
    ld b,8
.r2:
    in a,(VDP_DATA)
    ld c,a
    rrca
    rrca
    rrca
    rrca
    and 15
    ld e,a
    ld a,(zf_first)
    cp e
    jr nz,.k
    ld a,c
    and 15
    cp e
    jr z,.k                 ; (one colour: as it is)
    ld a,(hl)
    cpl
    ld (hl),a
.k:
    inc l
    djnz .r2
    pop hl
    push hl
    ld a,h
    or 0x38
    ld h,a
    call rt_vram_wr
    ld hl,zf_cb
    ld bc,0x0800+VDP_DATA
.w:
    outi
    jp nz,.w
    pop hl
    ei
    ld de,8
    add hl,de
    bit 3,h
    jr z,.g
    call zf_black
    ld hl,(NAMBAS)          ; the cells
    ld de,zf_bg
.c:
    di
    call rt_vram_rd
    inc hl
    push hl
    ex de,hl
    push hl
    in a,(VDP_DATA)
    call zf_draw
    ei
    pop hl
    ld de,8                 ; (32 cells of 8 bytes: a page a row)
    add hl,de
    ex de,hl
    pop hl
    ld a,d
    cp zf_bg/256+24
    jr c,.c
    ld hl,(NAMBAS)
    di
    call rt_vram_wr
    ld c,3
    xor a
    ld b,a
.n:
    out (VDP_DATA),a
    inc a
    nop
    djnz .n
    dec c
    jr nz,.n
    ei
.again:
    call zf_clean
    jp zf_show

;@@ zf_show
;@deps zf_vars rt_vram_wr
; the RAM's copy to the screen, all of it
zf_show:
    ld de,0
    ld hl,zf_bg
.p:
    di
    ex de,hl
    call rt_vram_wr
    ex de,hl
    ld bc,VDP_DATA          ; (B 0: 256)
.o:
    outi
    jp nz,.o
    ei
    inc d
    ld a,d
    cp 24
    jr c,.p
    ret

;@@ zf_black
;@deps rt_vfill
; the cells' colours: black on black
zf_black:
    ld hl,0x2000
.p:
    push hl
    ld bc,256
    ld e,0x11
    di
    call rt_vfill
    ei
    pop hl
    inc h
    ld a,h
    cp 0x38
    jr c,.p
    ret

;@@ zf_draw
;@deps zf_vars rt_vram_rd
; glyph A into the RAM's copy, HL its first line (column by column of a
; row, 8 lines a cell; it may begin at any line). DI. A, B, HL lost.
; With the cells (game … cells, msxcell.asm: Knossos's duel) the glyph
; from their glyph pages (ZX_GL), the tiles loaded there
zf_draw:
;@if CELLFIG
    push de
    ld e,a
    ld d,ZX_GL >> 8
    ld b,8
.g: ld a,(de)
    ld (hl),a
    inc d
    inc l
    ld a,l
    and 7
    jr nz,.gn
    ld a,l
    sub 8
    ld l,a
    inc h
.gn:
    djnz .g
    pop de
    ret
;@endif
    push hl
    ld l,a
    ld h,7
    add hl,hl
    add hl,hl
    add hl,hl               ; 0x3800 + 8 A
    call rt_vram_rd
    pop hl
    ld b,8
.l:
    in a,(VDP_DATA)
    ld (hl),a
    inc l
    ld a,l
    and 7
    jr nz,.n
    ld a,l
    sub 8
    ld l,a
    inc h
.n:
    djnz .l
    ret

;@@ zf_dirty
;@deps zf_vars
; the cell of row D, column E changed: drawn at the next flush. A lost
zf_dirty:
    push hl
    ld a,1
    ld (zf_any),a
    ld hl,zf_d0
    ld a,e
    add a,l
    ld l,a
    jr nc,.a
    inc h
.a:
    ld a,d
    cp (hl)
    jr nc,.b
    ld (hl),a
.b:
    ld a,l
    add a,32
    ld l,a
    jr nc,.c
    inc h
.c:
    ld a,d
    inc a
    cp (hl)
    jr c,.d
    ld (hl),a
.d:
    pop hl
    ret

;@@ zf_putc
;@deps zf_vars zf_draw zf_dirty
;@ram rv_txtpos 2
; the text cursor's cell shows A; the cursor on. DI
zf_putc:
    push hl
    push de
    push bc
    ld c,a
    ld hl,(rv_txtpos)
    ld a,l
    and 31
    ld e,a
    ld a,l
    rlca
    rlca
    rlca
    and 7
    ld d,a
    ld a,h
    and 3
    add a,a
    add a,a
    add a,a
    or d
    ld d,a
    inc hl
    ld (rv_txtpos),hl
    call zf_dirty
    ld a,d
    add a,zf_bg/256
    ld h,a
    ld a,e
    add a,a
    add a,a
    add a,a
    ld l,a
    ld a,c
    call zf_draw
    pop bc
    pop de
    pop hl
    ret
