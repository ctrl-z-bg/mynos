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
; A = a block (1-255): drawn at the cell (zi_cx, zi_cy, zi_cz) through its
; mask, its lines off the screen left out
zi_block:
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
    ret

;@@ zi_draw
;@deps zi_vars zi_cell zi_block
; A = a room: the screen cleared, the room's colours, its blocks drawn
; from the back (cx + cy, then cz from the floor up): each in front of
; what is behind it
zi_draw:
    ld l,a
    ld h,0
    add hl,hl
    ld de,zi_rooms_addr
    add hl,de
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    ld (zi_cells),hl
    ld hl,0x4000            ; the bitmap cleared
    ld de,0x4001
    ld bc,6143
    ld (hl),0
    ldir
    ld hl,0x5800            ; the room's colours
    ld de,0x5801
    ld bc,767
    ld (hl),ZI_ATTR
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
