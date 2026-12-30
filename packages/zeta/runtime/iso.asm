; Zeta's isometric worlds on the ZX Spectrum (SPEC C14, mynos-ovtn.1): the
; rooms of a `world W = iso`, drawn as Ultimate's Filmation drew them.
;
; A room is a box of cells, ZI_X across, ZI_Y deep, ZI_Z high, its bytes
; layer by layer from the floor up, each layer ZI_Y rows of ZI_X cells: a
; cell is 0 (empty) or a block (1-255). A block's picture is 32 pixels
; wide and 28 lines high (its top, a diamond 32 x 16, and its sides, 12
; high), 4 bytes a line, each byte a mask and a picture (the screen's byte
; ANDed with the mask, then ORed with the picture): 224 bytes a block, at
; zi_blocks (block 1 first). The cell (cx, cy, cz) is shown with its
; picture's left at column ZI_OXB + 2 (cx - cy) - 2 (bytes: whole ones),
; its first line at ZI_OY + 8 (cx + cy) - 12 (cz + 1), which may be above
; the screen (those lines are left out). Equates from zt: ZI_X, ZI_Y,
; ZI_Z, ZI_OXB, ZI_OY, ZI_ATTR (the room's colours); zi_rooms_addr: each
; room's cells.

;@@ zi_vars
;@ram zi_cells 2
;@ram zi_src 2
;@ram zi_s 1
;@ram zi_cx 1
;@ram zi_cy 1
;@ram zi_cz 1
;@ram zi_col 1

;@@ zi_cell
;@deps zi_vars
; the block at (zi_cx, zi_cy, zi_cz) of the room at zi_cells: A
zi_cell:
    ld hl,(zi_cells)
    ld a,(zi_cz)
    or a
    jr z,.y
    ld b,a
    ld de,ZI_X*ZI_Y
.z:
    add hl,de
    djnz .z
.y:
    ld a,(zi_cy)
    or a
    jr z,.x
    ld b,a
    ld de,ZI_X
.yy:
    add hl,de
    djnz .yy
.x:
    ld a,(zi_cx)
    ld e,a
    ld d,0
    add hl,de
    ld a,(hl)
    ret

;@@ zi_block
;@deps zi_vars zx_ula_addr
;@if ZIFACE
;@deps zi_fsel zi_fpaint
;@endif
;@if ZIBLK
;@deps zi_mapb
;@ram zi_bhome 1
;@endif
; A = a block (1-255): drawn at the cell (zi_cx, zi_cy, zi_cz) through its
; mask, its lines off the screen left out (a painted one: its base, then
; its face painted over it). ZIBLK: the pictures' bank mapped meanwhile
zi_block:
;@if ZIBLK
    push af
    ld a,(rv_bank)
    ld (zi_bhome),a
    ld a,ZI_BLKB
    call zi_mapb
    pop af
    call .b
    ld a,(zi_bhome)
    jp zi_mapb
.b:
;@endif
;@if ZIFACE
    call zi_fsel
;@endif
    dec a                   ; its picture: zi_blocks + 224 (A - 1)
    ld l,a
    ld h,0
    ld d,l                  ; DE = 256 (A - 1)
    ld e,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl               ; HL = 32 (A - 1)
    ex de,hl
    or a
    sbc hl,de               ; 224 (A - 1)
    ld de,zi_blocks
    add hl,de
    ld (zi_src),hl
    ld a,(zi_cy)            ; its column: ZI_OXB + 2 (cx - cy) - 2
    ld b,a
    ld a,(zi_cx)
    sub b
    add a,a
    add a,ZI_OXB-2
    ld (zi_col),a
    ld a,(zi_cx)            ; its first line: ZI_OY + 8 (cx + cy) - 12 (cz + 1)
    ld b,a
    ld a,(zi_cy)
    add a,b
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,ZI_OY
    add hl,de
    ld a,(zi_cz)
    inc a
    ld b,a
    ld de,12
.dz:
    or a
    sbc hl,de
    djnz .dz
;@if ZIFACE
    ld (zi_ftop),hl
;@endif
    ld b,28
.row:
    push bc
    push hl
    ld a,h                  ; on the screen: 0 <= line < 192
    or a
    jr nz,.next
    ld a,l
    cp 192
    jr nc,.next
    ld e,l
    ld a,(zi_col)
    call zx_ula_addr
    ld de,(zi_src)
    ld b,4
.byte:
    ld a,(de)               ; the mask
    and (hl)
    inc de
    ld c,a
    ld a,(de)               ; the picture
    or c
    ld (hl),a
    inc de
    inc l
    djnz .byte
.next:
    ld hl,(zi_src)
    ld de,8
    add hl,de
    ld (zi_src),hl
    pop hl
    inc hl
    pop bc
    djnz .row
;@if ZIFACE
    ld a,(zi_fon)
    or a
    ret z
    xor a
    ld (zi_fmode),a
    ld a,(zi_col)
    jp zi_fpaint
;@endif
    ret

;@@ zi_draw
;@if ZX
;@deps zi_vars zi_cell zi_block
;@else
;@deps zi_vars zi_ovars zi_rect rt_screen rt_vfill
;@if ZCELLS
;@deps zc_tms zc_vars
;@endif
;@if CELLFIG
;@deps zf_tvars
;@endif
;@endif
;@if ZIRBUF
;@deps zi_rvars
;@endif
;@if ZIDARK
;@ram zi_attr 1
;@endif
; A = a room: the screen cleared, the room's colours, its blocks drawn
; from the back (cx + cy, then cz from the floor up): each in front of
; what is behind it. A = 255: the room the game built (zi_set). ZIDARK
; (world … dark): its colours zi_attr's, the game's (0: a dark room, its
; light the game's)
zi_draw:
;@if ZIRBUF
    cp 255
    jr nz,.file
    ld hl,zi_rbuf
    jr .cells
.file:
;@endif
    ld l,a
    ld h,0
    add hl,hl
    ld de,zi_rooms_addr
    add hl,de
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
.cells:
    ld (zi_cells),hl
;@if ZX
    ld hl,0x4000            ; the bitmap cleared
    ld de,0x4001
    ld bc,6143
    ld (hl),0
    ldir
    ld hl,0x5800            ; the room's colours
    ld de,0x5801
    ld bc,767
;@if ZIDARK
    ld a,(zi_attr)
    ld (hl),a
;@else
    ld (hl),ZI_ATTR
;@endif
    ldir
    xor a
    ld (zi_s),a
.s:
    ld a,(zi_s)             ; cx from max(0, s - (ZI_Y - 1))
    sub ZI_Y-1
    jr nc,.lo
    xor a
.lo:
    ld (zi_cx),a
.cx:
    ld a,(zi_cx)
    cp ZI_X
    jr nc,.next_s
    ld b,a
    ld a,(zi_s)
    sub b                   ; cy = s - cx
    jr c,.next_s
    ld (zi_cy),a
    xor a
    ld (zi_cz),a
.cz:
    call zi_cell
    or a
    call nz,zi_block
    ld a,(zi_cz)
    inc a
    ld (zi_cz),a
    cp ZI_Z
    jr c,.cz
    ld a,(zi_cx)
    inc a
    ld (zi_cx),a
    jr .cx
.next_s:
    ld a,(zi_s)
    inc a
    ld (zi_s),a
    cp ZI_X+ZI_Y-1
    jr c,.s
    ret
;@else
    ; the MSX: screen 2 (set if another is shown), the room's colours, and
    ; the room through zi_rect, three bands of 64 lines (the buffer's 2 KB
    ; each): composed in RAM, the VRAM never read
    ld a,(SCRMOD)
    cp 2
    jr z,.scr
    ld a,15                 ; (the colours a screen statement sets, SPEC
    ld (FORCLR),a           ; B1: white on black, a black border; not the
    ld a,1                  ; BIOS's blue, the owner's: mynos-4zav.77.1)
    ld (BAKCLR),a
    ld (BDRCLR),a
    ld a,2
    call rt_screen
    di
    call CHGCLR
    ei
.scr:
;@if CELLFIG
    xor a                   ; (the large sprites' backdrop no more the screen)
    ld (zf_on),a
;@endif
;@if ZCELLS
;@if ZIDARK
    ld a,(zi_attr)          ; (cells: the room's attribute in zx_amap, the
;@else
    ld a,ZI_ATTR            ; screen's on the MSX, msxcell.asm)
;@endif
    ld hl,zx_amap
    ld de,zx_amap + 1
    ld bc,767
    ld (hl),a
    ldir
;@endif
    ld hl,(GRPCOL)
    ld a,24
.col:                       ; (256 bytes at a time: the interrupts wait less)
    push af
    ld bc,256
;@if ZCELLS
;@if ZIDARK
    ld a,(zi_attr)          ; (cells, msxcell.asm: the Spectrum's attribute,
;@else
    ld a,ZI_ATTR            ; its colours through zc_tms)
;@endif
    push hl
    ld hl,zc_tms
    add a,l
    ld l,a
    adc a,h
    sub l
    ld h,a
    ld e,(hl)
    pop hl
;@else
;@if ZIDARK
    ld a,(zi_attr)          ; (dark: the game's colours, the MSX's byte)
    ld e,a
;@else
    ld e,ZI_ATTR
;@endif
;@endif
    di
    call rt_vfill
    ei
    inc h
    pop af
    dec a
    jr nz,.col
    ld (zi_rc0),a           ; (0)
.band:
    ld (zi_rl0),a
    add a,64
    ld (zi_rl1),a
    ld a,32
    ld (zi_rc1),a
    call zi_rect
    ld a,(zi_rl1)
    cp 192
    jr c,.band
    ret
;@endif

; ---- objects: pictures that move among the blocks (SPEC C14) ----
;
; Up to 8 objects, each a picture of zi_pics (dw its data; db its width in
; bytes, one more than its pixels' for the shift; its height; its width in
; pixels; its footprint, in units; its base; 0: 8 bytes) at (x, y, z) in
; units: shown with its bottom line where its box's front corner is (OY +
; (x + f + y + f) / 2 - z), or its base's lines above it (a figure stands
; in the middle of its footprint, not on its front corner), centred on its footprint's middle (OXB*8 + (x - y)), in depth
; after the blocks of the diagonal its footprint's back corner is in (s =
; x / 16 + y / 16), before the nearer ones. Its picture: 8 copies (or 4:
; shifts 4), each shifted a pixel more, line by line, each byte a mask then
; a picture. A move marks the rectangle its old and
; new places cover; update() draws each marked rectangle again in a
; buffer (the flat blocks first, then the others and the objects, from the
; back to the front, clipped to it) and copies it to the screen.
;
; An object's record, 20 bytes:
ZIO_USED  equ 0
ZIO_PIC   equ 1
ZIO_X     equ 2
ZIO_Y     equ 3
ZIO_Z     equ 4
ZIO_DIRTY equ 5             ; a rectangle to draw again: columns [6, 7), lines [8, 9)
ZIO_DC0   equ 6
ZIO_DC1   equ 7
ZIO_DL0   equ 8
ZIO_DL1   equ 9
ZIO_C0    equ 10            ; where it is drawn: columns [10, 11), lines [12, 13)
ZIO_C1    equ 11
ZIO_L0    equ 12
ZIO_L1    equ 13
ZIO_KEY   equ 14            ; its diagonal, s
ZIO_COL   equ 15            ; its picture's first column (signed)
ZIO_TOP   equ 16            ; its picture's first line (16 bits, signed)
ZIO_SRC   equ 18            ; its picture's shifted copy
ZIO_SIZE  equ 20
ZI_OBJS   equ 8
ZI_BUF    equ 2048          ; the buffer: a rectangle of up to 2048 bytes

;@@ zi_ovars
;@ram zi_objs 160
;@ram zi_buf 2048
;@ram zi_rc0 1
;@ram zi_rc1 1
;@ram zi_rl0 1
;@ram zi_rl1 1
;@ram zi_pitch 1
;@ram zi_pass 1
;@ram zi_bsrc 2
;@ram zi_bw 1
;@ram zi_bh 1
;@ram zi_bcol 1
;@ram zi_blin 2
;@ram zi_bn 1
;@ram zi_soff 1
;@ram zi_dptr 2
;@ram zi_rows 1
;@ram zi_k 1
;@ram zi_cp 2
;@ram zi_top 2

;@@ zi_mul
; HL = A x E
zi_mul:
    ld hl,0
    ld d,0
    or a
    ret z
.m:
    add hl,de
    dec a
    jr nz,.m
    ret

;@@ zi_blit
;@deps zi_ovars zi_mul
;@if ZIONCE
;@deps zi_srow
;@ram zi_bconv 1
;@ram zi_srowb 8
;@ram zi_snext 2
;@endif
; a picture (zi_bsrc: zi_bh lines of zi_bw bytes, each a mask and a
; picture) at column zi_bcol (signed), line zi_blin (16 bits, signed)
; into zi_buf, the rectangle's [zi_rc0, zi_rc1) x [zi_rl0, zi_rl1),
; clipped to it
zi_blit:
    ; the columns: b0 = max(0, rc0 - bcol), b1 = min(bw, rc1 - bcol)
    ld a,(zi_bcol)
    ld c,a
    ld a,(zi_rc0)
    sub c
    jp p,.b0
    xor a
.b0:
    ld e,a                  ; E = b0
    ld a,(zi_rc1)
    sub c
    ret m                   ; the picture right of the rectangle
    ret z
    ld b,a
    ld a,(zi_bw)
    cp b
    jr c,.b1
    ld a,b
.b1:
    sub e                   ; bytes a line = b1 - b0
    ret c
    ret z
    ld (zi_bn),a
    ld a,e
    add a,a
    ld (zi_soff),a          ; the source's offset in a line: 2 b0
    ld a,c
    add a,e
    ld hl,zi_rc0
    sub (hl)
    ld (zi_dptr),a          ; (the destination's column in the rectangle)
    ; the lines: r0 = max(0, rl0 - blin), r1 = min(bh, rl1 - blin)
    ld a,(zi_rl0)
    ld l,a
    ld h,0
    ld de,(zi_blin)
    or a
    sbc hl,de               ; rl0 - blin
    jp p,.r0
    ld hl,0
.r0:
    ld a,h
    or a
    ret nz                  ; (the picture far above)
    ld a,(zi_bh)
    cp l
    ret c
    ret z                   ; the picture above the rectangle
    ld c,l                  ; C = r0
    ld a,(zi_rl1)
    ld l,a
    ld h,0
    or a
    sbc hl,de               ; rl1 - blin
    ret m
    ld a,h
    or a
    ld a,(zi_bh)
    jr nz,.r1               ; (far below: bh)
    cp l
    jr c,.r1
    ld a,l
.r1:
    sub c                   ; lines = r1 - r0
    ret c
    ret z
    ld (zi_rows),a
    ; the source: bsrc + r0 x 2 bw + soff (once, converted as drawn:
    ; bsrc + r0 x 2 sw, its lines' own width)
    ld a,(zi_bw)
;@if ZIONCE
    ld e,a
    ld a,(zi_bconv)
    or a
    ld a,e
    jr z,.sw
    ld a,(zi_sw)
.sw:
;@endif
    add a,a
    ld e,a
    ld a,c
    push bc
    call zi_mul
    ld de,(zi_bsrc)
    add hl,de
;@if ZIONCE
    ld a,(zi_bconv)
    or a
    jr nz,.nso
;@endif
    ld a,(zi_soff)
    ld e,a
    ld d,0
    add hl,de
.nso:
    pop bc
    push hl                 ; the source
    ; the destination: zi_buf + (blin + r0 - rl0) x pitch + column
    ld hl,(zi_blin)
    ld b,0
    add hl,bc
    ld a,(zi_rl0)
    ld e,a
    ld d,0
    or a
    sbc hl,de
    ld a,(zi_pitch)
    ld e,a
    ld a,l
    call zi_mul
    ld a,(zi_dptr)
    ld e,a
    ld d,0
    add hl,de
    ld de,zi_buf
    add hl,de               ; HL = the destination
    pop de                  ; DE = the source
;@if ZIONCE
    ld a,(zi_bconv)
    or a
    jp nz,.conv
;@endif
    ld a,(zi_rows)
.row:
    push af
    push de
    push hl
    ld a,(zi_bn)
    ld b,a
.byte:
    ld a,(de)               ; the mask
    and (hl)
    inc de
    ld c,a
    ld a,(de)               ; the picture
    or c
    ld (hl),a
    inc de
    inc hl
    djnz .byte
    pop hl
    ld a,(zi_pitch)
    ld e,a
    ld d,0
    add hl,de
    pop de
    ld a,(zi_bw)
    add a,a
    push hl
    ld l,a
    ld h,0
    add hl,de
    ex de,hl
    pop hl
    pop af
    dec a
    jr nz,.row
    ret
;@if ZIONCE
.conv:
    ; each line shifted and flipped into zi_srowb, drawn from its byte b0
    ld a,(zi_rows)
.crow:
    push af
    push hl                 ; the destination
    ex de,hl                ; HL: the line (once)
    ld de,zi_srowb
    call zi_srow            ; HL: the next line
    ld (zi_snext),hl
    ld a,(zi_soff)
    ld e,a
    ld d,0
    ld hl,zi_srowb
    add hl,de
    ex de,hl                ; DE: its bytes from b0
    pop hl
    push hl
    ld a,(zi_bn)
    ld b,a
.cb:
    ld a,(de)               ; the mask
    and (hl)
    inc de
    ld c,a
    ld a,(de)               ; the picture
    or c
    ld (hl),a
    inc de
    inc hl
    djnz .cb
    pop hl
    ld a,(zi_pitch)
    ld e,a
    ld d,0
    add hl,de
    ld de,(zi_snext)
    pop af
    dec a
    jr nz,.crow
    ret
;@endif

;@@ zi_bpic
;@deps zi_vars zi_ovars
; the block A's picture and place for zi_blit: the cell (zi_cx, zi_cy, zi_cz)
zi_bpic:
    dec a
    ld l,a
    ld h,0
    ld d,l
    ld e,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ex de,hl
    or a
    sbc hl,de
    ld de,zi_blocks
    add hl,de
    ld (zi_bsrc),hl
    ld a,4
    ld (zi_bw),a
    ld a,28
    ld (zi_bh),a
    ld a,(zi_cy)
    ld b,a
    ld a,(zi_cx)
    sub b
    add a,a
    add a,ZI_OXB-2
    ld (zi_bcol),a
    ld a,(zi_cx)
    ld b,a
    ld a,(zi_cy)
    add a,b
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,ZI_OY
    add hl,de
    ld a,(zi_cz)
    inc a
    ld b,a
    ld de,12
.dz:
    or a
    sbc hl,de
    djnz .dz
    ld (zi_blin),hl
    ret

;@@ zi_rect
;@deps zi_vars zi_ovars zi_cell zi_bpic zi_blit zi_robjs zi_mul zx_ula_addr
;@if ZIFACE
;@deps zi_fsel zi_fpaint
;@endif
;@if ZIBLK
;@deps zi_mapb
;@ram zi_rhome 1
;@endif
; the rectangle [zi_rc0, zi_rc1) x [zi_rl0, zi_rl1) drawn again: in
; zi_buf, the flat blocks, then the others and the objects by depth, then
; copied to the screen (ZIBLK: the blocks' bank mapped meanwhile, the
; objects' put back after each)
zi_rect:
;@if ZIBLK
    ld a,(rv_bank)
    ld (zi_rhome),a
    ld a,ZI_BLKB
    call zi_mapb
    call .r
    ld a,(zi_rhome)
    jp zi_mapb
.r:
;@endif
    ld a,(zi_rc0)
    ld b,a
    ld a,(zi_rc1)
    sub b
    ret c
    ret z
    ld (zi_pitch),a
    ld e,a
    ld a,(zi_rl0)
    ld b,a
    ld a,(zi_rl1)
    sub b
    ret c
    ret z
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
    ld a,b
    call zi_mul
.fits:
    ld b,h                  ; the buffer cleared (paper)
    ld c,l
    dec bc
    ld hl,zi_buf
    ld de,zi_buf+1
    ld (hl),0
    ld a,b
    or c
    jr z,.cleared
    ldir
.cleared:
    xor a
    ld (zi_pass),a
.pass:
    xor a
    ld (zi_s),a
.s:
    ; this diagonal's blocks can reach the rectangle's lines? its lines
    ; from OY + 8s - 12 ZI_Z to OY + 8s + 16
    ld a,(zi_s)
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,ZI_OY+16
    add hl,de               ; the lowest line + 1
    ld a,(zi_rl0)
    ld e,a
    ld d,0
    or a
    sbc hl,de
    jp c,.objs              ; all above the rectangle
    jp z,.objs
    add hl,de
    ld de,12*ZI_Z+16
    or a
    sbc hl,de               ; the highest line
    jr c,.near
    ld a,h
    or a
    jp nz,.objs
    ld a,(zi_rl1)
    cp l
    jp c,.objs              ; all below
    jp z,.objs
.near:
    ld a,(zi_s)
    sub ZI_Y-1
    jr nc,.lo
    xor a
.lo:
    ld (zi_cx),a
.cx:
    ld a,(zi_cx)
    cp ZI_X
    jp nc,.objs
    ld b,a
    ld a,(zi_s)
    sub b
    jp c,.objs
    ld (zi_cy),a
    ; this column's blocks (4 bytes from OXB - 2 + 2 (cx - cy)) can
    ; reach the rectangle's columns?
    neg
    add a,b                 ; cx - cy
    add a,a
    add a,ZI_OXB-2
    ld b,a
    ld a,(zi_rc1)
    cp b
    jp c,.nextcx            ; right of the rectangle
    jp z,.nextcx
    ld a,b
    add a,4
    ld b,a
    ld a,(zi_rc0)
    cp b
    jp nc,.nextcx           ; left of it
    ; its cells' pointer, from the floor up: cells + cy X + cx
    ld hl,(zi_cells)
    ld a,(zi_cx)
    ld e,a
    ld d,0
    add hl,de
    ld a,(zi_cy)
    or a
    jr z,.cp
    ld b,a
    ld de,ZI_X
.cpy:
    add hl,de
    djnz .cpy
.cp:
    ld (zi_cp),hl
    ld a,(zi_s)             ; the floor's block's first line: OY + 8s - 12
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,ZI_OY-12
    add hl,de
    ld (zi_top),hl
    xor a
    ld (zi_cz),a
.cz:
    ; its lines [top, top + 28) and the rectangle's: below it, all the
    ; higher ones too (their tops 12 up each); above it, the next one
    ld hl,(zi_top)
    ld de,28
    add hl,de
    ld a,(zi_rl0)
    ld e,a
    ld d,0
    or a
    sbc hl,de               ; top + 28 - rl0
    jp c,.nextcx
    jp z,.nextcx
    bit 7,h
    jp nz,.nextcx
    ld hl,(zi_top)
    ld a,(zi_rl1)
    ld e,a
    or a
    sbc hl,de               ; top - rl1
    jp p,.nocell            ; below the rectangle
    ld hl,(zi_cp)
    ld a,(hl)
    or a
    jp z,.nocell
    ld c,a                  ; flat blocks in pass 0, the others in pass 1
    ld hl,zi_bflags
    ld b,0
    add hl,bc
    ld a,(zi_pass)
    xor (hl)
    and 1
    jp z,.nocell
    ld a,c
;@if ZIFACE
    call zi_fsel
;@endif
    call zi_bpic
    call zi_blit
;@if ZIFACE
    ld a,(zi_fon)           ; a painted block: its face over it
    or a
    jr z,.nocell
    ld hl,(zi_blin)
    ld (zi_ftop),hl
    ld a,1
    ld (zi_fmode),a
    ld a,(zi_bcol)
    call zi_fpaint
;@endif
.nocell:
    ld hl,(zi_cp)
    ld de,ZI_X*ZI_Y
    add hl,de
    ld (zi_cp),hl
    ld hl,(zi_top)
    ld de,-12
    add hl,de
    ld (zi_top),hl
    ld a,(zi_cz)
    inc a
    ld (zi_cz),a
    cp ZI_Z
    jr c,.cz
.nextcx:
    ld a,(zi_cx)
    inc a
    ld (zi_cx),a
    jp .cx
.objs:
    ld a,(zi_pass)          ; the objects on this diagonal (pass 1)
    or a
    call nz,zi_robjs
    ld a,(zi_s)
    inc a
    ld (zi_s),a
    cp ZI_X+ZI_Y
    jp c,.s
    ld a,(zi_pass)
    inc a
    ld (zi_pass),a
    cp 2
    jp c,.pass
    ; the buffer to the screen, line by line
    ld hl,zi_buf
    ld a,(zi_rl0)
.copy:
    push af
    push hl
    ld e,a
    ld a,(zi_rc0)
    call zx_ula_addr
    ex de,hl
    pop hl
    ld a,(zi_pitch)
    ld c,a
    ld b,0
    ldir
    pop af
    inc a
    ld b,a
    ld a,(zi_rl1)
    cp b
    ld a,b
    jr nz,.copy
    ret

;@@ zi_robjs
;@deps zi_vars zi_ovars zi_blit
;@if ZIBANKS
;@deps zi_mapb
;@endif
; the objects on the diagonal zi_s (the last one: those past it too),
; into the buffer (the 128K: each picture's bank mapped as it is drawn,
; the one that was there put back)
zi_robjs:
;@if ZIBANKS
    ld a,(rv_bank)
    ld (zi_home),a
;@endif
    ld ix,zi_objs
    ld b,ZI_OBJS
.o:
    push bc
    ld a,(ix+ZIO_USED)
    or a
    jp z,.next
    ld a,(zi_s)
    cp ZI_X+ZI_Y-1
    ld a,(ix+ZIO_KEY)
    jr z,.last
    ld hl,zi_s
    cp (hl)
    jp nz,.next
    jr .draw
.last:
    ld hl,zi_s
    cp (hl)
    jp c,.next              ; (before it: drawn already)
.draw:
    ld l,(ix+ZIO_SRC)
    ld h,(ix+ZIO_SRC+1)
    ld (zi_bsrc),hl
    ld l,(ix+ZIO_TOP)
    ld h,(ix+ZIO_TOP+1)
    ld (zi_blin),hl
    ld a,(ix+ZIO_COL)
    ld (zi_bcol),a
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
    ld a,(hl)
    ld (zi_bh),a
;@if ZIONCE
    ; (once: shifted and flipped as drawn, the record's first byte saying
    ; how; composed ones ready)
    push hl
    ld a,(ix+ZIO_USED)
    ld c,a
    and 16
    jr nz,.rd
    ld a,c
    and 8
    ld (zi_sf),a
    ld a,c
    and 6
    jr z,.s0
    add a,(zi_shtab >> 8) - 2
.s0:
    ld (zi_ss),a
    ld a,(zi_bw)
    dec a
    ld (zi_sw),a
    ld a,1
.rd:
    and 1
    ld (zi_bconv),a
    pop hl
;@endif
;@if ZIBANKS
    inc hl
    inc hl
    inc hl
    inc hl
    ld a,(hl)               ; its bank
    call zi_mapb
;@endif
    push ix
    call zi_blit
    pop ix
;@if ZIONCE
    xor a
    ld (zi_bconv),a
;@endif
.next:
    ld de,ZIO_SIZE
    add ix,de
    pop bc
    dec b
    jp nz,.o
;@if ZIBANKS
    ld a,(zi_home)
    jp zi_mapb
;@endif
    ret

;@@ zi_comp
;@deps zi_ovars zi_mul
;@if ZIBANKS
;@deps zi_mapb
;@endif
;@ram zi_ccopy 1
;@ram zi_cbank 1
;@if ZIFLIP
;@ram zi_cflip 1
;@ram zi_flines 1
;@ram zi_fn 1
;@ram zi_fbytes 2
;@ram zi_fbuf 64
;@endif
;@ram zi_crest 1
;@ram zi_cdst 2
; IX = an object's record, IY = its picture's entry, zi_ccopy its shifted
; copy: a picture with a top (zi_tops: the top's number, the line this
; one starts at; 255 none) composed in zi_cbuf, that copy only: the top's
; lines, the lines under them clear, this picture's under the top's (a
; figure in two parts, Knossos's Theseus: his top half over his legs);
; ZIO_SRC = zi_cbuf (beside the pictures' table, as large as the largest
; whole). IX, IY kept. (One such object at a time: one buffer)
zi_comp:
    ld l,(ix+ZIO_PIC)
    ld h,0
    add hl,hl
    ld de,zi_tops
    add hl,de
    ld a,(hl)
    cp 255
    ret z
    inc hl
    ld c,(hl)               ; C: the line this picture starts at
    push iy
    push bc
;@if ZIBANKS
    ld b,a
    ld a,(rv_bank)
    ld (zi_cbank),a
    ld a,b
;@endif
    ; the lines under the top: (this one's lines - the top's) x bw pairs
    ld b,(iy+3)
    ld l,a                  ; IY: the top's entry, zi_pics + 8 A
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zi_pics
    add hl,de
    push hl
    pop iy
    ld a,b
    sub (iy+3)
    ld e,(iy+2)
    call zi_mul
    ld a,l
    ld (zi_crest),a
;@if ZIBANKS
    ld a,(iy+7)
    call zi_mapb
;@endif
;@if ZIFLIP
    ld a,(iy+3)             ; (the top's data facing the way wanted)
    call .orient
;@endif
    ; the top's copy into the buffer
    ld e,(iy+2)
    ld a,(iy+3)
    call zi_mul
    add hl,hl               ; its size
    push hl
    ex de,hl
    ld a,(zi_ccopy)
    call zi_mul16
    ld e,(iy+0)
    ld d,(iy+1)
    add hl,de
    pop bc
    ld de,zi_cbuf
    ldir
    ; the lines under it clear (mask all, picture none)
    ld a,(zi_crest)
    or a
    jr z,.under
    ld b,a
    ex de,hl
.clear:
    ld (hl),255
    inc hl
    ld (hl),0
    inc hl
    djnz .clear
.under:
    ; this picture under it: from its line C on
    pop bc
    pop iy
    push iy
    push bc
;@if ZIBANKS
    ld a,(iy+7)
    call zi_mapb
;@endif
;@if ZIFLIP
    ld a,(iy+3)             ; (its data facing the way wanted: its own lines)
    sub c
    call .orient
;@endif
    ld a,c                  ; the buffer from line C: C x bw x 2 on
    ld e,(iy+2)
    call zi_mul
    add hl,hl
    ld de,zi_cbuf
    add hl,de
    ld (zi_cdst),hl
    pop bc
    push bc
    ld a,(iy+3)
    sub c                   ; its own lines
    ld e,(iy+2)
    call zi_mul             ; its pairs
    ld a,l
    ld (zi_crest),a
    add hl,hl               ; its copy's size
    ex de,hl
    ld a,(zi_ccopy)
    call zi_mul16
    ld e,(iy+0)
    ld d,(iy+1)
    add hl,de               ; HL: its copy
    ld de,(zi_cdst)
    ld a,(zi_crest)
    ld b,a
.pair:
    ld a,(de)               ; the top's mask
    ld c,a
    and (hl)                ; with this one's
    ld (de),a
    inc hl
    inc de
    ld a,(hl)               ; this one's picture where the top is clear
    and c
    ex de,hl
    or (hl)
    ld (hl),a
    ex de,hl
    inc hl
    inc de
    djnz .pair
;@if ZIFLIP
    ; drawn from its second pair (zi_cflip 2): a pair of nothing after its
    ; last line
    ld a,(zi_cflip)
    cp 2
    jr nz,.nfl
    ld e,(iy+2)
    ld a,(iy+3)
    call zi_mul
    add hl,hl
    ld de,zi_cbuf
    add hl,de
    ld (hl),255
    inc hl
    ld (hl),0
.nfl:
;@endif
;@if ZIBANKS
    ld a,(zi_cbank)
    call zi_mapb
;@endif
    pop bc
    pop iy
    ld hl,zi_cbuf
;@if ZIFLIP
    ld a,(zi_cflip)
    cp 2
    jr nz,.src
    inc hl                  ; (a byte further right: from its second pair)
    inc hl
.src:
;@endif
    ld (ix+ZIO_SRC),l
    ld (ix+ZIO_SRC+1),h
    ret
;@if ZIFLIP
.orient:
    ; IY's picture (A its lines a copy; its bank mapped) facing the way
    ; wanted (zi_cflip: 0 as drawn, else mirrored): its data's state, the
    ; byte before it (Knight Lore's way: a sprite flipped in place when
    ; the way it faces is not the one wanted, its state kept); not: its 4
    ; copies flipped in place, the state toggled
    push bc
    push de
    push hl
    ld b,a
    ld l,(iy+0)
    ld h,(iy+1)
    dec hl
    ld a,(zi_cflip)
    or a
    jr z,.o0
    ld a,1
.o0:
    cp (hl)
    jr z,.odone
    ld (hl),a
    inc hl
    ld a,b
    add a,a
    add a,a                 ; its 4 copies' lines
    ld (zi_flines),a
.fch:
    ; 8 lines at a time: into zi_fbuf each line's pairs the other way (its
    ; bank), each byte's bits reversed (the tables' bank), back
    ld a,(zi_flines)
    cp 8
    jr c,.fn
    ld a,8
.fn:
    ld (zi_fn),a
    push hl
    ld de,zi_fbuf
    ld b,a
.f1:
    push bc
    ld a,(iy+2)
    ld c,a
    dec a
    add a,a
    add a,e
    ld e,a
    adc a,d
    sub e
    ld d,a                  ; DE: this line's last pair, in the buffer
.f1p:
    ld a,(hl)
    ld (de),a
    inc hl
    inc de
    ld a,(hl)
    ld (de),a
    inc hl
    dec de
    dec de
    dec de
    dec c
    jr nz,.f1p
    ld a,(iy+2)             ; (DE: the line's first - 2: the next line's)
    add a,a
    add a,2
    add a,e
    ld e,a
    adc a,d
    sub e
    ld d,a
    pop bc
    djnz .f1
    ld a,(zi_fn)
    ld e,(iy+2)
    call zi_mul
    add hl,hl
    ld (zi_fbytes),hl
;@if ZIBANKS
    ld a,ZI_SHB
    call zi_mapb
;@endif
    ld a,(zi_fbytes)
    ld b,a
    ld hl,zi_fbuf
    ld d,(zi_shtab >> 8) + 6
.f2:
    ld e,(hl)
    ld a,(de)
    ld (hl),a
    inc hl
    djnz .f2
;@if ZIBANKS
    ld a,(iy+7)
    call zi_mapb
;@endif
    pop de                  ; back, in place
    ld hl,zi_fbuf
    ld bc,(zi_fbytes)
    ldir
    ex de,hl
    ld a,(zi_fn)
    ld b,a
    ld a,(zi_flines)
    sub b
    ld (zi_flines),a
    jr nz,.fch
.odone:
    pop hl
    pop de
    pop bc
    ret
;@endif

; HL = A x DE (A small)
zi_mul16:
    ld hl,0
    or a
    ret z
.m:
    add hl,de
    dec a
    jr nz,.m
    ret

;@@ zi_mapb
;@deps zt_bank_vars
;@ram zi_home 1
; A = a bank, mapped at 0xC000 (rv_bank first: the interrupt's wrappers
; map back what they find there); not if it is there already. A lost.
; The MSX (a MegaROM's, mynos-4zav.77.1): in page 2, 0x8000; 255 the
; home, its bank 1 there
zi_mapb:
;@if ZX
;@else
    cp 255
    jr nz,.msx
    ld a,1
.msx:
;@endif
    push hl
    ld hl,rv_bank
    cp (hl)
    pop hl
    ret z
    ld (rv_bank),a
;@if ZX
    or 0x10
    push bc
    ld bc,0x7FFD
    out (c),a
    pop bc
;@else
    ld (0x77FF),a
;@endif
    ret

;@@ zi_place
;@deps zi_vars zi_ovars zi_mul zi_clip zi_mark zi_floor
;@if ZIONCE
;@deps zi_srow
;@endif
;@if ZICOMP
;@deps zi_comp
;@endif
; A = an object (0-7), B = its picture, C = x, D = y, E = z: put there;
; its old and new places marked for update
zi_place:
    push de
    push bc
    ld l,a                  ; IX = its record
    ld h,0
    add hl,hl
    add hl,hl
    ld e,l
    ld d,h
    add hl,hl
    add hl,hl
    add hl,de               ; 20 A
    ld de,zi_objs
    add hl,de
    push hl
    pop ix
    pop bc
    pop de
    ld (ix+ZIO_PIC),b
    ld (ix+ZIO_X),c
    ld (ix+ZIO_Y),d
    ld (ix+ZIO_Z),e
    ; its picture: zi_pics + 8 B
    ld l,b
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,zi_pics
    add hl,de
    push hl
    pop iy                  ; IY: the picture's entry
    ; the footprint's middle: m = x - y (screen)
    ld a,(ix+ZIO_X)
    add a,(iy+5)            ; x + f
    ld c,a
    ld a,(ix+ZIO_Y)
    add a,(iy+5)            ; y + f
    ld b,a
    ; the bottom line: OY + (x + f + y + f) / 2 - z
    ld l,c
    ld h,0
    ld e,b
    ld d,0
    add hl,de
    push hl
    srl h
    rr l
    ld de,ZI_OY
    add hl,de
    ld e,(ix+ZIO_Z)
    ld d,0
    or a
    sbc hl,de               ; the bottom line
    ld e,(iy+6)             ; its base's lines above
    or a
    sbc hl,de
    ld e,(iy+3)             ; - height + 1: the first line
    dec e
    or a
    sbc hl,de
    ld (ix+ZIO_TOP),l
    ld (ix+ZIO_TOP+1),h
    pop hl                  ; (x + y + 2f)
    ; its depth: the diagonal of the cell of its footprint's back corner
    ; (x / 16 + y / 16): the blocks of that diagonal and the nearer ones
    ; it cannot be in are in front of it (the middle's diagonal drew it
    ; over the wall beside a doorway it stood in)
    ld a,(ix+ZIO_X)
    rrca
    rrca
    rrca
    rrca
    and 15
    ld l,a
    ld a,(ix+ZIO_Y)
    rrca
    rrca
    rrca
    rrca
    and 15
    add a,l
    ld (ix+ZIO_KEY),a
    ; standing on a block (zi_floor's: the cell under its feet, B, C), that
    ; block's diagonal if deeper: drawn after the block it stands on
    ; (Theseus on a larnax's west edge, his back corner over the floor:
    ; the larnax drawn over his feet, the owner's 2026-12-30). Its feet:
    ; the footprint's middle, half as wide (f a side, from f / 2 in), not
    ; the whole (a column beside him in a jump taken for what he stood on,
    ; he drawn in front of it)
    ld c,(ix+ZIO_Z)
    ld a,(iy+5)
    ld d,a
    ld e,a
    srl a
    ld h,a
    add a,(ix+ZIO_Y)
    ld b,a
    ld a,h
    add a,(ix+ZIO_X)
    call zi_floor
    or a
    jr z,.nk
    ld a,b
    add a,c
    cp (ix+ZIO_KEY)
    jr c,.nk
    ld (ix+ZIO_KEY),a
.nk:
    ; the picture's left: OXB*8 + x - y - width / 2 (16 bits)
    ld l,(ix+ZIO_X)
    ld h,0
    ld e,(ix+ZIO_Y)
    ld d,0
    or a
    sbc hl,de
    ld de,ZI_OXB*8
    add hl,de
    ld a,(iy+4)
;@if ZIONCE
    and 63                  ; (bit 6: stored once; bit 7: flipped)
;@endif
    srl a
    ld e,a
    ld d,0
    or a
    sbc hl,de               ; HL: the left pixel
;@if ZIONCE
    ; stored once (bit 6): its picture as it is (ZIO_SRC), shifted (2
    ; pixels a step) and flipped as drawn: the record's first byte 1, the
    ; shift (bits 1-2, s), flipped (bit 3); flipped, the padding of its
    ; last byte (8 (wb - 1) - w) to the left. Else its shifted copies (a
    ; figure in two parts and their mirrors): ready (bit 4)
    bit 6,(iy+4)
    jr z,.pre
    bit 7,(iy+4)
    jr z,.nfl
    ld a,(iy+2)
    dec a
    add a,a
    add a,a
    add a,a
    ld e,a
    ld a,(iy+4)
    and 63
    neg
    add a,e
    ld e,a
    ld d,0
    or a
    sbc hl,de
.nfl:
    ld a,l
    and 6
    ld e,a
    ld a,(iy+4)
    and 128
    rrca
    rrca
    rrca
    rrca
    or e
    or 1
    ld (zi_ouse),a
    ld e,(iy+0)
    ld d,(iy+1)
    ld (ix+ZIO_SRC),e
    ld (ix+ZIO_SRC+1),d
    jp .placed
.pre:
    ld a,17
    ld (zi_ouse),a
;@endif
;@if ZIFLIP
    ; flipped (bit 7 alone: a figure in two parts' mirror, its picture's
    ; copies, flipped when composed, zi_comp): the shift wanted t = left &
    ; 6; its picture's copy s = (8 wb - w - t) & 7 flipped is it, (8 wb -
    ; w - t) / 8 bytes (0 or 1) further right: then the composed lines
    ; moved a pair left (zi_cflip 2: their first pair nothing), the same
    ; columns as the mirror kept whole; the left's low bits s (its column
    ; its high ones, as it was)
    xor a
    ld (zi_cflip),a
    bit 7,(iy+4)
    jr z,.nfp
    ld a,(iy+2)
    add a,a
    add a,a
    add a,a
    ld e,a                  ; 8 wb
    ld a,(iy+4)
    and 63
    neg
    add a,e
    ld e,a                  ; 8 wb - w
    ld a,l
    and 6
    neg
    add a,e                 ; u = 8 wb - w - t
    ld c,a
    ld b,1
    cp 8
    jr c,.fp1
    inc b                   ; (a byte further right: moved a pair left)
.fp1:
    and 7
    ld c,a
    ld a,l
    and 0xF8
    or c
    ld l,a                  ; its low bits s
    ld a,b
    ld (zi_cflip),a
.nfp:
;@endif
    ld a,l
    and 7                   ; the shifted copy: data + shift x (bw x h x 2)
;@if ZISH4
    and 6                   ; (shifts 4: a copy each 2 pixels)
    rrca
;@endif
    push hl
    push af
;@if ZICOMP
    ld (zi_ccopy),a
;@endif
    ld e,(iy+2)
    ld a,(iy+3)
    call zi_mul
    add hl,hl
    ex de,hl
    pop af
    ld hl,0
    or a
    jr z,.sh
.shl:
    add hl,de
    dec a
    jr nz,.shl
.sh:
    ld e,(iy+0)
    ld d,(iy+1)
    add hl,de
    ld (ix+ZIO_SRC),l
    ld (ix+ZIO_SRC+1),h
;@if ZICOMP
    call zi_comp            ; (a picture with a top: composed)
;@endif
    pop hl
.placed:
    sra h                   ; the column: left / 8 (signed)
    rr l
    sra h
    rr l
    sra h
    rr l
    ld a,l
    ld (ix+ZIO_COL),a
    ; the new place: columns [col, col + bw) and lines [top, top + h),
    ; within the screen
    ld c,a                  ; C: c0
    bit 7,a
    jr z,.c0
    ld c,0
.c0:
    add a,(iy+2)
    bit 7,a
    jr z,.c1p
    xor a
.c1p:
    cp 33
    jr c,.c1
    ld a,32
.c1:
    ld b,a                  ; B: c1
    ld l,(ix+ZIO_TOP)
    ld h,(ix+ZIO_TOP+1)
    ld e,(iy+3)
    ld d,0
    add hl,de               ; the line after it
    call zi_clip
    ld d,a                  ; D: l1
    ld l,(ix+ZIO_TOP)
    ld h,(ix+ZIO_TOP+1)
    call zi_clip
    ld e,a                  ; E: l0
    ; marked: the new place, and the old one (if shown)
    ld a,(ix+ZIO_USED)
    or a
    jr z,.new
    ld a,(ix+ZIO_C0)
    cp c
    jr nc,.u0
    ld c,a
.u0:
    ld a,(ix+ZIO_C1)
    cp b
    jr c,.u1
    ld b,a
.u1:
    ld a,(ix+ZIO_L0)
    cp e
    jr nc,.u2
    ld e,a
.u2:
    ld a,(ix+ZIO_L1)
    cp d
    jr c,.u3
    ld d,a
.u3:
.new:
    call zi_mark            ; the rectangle C..B x E..D
    ; where it is now drawn
    ld a,(ix+ZIO_COL)
    ld c,a
    bit 7,a
    jr z,.d0
    ld c,0
.d0:
    ld (ix+ZIO_C0),c
    add a,(iy+2)
    bit 7,a
    jr z,.d1p
    xor a
.d1p:
    cp 33
    jr c,.d1
    ld a,32
.d1:
    ld (ix+ZIO_C1),a
    ld l,(ix+ZIO_TOP)
    ld h,(ix+ZIO_TOP+1)
    call zi_clip
    ld (ix+ZIO_L0),a
    ld l,(ix+ZIO_TOP)
    ld h,(ix+ZIO_TOP+1)
    ld e,(iy+3)
    ld d,0
    add hl,de
    call zi_clip
    ld (ix+ZIO_L1),a
;@if ZIONCE
    ld a,(zi_ouse)
    ld (ix+ZIO_USED),a
;@else
    ld (ix+ZIO_USED),1
;@endif
    ret


;@@ zi_clip
; HL (signed): A = it within 0-192
zi_clip:
    bit 7,h
    jr z,.pos
    xor a
    ret
.pos:
    ld a,h
    or a
    jr nz,.big
    ld a,l
    cp 193
    ret c
.big:
    ld a,192
    ret

;@@ zi_refresh
;@deps zi_ovars zi_clip zi_mark
; W.refresh(cx, cy, cz, k): A = cx, B = cy, C = cz, D = an object (0-7):
; the cell's block's place (its 4 columns, its 28 lines, as zi_bpic puts
; it) marked on that object's record, drawn again at the next update: a
; block set in the room shown (W.set after W.draw(255) writes the room
; shown) without the whole room drawn again
zi_refresh:
    push bc
    push af
    ld l,d                  ; IX = object D's record: zi_objs + 20 D
    ld h,0
    add hl,hl
    add hl,hl
    ld e,l
    ld d,h
    add hl,hl
    add hl,hl
    add hl,de
    ld de,zi_objs
    add hl,de
    push hl
    pop ix
    pop af                  ; A = cx
    pop bc                  ; B = cy, C = cz
    ld e,a                  ; E = cx
    sub b
    add a,a
    add a,ZI_OXB-2          ; its first column
    push af                 ; (the columns: kept for the end)
    ld a,e
    add a,b                 ; cx + cy
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,ZI_OY
    add hl,de
    ld a,c
    inc a
    ld b,a
    ld de,12
.dz:
    or a
    sbc hl,de
    djnz .dz                ; HL: its first line
    push hl
    ld de,28
    add hl,de
    call zi_clip
    ld d,a                  ; D: the line after it
    pop hl
    call zi_clip
    ld e,a                  ; E: its first line
    pop af
    ld c,a                  ; C: its first column
    add a,4
    cp 33
    jr c,.c1
    ld a,32
.c1:
    ld b,a                  ; B: the column after it
    jp zi_mark

;@@ zi_mark
;@deps zi_ovars
; the rectangle columns [C, B), lines [E, D) marked on IX's record (with
; what was marked already)
zi_mark:
    ld a,(ix+ZIO_DIRTY)
    or a
    jr z,.set
    ld a,(ix+ZIO_DC0)
    cp c
    jr nc,.m0
    ld c,a
.m0:
    ld a,(ix+ZIO_DC1)
    cp b
    jr c,.m1
    ld b,a
.m1:
    ld a,(ix+ZIO_DL0)
    cp e
    jr nc,.m2
    ld e,a
.m2:
    ld a,(ix+ZIO_DL1)
    cp d
    jr c,.set
    ld d,a
.set:
    ld (ix+ZIO_DC0),c
    ld (ix+ZIO_DC1),b
    ld (ix+ZIO_DL0),e
    ld (ix+ZIO_DL1),d
    ld (ix+ZIO_DIRTY),1
    ret

;@@ zi_hide
;@deps zi_ovars zi_mark
; A = an object: not shown any more (its place marked for update)
zi_hide:
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    ld e,l
    ld d,h
    add hl,hl
    add hl,hl
    add hl,de
    ld de,zi_objs
    add hl,de
    push hl
    pop ix
    ld a,(ix+ZIO_USED)
    or a
    ret z
    ld (ix+ZIO_USED),0
    ld c,(ix+ZIO_C0)
    ld b,(ix+ZIO_C1)
    ld e,(ix+ZIO_L0)
    ld d,(ix+ZIO_L1)
    jp zi_mark

;@@ zi_update
;@deps zi_ovars zi_rect
; each object's marked rectangle drawn again
zi_update:
    ld ix,zi_objs
    ld b,ZI_OBJS
.o:
    push bc
    ld a,(ix+ZIO_DIRTY)
    or a
    jr z,.next
    ld (ix+ZIO_DIRTY),0
    ld a,(ix+ZIO_DC0)
    ld (zi_rc0),a
    ld a,(ix+ZIO_DC1)
    ld (zi_rc1),a
    ld a,(ix+ZIO_DL0)
    ld (zi_rl0),a
    ld a,(ix+ZIO_DL1)
    ld (zi_rl1),a
    push ix
    call zi_rect
    pop ix
.next:
    ld de,ZIO_SIZE
    add ix,de
    pop bc
    djnz .o
    ret

;@@ zi_reset
;@deps zi_ovars
; no object shown (a room drawn anew)
zi_reset:
    ld hl,zi_objs
    ld de,zi_objs+1
    ld bc,ZIO_SIZE*ZI_OBJS-1
    ld (hl),0
    ldir
    ret

;@@ zi_draw_o
;@deps zi_draw zi_reset
; A = a room: drawn, with no object shown (they are placed again)
zi_draw_o:
    push af
    call zi_reset
    pop af
    jp zi_draw

; ---- collisions: boxes against the room's blocks (SPEC C14) ----
; A solid block fills its cell: x 16 cx to 16 cx + 15, y 16 cy to
; 16 cy + 15, z 12 cz to 12 cz + 11; a flat one (a floor's slab) fills
; nothing. The ground is z = 0; the room's sides are walls.

;@@ zi_cvars
;@ram zi_x0 1
;@ram zi_x1 1
;@ram zi_y0 1
;@ram zi_y1 1
;@ram zi_z0 1
;@ram zi_z1 1
;@ram zi_cz2 1
;@ram zi_bx 1
;@ram zi_by 1
;@ram zi_bw 1
;@ram zi_bd 1
;@ram zi_hit 4

;@@ zi_div12
; A = A / 12 (A < 192)
zi_div12:
    ld b,0
.d:
    sub 12
    jr c,.e
    inc b
    jr .d
.e:
    ld a,b
    ret

;@@ zi_solid
;@deps zi_vars zi_cvars
; whether a solid block is in the cells [zi_x0, zi_x1] x [zi_y0, zi_y1]
; of the layer zi_cz2: NZ (A = 1) if one is, Z if none. A block inset
; (its flags' bits 1 to 3) is solid only in its square that much inside
; its cell, met if the box (zi_bx, zi_by, zi_bw, zi_bd: zi_feet's) does;
; the solid square found is left in zi_hit (x from, to, y from, to), as
; Knight Lore's objects have each their own size
zi_solid:
    ld a,(zi_y0)
    ld c,a
.y:
    ld a,(zi_x0)
    ld b,a
.x:
    ; the cell (B, C, zi_cz2): cells + (cz Y + cy) X + cx
    push bc
    ld a,(zi_cz2)
    ld e,a
    ld d,0
    ld hl,0
    or a
    jr z,.nz
    push bc
    ld b,a
    ld de,ZI_X*ZI_Y
.mz:
    add hl,de
    djnz .mz
    pop bc
.nz:
    ld a,c
    or a
    jr z,.ny
    ld de,ZI_X
.my:
    add hl,de
    dec c
    jr nz,.my
.ny:
    ld e,b
    ld d,0
    add hl,de
    ld de,(zi_cells)
    add hl,de
    ld a,(hl)
    pop bc
    or a
    jr z,.empty
    ld e,a                  ; a flat block fills nothing
    ld d,0
    ld hl,zi_bflags
    add hl,de
    ld a,(hl)
    rra
    jr c,.empty
    and 7                   ; E: its inset (its solid square that much
    ld e,a                  ; inside the cell each side)
    ld hl,zi_hit            ; the square: 16 cx + E to 16 cx + 15 - E,
    ld a,b                  ; and so along y (zi_hit: x from, to, y
    call .square            ; from, to)
    ld a,c
    call .square
    ld a,e
    or a
    jr z,.hit               ; a whole cell: the box is in it
    ld hl,zi_hit            ; else the box [b, b + w - 1] along x and y
    ld a,(zi_bx)            ; against the square: in it, or not
    ld d,a
    ld a,(zi_bw)
    call .misses
    jr c,.empty
    ld a,(zi_by)
    ld d,a
    ld a,(zi_bd)
    call .misses
    jr c,.empty
.hit:
    ld a,1
    or a
    ret
.empty:
    ld a,(zi_x1)
    cp b
    jr z,.nx
    inc b
    jr .x
.nx:
    ld a,(zi_y1)
    cp c
    jr z,.none
    inc c
    jp .y
.none:
    xor a
    ret
; (HL) the square's from and to along an axis, D the box's start, A its
; length: carry if they miss each other; else HL past them
.misses:
    add a,d
    dec a                   ; the box's last unit
    cp (hl)
    ret c                   ; the box ends before the square
    inc hl
    ld a,(hl)
    inc hl
    cp d
    ret                     ; carry: the square ends before the box
; A the cell along an axis, E the inset: (HL) its square's from and to
.square:
    add a,a
    add a,a
    add a,a
    add a,a
    ld d,a
    add a,e
    ld (hl),a
    inc hl
    ld a,d
    add a,15
    sub e
    ld (hl),a
    inc hl
    ret

;@@ zi_feet
;@deps zi_cvars
; the footprint x = A, y = B, its width C, depth D: its cells, zi_x0 to
; zi_x1 and zi_y0 to zi_y1; carry if it leaves the room
zi_feet:
    ld (zi_bx),a            ; (the box, for the blocks inset in their cells)
    ld e,a
    ld a,b
    ld (zi_by),a
    ld a,c
    ld (zi_bw),a
    ld a,d
    ld (zi_bd),a
    ld a,e
    srl a
    srl a
    srl a
    srl a
    ld (zi_x0),a
    ld a,e
    add a,c
    ret c
    dec a
    cp ZI_X*16
    ccf
    ret c
    srl a
    srl a
    srl a
    srl a
    ld (zi_x1),a
    ld a,b
    srl a
    srl a
    srl a
    srl a
    ld (zi_y0),a
    ld a,b
    add a,d
    ret c
    dec a
    cp ZI_Y*16
    ccf
    ret c
    srl a
    srl a
    srl a
    srl a
    ld (zi_y1),a
    or a
    ret

;@@ zi_free
;@deps zi_vars zi_cvars zi_feet zi_solid zi_div12
; A = x, B = y, C = z, D = width, E = depth, L = height: A = 1 if the box
; is in the room and in no solid block, else 0
zi_free:
    push hl
    push bc
    ld h,c                  ; (z)
    ld c,d
    ld d,e
    call zi_feet
    pop bc
    pop hl
    jr c,.no
    ld a,c                  ; its layers: z / 12 to (z + h - 1) / 12
    push hl
    call zi_div12
    ld (zi_z0),a
    pop hl
    ld a,c
    add a,l
    dec a
    call zi_div12
    cp ZI_Z
    jr c,.top
    ld a,ZI_Z-1             ; (above the room's top: free there)
.top:
    ld (zi_z1),a
    ld a,(zi_z0)
    cp ZI_Z
    jr nc,.yes
.layer:
    ld (zi_cz2),a
    call zi_solid
    jr nz,.no
    ld a,(zi_cz2)
    ld hl,zi_z1
    cp (hl)
    jr nc,.yes
    inc a
    jr .layer
.yes:
    ld a,1
    ret
.no:
    xor a
    ret

;@@ zi_floor
;@deps zi_vars zi_cvars zi_feet zi_solid zi_div12
; A = x, B = y, C = z, D = width, E = depth: A = the highest top of a
; solid block under the footprint at or below z (12 (cz + 1)), B, C its
; cell (zi_solid's), else 0
zi_floor:
    push bc
    ld c,d
    ld d,e
    call zi_feet
    pop bc
    jr c,.ground
    ld a,c                  ; the layers whose tops are at or below z
    call zi_div12           ; z / 12: the first is the one below it
    or a
    jr z,.ground
    cp ZI_Z+1
    jr c,.from
    ld a,ZI_Z
.from:
    dec a
.layer:
    ld (zi_cz2),a
    call zi_solid
    jr nz,.found
    ld a,(zi_cz2)
    or a
    jr z,.ground
    dec a
    jr .layer
.found:
    ld a,(zi_cz2)           ; its top: 12 (cz + 1)
    inc a
    ld e,a
    add a,a
    add a,e
    add a,a
    add a,a
    ret
.ground:
    xor a
    ret

;@@ zi_hitat
;@deps zi_cvars
; A = 0 to 3: the solid square the last free() or floor() found in the
; way: its x from, x to, y from, y to (in units, both ends in it)
zi_hitat:
    ld e,a
    ld d,0
    ld hl,zi_hit
    add hl,de
    ld a,(hl)
    ret

;@@ zi_cellat
;@deps zi_vars
; A = cx, B = cy, C = cz: A = the block in that cell (0: empty, or out of
; the room)
zi_cellat:
    cp ZI_X
    jr nc,.out
    ld e,a
    ld a,b
    cp ZI_Y
    jr nc,.out
    ld a,c
    cp ZI_Z
    jr nc,.out
    ld d,0
    ld hl,(zi_cells)
    add hl,de
    ld a,b
    or a
    jr z,.ny
    ld de,ZI_X
.y:
    add hl,de
    djnz .y
.ny:
    ld a,c
    or a
    jr z,.nz
    ld b,a
    ld de,ZI_X*ZI_Y
.z:
    add hl,de
    djnz .z
.nz:
    ld a,(hl)
    ret
.out:
    xor a
    ret

;@@ zi_rvars
;@ram zi_rbuf 256
; a room the game builds (W.set, W.clear), drawn by W.draw(255): its cells
; as a room file's, layer by layer from the floor up, each by rows
zi_rvars:

;@@ zi_set
;@deps zi_rvars
; W.set(cx, cy, cz, b): A = cx, B = cy, C = cz, D = the block (0 empty)
zi_set:
    ld e,a
    ld hl,zi_rbuf
    ld a,d
    ld d,0
    add hl,de
    ld e,a                  ; E: the block
    ld a,b
    or a
    jr z,.ny
    push de
    ld de,ZI_X
.y:
    add hl,de
    djnz .y
    pop de
.ny:
    ld a,c
    or a
    jr z,.nz
    ld b,a
    push de
    ld de,ZI_X*ZI_Y
.z:
    add hl,de
    djnz .z
    pop de
.nz:
    ld (hl),e
    ret

;@@ zi_clear
;@deps zi_rvars
; W.clear(b): every cell of the room built block A
zi_clear:
    ld hl,zi_rbuf
    ld (hl),a
    ld de,zi_rbuf+1
    ld bc,ZI_X*ZI_Y*ZI_Z-1
    ldir
    ret

;@@ zi_fsel
;@deps zi_fvars
; A = a block: a painted one (ZI_FACE1 on, blocks.txt's block NAME face
; BASE left|right) A its base's number, its face noted (zi_fon, zi_fside,
; zi_fsrc); another as it is (zi_fon 0)
zi_fsel:
    cp ZI_FACE1
    jr nc,.f
    push af
    xor a
    ld (zi_fon),a
    pop af
    ret
.f:
    sub ZI_FACE1
    add a,a
    add a,a
    ld l,a
    ld h,0
    ld de,zi_faces
    add hl,de
    ld a,1
    ld (zi_fon),a
    inc hl
    ld a,(hl)
    ld (zi_fside),a
    inc hl
    ld e,(hl)
    inc hl
    ld d,(hl)
    ld (zi_fsrc),de
    dec hl
    dec hl
    dec hl
    ld a,(hl)               ; its base
    ret

;@@ zi_faceat
;@deps zi_fvars
; A = a painted block (ZI_FACE1 on): HL = its face's 24 bytes (the faces'
; table and their bytes are in the home)
zi_faceat:
    sub ZI_FACE1
    add a,a
    add a,a
    ld l,a
    ld h,0
    ld de,zi_faces+2
    add hl,de
    ld e,(hl)
    inc hl
    ld d,(hl)
    ex de,hl
    ret

;@@ zi_fvars
;@ram zi_fon 1
;@ram zi_fside 1
;@ram zi_fsrc 2
;@ram zi_ftop 2
;@ram zi_fmode 1
;@ram zi_fcol 1
;@ram zi_fx 1
;@ram zi_fm 1
;@ram zi_fk 1
;@ram zi_fr 1
;@ram zi_fn 1
;@ram zi_fs 2
zi_fvars:

;@@ zi_fpaint
;@deps zi_fvars zi_ovars zi_mul
;@if ZX
;@deps zx_ula_addr
;@endif
; a painted block's face (16 x 12 pixels, 2 bytes a line) over its base
; just drawn: on the screen (zi_fmode 0) or in zi_buf's rectangle (1); A
; its column (signed), zi_ftop its top line (signed). The face slopes as
; the block's: each two pixels across a line lower (left: 8 + p, right:
; 15 - p, for the pair p), so drawn by pairs of columns, each its lines
; down: a line's two bits (buffer ^ ((buffer ^ face) & mask))
zi_fpaint:
    ld (zi_fcol),a
    ld c,0                  ; C: the pair, 0..7
.p:
    push bc
    ld a,c
    rrca
    rrca
    and 1
    ld (zi_fk),a            ; its byte in the face's line
    ld b,a
    ld a,(zi_fside)
    add a,a
    add a,b
    ld hl,zi_fcol
    add a,(hl)
    ld e,a                  ; E: its column (signed)
    bit 7,a
    jp nz,.np
    ld a,(zi_fmode)
    or a
    jr nz,.cb
    ld a,e
    cp 32
    jp nc,.np
    ld d,0                  ; the lines: [0, 192)
    ld b,192
    jr .cl
.cb:
    ld a,(zi_rc0)           ; the rectangle's columns and lines
    ld d,a
    ld a,e
    cp d
    jp c,.np
    ld a,(zi_rc1)
    ld d,a
    ld a,e
    cp d
    jp nc,.np
    ld a,(zi_rl0)
    ld d,a
    ld a,(zi_rl1)
    ld b,a
.cl:
    ld a,e
    ld (zi_fx),a
    ; its first line S = top + 1 + (left: 8 + p; right: 15 - p)
    ld a,(zi_fside)
    or a
    ld a,c
    jr z,.sl
    neg
    add a,16
    jr .s
.sl:
    add a,9
.s:
    push de                 ; D: the lines' first; B: past them
    ld e,a
    ld d,0
    ld hl,(zi_ftop)
    add hl,de
    ld (zi_fs),hl
    pop de
    ; its lines drawn: r0 = D - S, r1 = B - S, each within 0..12
    ld l,d
    ld h,0
    ld de,(zi_fs)
    or a
    sbc hl,de
    call .clamp
    ld (zi_fr),a
    ld l,b
    ld h,0
    or a
    sbc hl,de
    call .clamp
    ld hl,zi_fr
    sub (hl)
    jp z,.np
    jp c,.np
    ld (zi_fn),a
    ld a,c                  ; the mask: 0xC0 >> 2 (p & 3)
    and 3
    ld b,a
    ld a,0xC0
    jr z,.m1
.m0:
    rrca
    rrca
    djnz .m0
.m1:
    ld (zi_fm),a
    ld a,(zi_fr)            ; the face's byte: its 2 r0 + k
    add a,a
    ld hl,zi_fk
    add a,(hl)
    ld e,a
    ld d,0
    ld hl,(zi_fsrc)
    add hl,de
    push hl
    ld a,(zi_fr)            ; its first line drawn: S + r0
    ld e,a
    ld d,0
    ld hl,(zi_fs)
    add hl,de
;@if ZX
    ld a,(zi_fmode)
    or a
    jr nz,.ab
    ld e,l
    ld a,(zi_fx)
    call zx_ula_addr
    jr .ad
;@endif
.ab:
    ld a,(zi_rl0)
    ld d,a
    ld a,l
    sub d
    ld hl,zi_pitch
    ld e,(hl)
    call zi_mul
    ld a,(zi_rc0)
    ld d,a
    ld a,(zi_fx)
    sub d
    ld e,a
    ld d,0
    add hl,de
    ld de,zi_buf
    add hl,de
.ad:
    pop de                  ; DE: the face's byte
    ld a,(zi_fn)
    ld b,a
.ln:
    ld a,(zi_fm)
    ld c,a
    ld a,(de)
    xor (hl)
    and c
    xor (hl)
    ld (hl),a
    inc de
    inc de
    ld a,(zi_fmode)
    or a
    jr nz,.nb
    inc h                   ; the screen's next line
    ld a,h
    and 7
    jr nz,.nx
    ld a,l
    add a,32
    ld l,a
    jr c,.nx
    ld a,h
    sub 8
    ld h,a
    jr .nx
.nb:
    push de
    ld a,(zi_pitch)
    ld e,a
    ld d,0
    add hl,de
    pop de
.nx:
    djnz .ln
.np:
    pop bc
    inc c
    ld a,c
    cp 8
    jp c,.p
    ret
.clamp:
    ; HL (signed) within 0..12: A
    bit 7,h
    jr nz,.c0
    ld a,h
    or a
    jr nz,.c12
    ld a,l
    cp 13
    ret c
.c12:
    ld a,12
    ret
.c0:
    xor a
    ret

;@@ zi_srow
;@ram zi_ouse 1
;@ram zi_sw 1
;@ram zi_ss 1
;@ram zi_sf 1
;@ram zi_sn 1
;@ram zi_st 6
; once (a world's pictures stored once, Gunfright's way): HL = a picture's
; line (zi_sw pairs, each a mask, 1 opaque, and a picture), DE = where it
; goes: shifted right as zi_ss says (the shift's page, 0 none) and, zi_sf,
; flipped (zi_shtab, the compiler's: for s = 2, 4, 6 a byte shifted right
; s bits, page zi_shtab / 256 + s - 2, the bits it pushes into the next
; byte the page after; each byte's bits reversed, + 6): zi_sw + 1 pairs, each its mask the drawing's (1: nothing).
; Read first (in place, wider). HL past the line, DE past what it wrote
zi_srow:
    push de
    ld de,zi_st
    ld a,(zi_sw)
    add a,a
    ld c,a
    ld b,0
    ldir
    pop de
    push hl
    ld a,(zi_sf)
    or a
    jr z,.nf
    ; flipped: each byte's bits reversed, the pairs the other way (3 at most)
    push de
    ld a,(zi_sw)
    add a,a
    ld b,a
    ld hl,zi_st
    ld d,(zi_shtab >> 8) + 6
.rv:
    ld e,(hl)
    ld a,(de)
    ld (hl),a
    inc hl
    djnz .rv
    pop de
    ld a,(zi_sw)
    cp 2
    jr c,.nf
    jr z,.two
    ld hl,(zi_st)
    ld bc,(zi_st+4)
    ld (zi_st),bc
    ld (zi_st+4),hl
    jr .nf
.two:
    ld hl,(zi_st)
    ld bc,(zi_st+2)
    ld (zi_st),bc
    ld (zi_st+2),hl
.nf:
    ld hl,zi_st
    ld a,(zi_sw)
    ld (zi_sn),a
    ld a,(zi_ss)
    or a
    jr nz,.sh
.c0:
    ld a,(hl)               ; as it is: the mask the drawing's
    cpl
    ld (de),a
    inc hl
    inc de
    ld a,(hl)
    ld (de),a
    inc hl
    inc de
    ld a,(zi_sn)
    dec a
    ld (zi_sn),a
    jr nz,.c0
    ld a,255                ; (its last pair: nothing)
    ld (de),a
    inc de
    xor a
    ld (de),a
    inc de
    pop hl
    ret
.sh:
    ld bc,0                 ; the bits pushed on: C the mask's, B the picture's
.sl:
    ld a,(hl)
    inc hl
    push hl
    ld l,a
    ld a,(zi_ss)
    ld h,a
    ld a,(hl)
    or c
    cpl
    ld (de),a
    inc de
    inc h
    ld c,(hl)
    pop hl
    ld a,(hl)
    inc hl
    push hl
    ld l,a
    ld a,(zi_ss)
    ld h,a
    ld a,(hl)
    or b
    ld (de),a
    inc de
    inc h
    ld b,(hl)
    pop hl
    ld a,(zi_sn)
    dec a
    ld (zi_sn),a
    jr nz,.sl
    ld a,c
    cpl
    ld (de),a
    inc de
    ld a,b
    ld (de),a
    inc de
    pop hl
    ret
