; tzxload.asm: Zeta's turbo loader of a .tzx (zt build --tzx: zt.ml, which
; puts its constants before it and its table after it; mynos-4zav.57).
; Loaded at 0x6000 by the ROM (the BASIC's LOAD "" CODE), it reads the
; tape itself, at about twice the ROM's speed, a turbo block for each part
; of memory (its pilot, its sync, the flag 0xFF, the bytes, their XOR),
; heard as the ROM's: first the loading screen's top (its picture), then,
; in the black under it, a labyrinth drawn (a new one at each load: the R
; register and BASIC's FRAMES its seed) and Ariadne's thread with it,
; unseen (ink black on black), and, as the program and the banks load,
; its squares lit one by one between the bytes, from its door to the
; Minotaur at its heart (the owner's: the tape never stopped for them;
; all of it at the last); a moment on him (the title's picture loaded
; then, over the loading one, if the game has one; Knossos's draws its
; own), the memory as a snapshot's, the game's boot. Its own
; RAM (0x6000-0x7FFF) is cleared before the game starts: it costs the game
; nothing. The edges read as the ROM's own method (a count while the level
; holds, the border striped at each edge: red and black), its own code.
;
; From zt: TL_M128; TL_R, TL_BLOCK, TL_CORE_LEN (tzxcore.asm, the tape's
; reading: where it runs, its entry, its bytes); TL_BUF, TL_BUFN (the
; program's bytes at TL_R, loaded aside, put there last); TL_NQ (the bytes after the labyrinth, a quarter: the
; thread's pace); TL_PAST, TL_PASTA, TL_PASTN (the RAM past the program
; cleared: from TL_PASTA, TL_PASTN + 1 bytes); TL_CLS (no loading
; screen: cleared at the end); TL_ATTR (the attribute under the picture);
; the timings: TL_D, TL_DB0 and TL_DTHR (a bit), TL_PB0, TL_PTHR and TL_PN
; (the pilot: pairs over TL_PTHR, 256 - TL_PN of them), TL_SB0 and TL_STHR
; (the sync); and after it tl_table: entries (the 0x7FFD value or 0xFF,
; clear the bank first 1/0, dw where, dw how many), 0xFD (the labyrinth
; now), 0xFC (the thread whole: the Minotaur), 0xFE (the end).

TL_GRID  equ 0x6800                     ; the labyrinth, 11 rows of 32 (31 used): 1 a wall
TL_DIST  equ 0x6960                     ; each square's distance from the heart (0xFF: none)
TL_PATH  equ 0x6AC0                     ; the thread's squares, the door's first (words)
TL_QUEUE equ 0x6D80                     ; the search's queue, the carving's stack (words)
TL_ROW0  equ 12                         ; the screen's row of the labyrinth's first
TL_HEART equ 5 * 32 + 15                ; the Minotaur's square
TL_DOOR  equ 9 * 32                     ; the door, in the left wall

    org 0x6000
tl_start:
    di
    ld sp,TL_SP                         ; (TL_R + 0x100; 0 on the 48K: its pushes at 0xFFFF down)
    ld hl,tl_core                       ; the tape's reading, where nothing slows it
    ld de,TL_R
    ld bc,TL_CORE_LEN
    ldir
    if TL_M128
    ld a,0x10
    ld bc,0x7FFD
    out (c),a
    endif
    xor a
    out (0xFE),a
    ld hl,0x4000
    ld de,0x4001
    ld bc,0x1AFF
    ld (hl),a
    ldir
    if TL_M128
    ; a 128K? (a 48K ignores 0x7FFD: its banks would load on each other,
    ; the game fall over after its title) bank 1's byte must not be bank 0's
    ld bc,0x7FFD
    ld hl,0xC000
    ld (hl),0x55
    ld a,0x11
    out (c),a
    ld (hl),0xAA
    ld a,0x10
    out (c),a
    ld a,(hl)
    cp 0x55
    jp nz,tl_48k
    endif
    ; the labyrinth's seed: R now (when the tape and the hand brought us
    ; here), mixed with BASIC's FRAMES (the fiftieths since the machine
    ; was switched on: when LOAD was typed; an emulator, exact, varies by
    ; it alone); never 0
    ld a,r
    ld hl,(0x5C78)
    xor l
    ld l,a
    ld a,h
    xor 0xA5
    ld h,a
    or l
    jr nz,tl_seeded
    inc l
tl_seeded:
    ld (tl_seed),hl
    ; the thread's registers (tzxcore.asm): none lit till it is drawn
    exx
    ld bc,0
    ld hl,TL_PATH
    exx
    ld iy,0
    ld hl,tl_table
tl_next:
    ld a,(hl)
    inc hl
    cp 0xFE
    jp z,tl_done
    cp 0xFD
    jr nz,tl_nx2
    push hl
    call tl_maze
    pop hl
    jr tl_next
tl_nx2:
    cp 0xFC
    jr nz,tl_blk
    push hl
    call tl_heart
    pop hl
    jr tl_next
tl_blk:
    ld c,(hl)
    inc hl
    cp 0xFF
    jr z,tl_place
    push hl
    push bc
    ld bc,0x7FFD
    out (c),a
    pop bc
    ld a,c
    or a
    jr z,tl_paged
    ld hl,0xC000
    ld de,0xC001
    ld bc,0x3FFF
    ld (hl),0
    ldir
tl_paged:
    pop hl
tl_place:
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    push de
    pop ix
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld (tl_tbl),hl
    ld (tl_rest),de
    ld a,d
    or e
    jr z,tl_blk_end                     ; (an empty bank: no block)
    call TL_BLOCK
    jp nc,tl_fail
tl_blk_end:
    ld hl,(tl_tbl)
    jp tl_next

; a 48K: "THIS GAME NEEDS A 128K SPECTRUM" in the ROM's letters, the
; border red, the machine stopped
tl_48k:
    ld hl,tl_need
    ld de,0x4860                        ; (row 11)
tl_48k1:
    ld a,(hl)
    or a
    jr z,tl_48k3
    push hl
    push de
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld bc,0x3C00                        ; (the ROM's font, from its space)
    add hl,bc
    ld b,8
tl_48k2:
    ld a,(hl)
    ld (de),a
    inc hl
    inc d
    djnz tl_48k2
    pop de
    pop hl
    inc hl
    inc e
    jr tl_48k1
tl_48k3:
    ld hl,0x5960
    ld de,0x5961
    ld bc,31
    ld (hl),0x47
    ldir
    jr tl_fail1
tl_need:
    db "THIS GAME NEEDS A 128K SPECTRUM", 0

; a tape error: the border red, the machine stopped (rewind, and load again)
tl_fail:
    if TL_DEBUG
    ; (a debugging build: the state shown at the screen's bottom row,
    ; each byte a pixel row 8 wide, white: IX, DE, B, H, L, C, the table
    ; entry's address, the bytes left of it)
    ld (tl_dbg),ix
    ld (tl_dbg + 2),de
    ld a,b
    ld (tl_dbg + 4),a
    ld a,h
    ld (tl_dbg + 5),a
    ld a,l
    ld (tl_dbg + 6),a
    ld a,c
    ld (tl_dbg + 7),a
    ld hl,(tl_tbl)
    ld (tl_dbg + 8),hl
    ld hl,(tl_rest)
    ld (tl_dbg + 10),hl
    ld hl,tl_dbg
    ld de,0x50E0
    ld b,12
tl_fd1:
    ld a,(hl)
    push de
    push bc
    ld b,8
tl_fd2:
    ld (de),a
    inc d
    djnz tl_fd2
    pop bc
    pop de
    inc e
    inc e
    inc hl
    djnz tl_fd1
    ld hl,0x5AE0
    ld b,32
tl_fd3:
    ld (hl),0x47
    inc hl
    djnz tl_fd3
    ; the counts' tallies (0x7200, 256 bytes) on row 22: line l its 32 from l * 32
    ld hl,0x7200
    ld de,0x50C0
    ld c,8
tl_fd4:
    push de
    ld b,32
tl_fd5:
    ld a,(hl)
    ld (de),a
    inc hl
    inc e
    djnz tl_fd5
    pop de
    inc d
    dec c
    jr nz,tl_fd4
    ld hl,0x5AC0
    ld b,32
tl_fd6:
    ld (hl),0x47
    inc hl
    djnz tl_fd6
    endif
tl_fail1:
    ld a,2
    out (0xFE),a
    jr tl_fail1

; ---- the labyrinth ----

; a random byte in A (a 16-bit Galois LFSR)
tl_rand:
    ld hl,(tl_seed)
    srl h
    rr l
    jr nc,tl_r1
    ld a,h
    xor 0xB4
    ld h,a
tl_r1:
    ld (tl_seed),hl
    ld a,l
    ret

; DE a square: HL its first pixel line on the screen, DE its attribute
tl_cell:
    ld a,e
    and 31
    ld c,a
    ld a,e
    rlca
    rlca
    rlca
    and 7
    ld b,a
    ld a,d
    rlca
    rlca
    rlca
    or b
    add a,TL_ROW0
    ld b,a
    and 0x18
    or 0x40
    ld h,a
    ld a,b
    and 7
    rrca
    rrca
    rrca
    or c
    ld l,a
    push hl
    ld l,b
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld a,l
    or c
    ld l,a
    ld de,0x5800
    add hl,de
    ex de,hl
    pop hl
    ret

; DE a square, IY its 8 lines, A its attribute: drawn
tl_glyph:
    push af
    call tl_cell
    pop af
    ld (de),a
    ld b,8
tl_gl1:
    ld a,(iy+0)
    ld (hl),a
    inc iy
    inc h
    djnz tl_gl1
    ret

; the labyrinth carved (from the heart: a depth-first walk, its turns at
; random), its door opened, each square's distance from the heart, the
; thread's way from the door, then drawn
tl_maze:
    ld hl,TL_GRID
    ld de,TL_GRID + 1
    ld bc,351
    ld (hl),1
    ldir
    xor a
    ld (TL_GRID + TL_HEART),a
    ld ix,TL_QUEUE
    ld (ix+0),TL_HEART
    ld (ix+1),0
tl_m1:
    ld e,(ix+0)
    ld d,(ix+1)
    xor a
    ld (tl_nbn),a
    ld hl,tl_nb
    ld (tl_nbp),hl
    ld a,e
    and 31                              ; the column
    cp 3
    jr c,tl_m_r
    ld hl,-2
    call tl_try
tl_m_r:
    ld a,e
    and 31
    cp 28
    jr nc,tl_m_u
    ld hl,2
    call tl_try
tl_m_u:
    ld a,d                              ; a row above 3 to go up to: g >= 96
    or a
    jr nz,tl_m_u2
    ld a,e
    cp 0x60
    jr c,tl_m_d
tl_m_u2:
    ld hl,-64
    call tl_try
tl_m_d:
    ld a,d                              ; a row under 9 to go down to: g < 256
    or a
    jr nz,tl_m_n
    ld hl,64
    call tl_try
tl_m_n:
    ld a,(tl_nbn)
    or a
    jr nz,tl_m_go
    dec ix                              ; none: back
    dec ix
    push ix
    pop hl
    ld bc,TL_QUEUE
    and a
    sbc hl,bc
    jr nc,tl_m1
    jr tl_m_done
tl_m_go:
    ld c,a
    call tl_rand
    and 3
tl_m_mod:
    cp c
    jr c,tl_m_pick
    sub c
    jr tl_m_mod
tl_m_pick:
    add a,a
    ld l,a
    ld h,0
    ld bc,tl_nb
    add hl,bc
    ld c,(hl)
    inc hl
    ld b,(hl)                           ; BC the next square
    ld h,b
    ld l,c
    add hl,de
    srl h
    rr l                                ; the wall between
    push bc
    ld bc,TL_GRID
    add hl,bc
    ld (hl),0
    pop bc
    ld hl,TL_GRID
    add hl,bc
    ld (hl),0
    inc ix
    inc ix
    ld (ix+0),c
    ld (ix+1),b
    jp tl_m1
tl_m_done:
    xor a
    ld (TL_GRID + TL_DOOR),a
    ; the distances from the heart (a search, breadth first)
    ld hl,TL_DIST
    ld de,TL_DIST + 1
    ld bc,351
    ld (hl),0xFF
    ldir
    xor a
    ld (TL_DIST + TL_HEART),a
    ld hl,TL_QUEUE
    ld (hl),TL_HEART
    inc hl
    ld (hl),0
    inc hl
    ld (tl_qt),hl
    ld hl,TL_QUEUE
tl_b1:
    ld (tl_qh),hl
    ld de,(tl_qt)
    and a
    sbc hl,de
    jr nc,tl_b_done
    ld hl,(tl_qh)
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld (tl_qh),hl
    ld hl,TL_DIST
    add hl,de
    ld a,(hl)
    inc a
    ld (tl_dd),a
    ld hl,-1
    call tl_near
    ld hl,1
    call tl_near
    ld hl,-32
    call tl_near
    ld hl,32
    call tl_near
    ld hl,(tl_qh)
    jr tl_b1
tl_b_done:
    ; the thread's way: from the door, down the distances, to the square
    ; before the heart
    ld de,TL_DOOR
    ld ix,TL_PATH
    ld bc,0
tl_w1:
    ld (ix+0),e
    ld (ix+1),d
    inc ix
    inc ix
    inc bc
    ld hl,TL_DIST
    add hl,de
    ld a,(hl)
    cp 2
    jr c,tl_w_end
    dec a
    ld (tl_dd),a
    ld hl,-1
    call tl_down
    jr z,tl_w1
    ld hl,1
    call tl_down
    jr z,tl_w1
    ld hl,-32
    call tl_down
    jr z,tl_w1
    ld hl,32
    call tl_down
    jr tl_w1
tl_w_end:
    ld (tl_plen),bc
    ; drawn: the walls, the floor, the Minotaur
    ld de,0
tl_d1:
    ld a,e
    and 31
    cp 31
    jr z,tl_d_next
    ld hl,TL_GRID
    add hl,de
    ld a,(hl)
    or a
    ld iy,tl_stone
    ld a,0x06                           ; the palace's yellow on black
    jr nz,tl_d_draw
    ld iy,tl_blank
    xor a
tl_d_draw:
    push de
    call tl_glyph
    pop de
tl_d_next:
    inc de
    ld hl,-352
    add hl,de
    jr nc,tl_d1
    ld de,TL_HEART
    ld iy,tl_bull
    ld a,0x47
    call tl_glyph
    ; the thread, all of it, unseen (its squares' ink black on black)
    ld hl,0
    ld (tl_pi),hl
tl_pd:
    call tl_thread
    ld hl,(tl_pi)
    ld de,(tl_plen)
    and a
    sbc hl,de
    jr c,tl_pd
    ; its squares their attributes' addresses (a square's row of 32 the
    ; screen's: 0x5800, the labyrinth's first row's, plus it)
    ld hl,TL_PATH
    ld bc,(tl_plen)
tl_pa:
    ld e,(hl)
    inc hl
    ld d,(hl)
    push hl
    ld hl,0x5800 + TL_ROW0 * 32
    add hl,de
    ex de,hl
    pop hl
    ld (hl),d
    dec hl
    ld (hl),e
    inc hl
    inc hl
    dec bc
    ld a,b
    or c
    jr nz,tl_pa
    ; its pace: a square each carry of IY + BC', BC' = squares * 65536 /
    ; the bytes (squares * 16384 / TL_NQ, down: never one too many)
    ld hl,(tl_plen)
    ld a,l
    and 3
    rrca
    rrca
    ld d,a
    ld e,0
    srl h
    rr l
    srl h
    rr l
    ld bc,TL_NQ
    call tl_div
    push de
    exx
    pop bc
    ld hl,TL_PATH
    exx
    ld iy,0
    ld a,1
    ld (tl_on),a
    ret

; HL:DE over BC (HL under BC): the quotient in DE
tl_div:
    ld a,16
tl_dv1:
    sla e
    rl d
    adc hl,hl
    jr c,tl_dv2
    sbc hl,bc
    jr nc,tl_dv3
    add hl,bc
    jr tl_dv4
tl_dv2:
    and a
    sbc hl,bc
tl_dv3:
    inc e
tl_dv4:
    dec a
    jr nz,tl_dv1
    ret

; HL an offset (2 away), DE the square: the one there, if not carved yet,
; put in tl_nb
tl_try:
    add hl,de
    push hl
    push de
    ld de,TL_GRID
    add hl,de
    ld a,(hl)
    pop de
    pop hl
    or a
    ret z
    push de
    ex de,hl
    ld hl,(tl_nbp)
    ld (hl),e
    inc hl
    ld (hl),d
    inc hl
    ld (tl_nbp),hl
    pop de
    ld hl,tl_nbn
    inc (hl)
    ret

; HL an offset (a step), DE the square: the one there, open and not
; reached yet, its distance tl_dd, queued
tl_near:
    add hl,de
    push de
    push hl
    ld de,TL_GRID
    add hl,de
    ld a,(hl)
    pop hl
    or a
    jr nz,tl_nr_out
    push hl
    ld de,TL_DIST
    add hl,de
    ld a,(hl)
    inc a
    jr nz,tl_nr_seen
    ld a,(tl_dd)
    ld (hl),a
    pop hl
    ex de,hl
    ld hl,(tl_qt)
    ld (hl),e
    inc hl
    ld (hl),d
    inc hl
    ld (tl_qt),hl
    pop de
    ret
tl_nr_seen:
    pop hl
tl_nr_out:
    pop de
    ret

; HL an offset, DE the square: Z and DE the one there if its distance is
; tl_dd (the way down to the heart)
tl_down:
    add hl,de
    push hl
    push de
    ld de,TL_DIST
    add hl,de
    ld a,(tl_dd)
    cp (hl)
    pop de
    pop hl
    ret nz
    ex de,hl
    ret

; the thread's next square: its line from the one before (the first's
; from outside, at its left) to the one after (the last's: none)
tl_thread:
    ld hl,(tl_pi)
    ld de,(tl_plen)
    and a
    sbc hl,de
    ret nc
    ld hl,(tl_pi)
    ld b,h
    ld c,l
    inc hl
    ld (tl_pi),hl
    ld h,b
    ld l,c
    add hl,hl
    ld de,TL_PATH
    add hl,de
    push hl
    ld e,(hl)
    inc hl
    ld d,(hl)
    ld (tl_g),de
    xor a
    ld (tl_arms),a
    ld a,b
    or c
    jr nz,tl_t_prev
    ld hl,(tl_g)
    dec hl
    jr tl_t_p2
tl_t_prev:
    pop hl
    push hl
    dec hl
    ld d,(hl)
    dec hl
    ld e,(hl)
    ex de,hl
tl_t_p2:
    call tl_arm
    pop hl
    inc bc
    push hl
    ld h,b
    ld l,c
    ld de,(tl_plen)
    and a
    sbc hl,de
    pop hl
    jr nc,tl_t_last
    inc hl
    inc hl
    ld e,(hl)
    inc hl
    ld d,(hl)
    ex de,hl
    call tl_arm
    jr tl_t_draw
tl_t_last:
    ld hl,TL_HEART                      ; the last: on to him
    call tl_arm
tl_t_draw:
    ; its eight lines: the arms up (lines 0-2), across (3-4), down (5-7)
    ld a,(tl_arms)
    ld c,a
    ld hl,tl_line
    ld b,8
    ld e,0
tl_td1:
    ld a,e
    cp 3
    jr nc,tl_td2
    ld a,c
    and 4
    jr z,tl_td0
    ld a,0x18
    jr tl_td9
tl_td2:
    cp 5
    jr nc,tl_td3
    ld d,0x18
    ld a,c
    and 1
    jr z,tl_td4
    ld a,d
    or 0xE0
    ld d,a
tl_td4:
    ld a,c
    and 2
    jr z,tl_td5
    ld a,d
    or 0x07
    ld d,a
tl_td5:
    ld a,d
    jr tl_td9
tl_td3:
    ld a,c
    and 8
    jr z,tl_td0
    ld a,0x18
    jr tl_td9
tl_td0:
    xor a
tl_td9:
    ld (hl),a
    inc hl
    inc e
    djnz tl_td1
    ld de,(tl_g)
    ld iy,tl_line
    xor a                               ; (unseen: lit as the load goes, tzxcore.asm)
    jp tl_glyph

; HL the square before or after, tl_g this one: its arm toward it
tl_arm:
    ld de,(tl_g)
    and a
    sbc hl,de
    ld a,l
    ld e,1
    cp 0xFF
    jr z,tl_arm1
    ld e,2
    cp 1
    jr z,tl_arm1
    ld e,4
    cp 0xE0
    jr z,tl_arm1
    ld e,8
tl_arm1:
    ld a,(tl_arms)
    or e
    ld (tl_arms),a
    ret

; ---- the end ----

; the thread at the heart: the Minotaur flashing, a moment on him (some
; 1.4 s, under the next block's pilot, 2.7 s: then the title's picture,
; if the game has one, loads over the loading one)
tl_heart:
    ld a,(tl_on)
    or a
    ret z
    ; the thread whole (what the pace left), none lit after
    exx
    ld bc,0
    exx
    ld hl,TL_PATH
    ld bc,(tl_plen)
tl_hl:
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld a,0x42
    ld (de),a
    dec bc
    ld a,b
    or c
    jr nz,tl_hl
    ld hl,0x5800 + (TL_ROW0 + 5) * 32 + 15
    ld (hl),0xC7
    ld d,3
tl_dl1:
    ld bc,0
tl_dl2:
    dec bc
    ld a,b
    or c
    jr nz,tl_dl2
    dec d
    jr nz,tl_dl1
    ret

tl_done:
    ; (the labyrinth left as it is: the game's first screen clears it, the
    ; owner's: no screen drawn over before it)
tl_go:
    di
    if TL_M128
    ld a,0x10
    ld bc,0x7FFD
    out (c),a
    endif
    if TL_PAST
    ld hl,TL_PASTA
    ld de,TL_PASTA + 1
    ld bc,TL_PASTN
    ld (hl),0
    ld a,b                  ; (TL_PASTN 0, a program ending a byte short of
    or c                    ; the top: that byte alone; an ldir of 0 would
    jr z,tl_past1           ; clear 64 KB, this loader with them)
    ldir
tl_past1:
    endif
    xor a
    out (0xFE),a
    if TL_CLS
    ld hl,0x4000
    ld de,0x4001
    ld bc,0x1AFF
    ld (hl),a
    ldir
    endif
    ; the RAM under the program (its variables from 0x5C00, this loader's
    ; too) cleared by these last steps, copied to 0x5B00
    ld hl,tl_tail
    ld de,0x5B00
    ld bc,tl_tail_end - tl_tail
    ldir
    jp 0x5B00
tl_tail:
    if TL_BUFN
    ld hl,TL_BUF                        ; the program's bytes where the tape's reading was
    ld de,TL_R
    ld bc,TL_BUFN
    ldir
    endif
    ld hl,0x5C00
    ld de,0x5C01
    ld bc,0x23FF
    ld (hl),0
    ldir
    jp 0x8000
tl_tail_end:

; ---- its glyphs, its variables ----

tl_stone:                               ; dry-laid ashlar
    db 0xFF, 0x81, 0x81, 0xFF, 0xFF, 0x18, 0x18, 0xFF
tl_blank:
    db 0, 0, 0, 0, 0, 0, 0, 0
tl_bull:                                ; the Minotaur: horns, his face
    db 0x81, 0xC3, 0x7E, 0x5A, 0x7E, 0x3C, 0x24, 0x18
tl_line:
    ds 8, 0
tl_seed: dw 0
tl_tbl:  dw 0
tl_rest: dw 0
tl_on:   db 0
tl_plen: dw 0
tl_pi:   dw 0
tl_g:    dw 0
tl_arms: db 0
tl_dd:   db 0
tl_nbn:  db 0
tl_nbp:  dw 0
tl_nb:   ds 8, 0
tl_qh:   dw 0
tl_qt:   dw 0
tl_dbg:  ds 12, 0
; (then zt's: tl_core, the tape's reading's bytes; tl_table)
