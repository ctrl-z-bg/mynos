;@if MSX2
; ---- V9938 screen 5 and VDP commands (SPEC §6). Linked into MSX2 builds only.
;
; Commands: the emitted code stores the arguments in rv_vcmd (the values of
; R#32..R#46, 15 bytes: SX SY DX DY NX NY as low/high pairs, CLR, ARG, CMD),
; then sets R#17 to the first register with auto-increment and writes the
; block on port 0x9B, once CE (S#2 bit 0) of the command still running is 0.
; S#2 is read with R#15 = 2 and R#15 is 0 again before interrupts can run
; (the BIOS interrupt reads S#0 without setting R#15). Main world (msxdsl-
; dun): the wait comes first, with interrupts enabled between polls
; (rt_vcmd_wi, returns with interrupts off), then the arguments and the
; block with interrupts off; the interrupt handler and `sys.atomic` wait
; with interrupts off (rt_vcmd_go / rt_vcmd_ce).

;@@ rt_s5_vars
;@ram rv_draw_page 1
;@ram rv_spr_hi 1
; rv_draw_page: vdp.draw_page(n), the page of a command without page=
; (its y's high byte); rv_spr_hi: A16..A14 of the sprite tables (R#14 for
; the sprite flushes): 0 in screen 4, 1 in screen 5 (0x7600), 2p+1 after
; vdp.sprite_tables(p)
rt_s5_vars:

;@@ rt_vcmd_vars
;@ram rv_vcmd 15
; the command block: rv_vcmd+0 SX, +2 SY, +4 DX, +6 DY, +8 NX, +10 NY,
; +12 CLR, +13 ARG, +14 CMD
rt_vcmd_vars:

;@@ rt_vcmd_ce
; wait until no command runs (S#2 CE = 0). Interrupts off. R#15 back to 0.
; Clobbers A. 98 T when the VDP is idle (with the call).
rt_vcmd_ce:
    ld a,2
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 2
.w: in a,(VDP_CTRL)
    rrca
    jr c,.w
    xor a
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 0 (the BIOS reads S#0)
    ret

;@@ rt_vcmd_busy
; A = 1 while a VDP command runs (S#2 CE), else 0. Interrupts off.
rt_vcmd_busy:
    ld a,2
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a
    in a,(VDP_CTRL)
    and 1
    ld b,a
    xor a
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a
    ld a,b
    ret

;@@ rt_vcmd_wi
;@di-out (its ei is between polls: it returns with interrupts off)
; main world: wait until no command runs (S#2 CE = 0) with interrupts
; enabled between the polls (each poll ~80 T with interrupts off, R#15 back
; to 0 before EI: a frame or line interrupt waits at most one poll, not the
; whole command). Returns with interrupts OFF, R#15 = 0 and CE = 0: the
; caller writes its command before enabling them (no other command can
; start in between). Clobbers A. Idle: 1 T more than rt_vcmd_ce.
rt_vcmd_wi:
.w: di
    ld a,2
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 2
    in a,(VDP_CTRL)
    rrca                    ; CF = CE
    ld a,0
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 0 (flags kept)
    ret nc
    ei                      ; an interrupt is taken after the jr
    jr .w

;@@ rt_vcmd_go
; A = the first command register (32, 34 or 36): wait until no command runs
; (S#2 CE), then R#17 = A with auto-increment; the caller writes the
; registers on port 0x9B. Interrupts off. Clobbers A, B. 160 T idle.
rt_vcmd_go:
    ld b,a
    ld a,2
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 2
.w: in a,(VDP_CTRL)
    rrca
    jr c,.w
    xor a
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 0
    ld a,b
    out (VDP_CTRL),a
    ld a,0x80 + 17
    out (VDP_CTRL),a        ; R#17 = A, auto-increment
    ret

;@@ rt_vcmd_r17
; R#17 = A (the first command register) with auto-increment, no CE wait
; (after rt_vcmd_wi, interrupts still off). Clobbers A.
rt_vcmd_r17:
    out (VDP_CTRL),a
    ld a,0x80 + 17
    out (VDP_CTRL),a        ; R#17 = A, auto-increment
    ret

;@@ rt_vcmd_dx
;@deps rt_vcmd_go rt_vcmd_vars
; issue R#36..R#46 from rv_vcmd+4 (LINE). Clobbers A, BC, HL.
rt_vcmd_dx:
    ld a,36
    call rt_vcmd_go
    ld hl,rv_vcmd+4
    ld c,0x9B
    rept 11
    outi
    endr
    ret

;@@ rt_vcmd_dxr
;@deps rt_vcmd_r17 rt_vcmd_vars
; rt_vcmd_dx after rt_vcmd_wi (no CE wait). Clobbers A, BC, HL.
rt_vcmd_dxr:
    ld a,36
    call rt_vcmd_r17
    ld hl,rv_vcmd+4
    ld c,0x9B
    rept 11
    outi
    endr
    ret

;@@ rt_vcmd_s7
;@deps rt_vcmd_ce
; POINT, after its registers: wait for the result, A = S#7 (the colour).
rt_vcmd_s7:
    call rt_vcmd_ce
    ld a,7
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 7
    in a,(VDP_CTRL)
    ld b,a
    xor a
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a
    ld a,b
    ret

;@@ rt_vline
;@deps rt_vline_a rt_vcmd_dx
; LINE from (DX, DY) to (x1 = NX low byte, y1 = NY low byte), both ends
; drawn (rt_vline_a), issued after the CE wait (interrupts off).
rt_vline:
    call rt_vline_a
    jp rt_vcmd_dx

;@@ rt_vline_a
;@deps rt_vcmd_vars
; LINE's registers in rv_vcmd: NX = the long side, NY = the short one,
; ARG = MAJ | DIX | DIY. Clobbers A, B, DE, HL.
rt_vline_a:
    ld b,0                  ; ARG
    ld a,(rv_vcmd+8)        ; x1
    ld hl,rv_vcmd+4
    sub (hl)                ; - x0
    jr nc,.x
    neg
    set 2,b                 ; DIX: to the left
.x: ld d,a                  ; |dx|
    ld a,(rv_vcmd+10)       ; y1
    ld hl,rv_vcmd+6
    sub (hl)                ; - y0
    jr nc,.y
    neg
    set 3,b                 ; DIY: up
.y: ld e,a                  ; |dy|
    cp d
    jr c,.xm
    set 0,b                 ; MAJ: the long side is y
    ld (rv_vcmd+8),a        ; NX = |dy|
    ld a,d
    ld (rv_vcmd+10),a       ; NY = |dx|
    jr .go
.xm:ld a,d
    ld (rv_vcmd+8),a        ; NX = |dx|
    ld a,e
    ld (rv_vcmd+10),a       ; NY = |dy|
.go:xor a
    ld (rv_vcmd+9),a
    ld (rv_vcmd+11),a
    ld a,b
    ld (rv_vcmd+13),a
    ret

;@@ rt_screen5
;@deps rt_s5_vars rt_spr2_vars rt_wrvdp rt_vfill
; rt_screen's screen 5 part (after CHGMOD): 212 lines (R#9 LN), the sprite
; tables at their BIOS place 0x7600/0x7800 (R#14 = 1 for the flushes),
; the sprite colour table cleared (the NMS 8250 BIOS leaves 0x55 there),
; draw page 0.
rt_screen5:
    xor a
    ld (rv_draw_page),a
    inc a
    ld (rv_spr_hi),a
    ld (rv_sdirty),sp       ; new tables: the next fixed-sprite flush writes them
    ld hl,0x7600
    ld (ATRBAS),hl
    ld hl,0x7800
    ld (PATBAS),hl
    ld hl,rv_scol           ; no sprite colour entry written yet
    ld b,32
.k: ld (hl),0xFE
    inc hl
    djnz .k
    di
    ld a,(RG9SAV)
    or 0x80                 ; LN: 212 lines
    ld b,a
    ld c,9
    call rt_wrvdp
    ld a,1
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a        ; R#14 = 1: 0x4000..0x7FFF
    ld hl,0x3400            ; the sprite colour table, 0x7400 (512 bytes) = 0
    ld bc,512
    ld e,0
    call rt_vfill
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    xor a
    ld (rv_mchg),a          ; set up: the flushes write again (rt_screen)
    ei
    ret

;@@ rt_spr_tables
;@deps rt_s5_vars rt_spr2_vars rt_wrvdp rt_vfill
; vdp.sprite_tables(A = page): the sprite colour table, attributes and
; patterns of screen 5 at page*0x8000 + 0x7400 / 0x7600 / 0x7800 (R#5 =
; 0xEF, R#11 = page, R#6 = page*16 + 15): colour table cleared, SAT
; terminated (216); the flushes write there (rv_spr_hi). Interrupts off.
rt_spr_tables:
;@if SC78
;@deps rt_spr_tables78
    ld e,a
    ld a,(SCRMOD)
    cp 7
    ld a,e
    jp nc,rt_spr_tables78
;@endif
    and 3
    ld e,a
    add a,a
    inc a
    ld (rv_spr_hi),a
    ld b,0xEF
    ld c,5
    call rt_wrvdp
    ld b,e
    ld c,11
    call rt_wrvdp
    ld a,e
    rlca
    rlca
    rlca
    rlca
    or 0x0F
    ld b,a
    ld c,6
    call rt_wrvdp
    ld hl,rv_scol
    ld b,32
.k: ld (hl),0xFE
    inc hl
    djnz .k
    ld (rv_sdirty),sp       ; the next fixed-sprite flush writes the new SAT
    ld a,(rv_spr_hi)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld hl,0x3400
    ld bc,512
    ld e,0
    call rt_vfill
    ld a,216                ; the SAT (0x7600, right after the colours): empty
    out (VDP_DATA),a
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ret

;@@ rt_screen78
;@deps rt_s5_vars rt_spr2_vars rt_wrvdp rt_vfill
; ---- screens 6, 7 and 8 (SPEC §6 "Screens 6, 7 and 8"). Screen 6 has screen
; 5's 32 KB pages and tables; 7 and 8 have two 64 KB pages of 256-byte lines
; and the BIOS sprite tables in page 0 at 0xF000 / 0xF800 / 0xFA00
; (measured after CHGMOD on C-BIOS_MSX2 and the NMS 8250: R#5 = 0xF7, R#11
; = 1, R#6 = 0x1E, ATRBAS 0xFA00, PATBAS 0xF000; IMPLEMENTATION).
; rt_screen's screen 7 and 8 part (after CHGMOD): 212 lines (R#9 LN), the
; sprite tables where the BIOS put them (R#14 = 3 for the flushes), the
; sprite colour table cleared (the NMS 8250 BIOS leaves 0x0F there), draw
; page 0.
rt_screen78:
    xor a
    ld (rv_draw_page),a
    ld a,3
    ld (rv_spr_hi),a
    ld (rv_sdirty),sp       ; new tables: the next fixed-sprite flush writes them
    ld hl,0xFA00
    ld (ATRBAS),hl
    ld hl,0xF000
    ld (PATBAS),hl
    ld hl,rv_scol           ; no sprite colour entry written yet
    ld b,32
.k: ld (hl),0xFE
    inc hl
    djnz .k
    di
    ld a,(RG9SAV)
    or 0x80                 ; LN: 212 lines
    ld b,a
    ld c,9
    call rt_wrvdp
    ld a,3
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a        ; R#14 = 3: 0xC000..0xFFFF
    ld hl,0x3800            ; the sprite colour table, 0xF800 (512 bytes) = 0
    ld bc,512
    ld e,0
    call rt_vfill
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    xor a
    ld (rv_mchg),a          ; set up: the flushes write again (rt_screen)
    ei
    ret

;@@ rt_screen_bm
;@deps rt_screen5 rt_screen78
; vdp.screen(A) with a run-time mode, after CHGMOD: the bitmap set-up of
; screens 5 and 6 (rt_screen5) or 7 and 8 (rt_screen78); nothing in 0..4.
rt_screen_bm:
    cp 5
    ret c
    cp 7
    jp c,rt_screen5
    cp 9
    jp c,rt_screen78
    ret

;@@ rt_spr_tables78
;@deps rt_s5_vars rt_spr2_vars rt_wrvdp rt_vfill
; vdp.sprite_tables(A = page) in screens 7 and 8: the BIOS layout moved to
; page p (0, 1): patterns p*0x10000 + 0xF000 (R#6 = p << 5 | 0x1E), colours
; + 0xF800, attributes + 0xFA00 (R#5 = 0xF7, R#11 = p*2 + 1); colour table
; cleared, SAT terminated (216); rv_spr_hi = p*4 + 3. Interrupts off.
rt_spr_tables78:
    and 1
    ld e,a
    add a,a
    add a,a
    or 3
    ld (rv_spr_hi),a
    ld b,0xF7
    ld c,5
    call rt_wrvdp
    ld a,e
    add a,a
    inc a
    ld b,a
    ld c,11
    call rt_wrvdp
    ld a,e
    rrca
    rrca
    rrca
    or 0x1E
    ld b,a
    ld c,6
    call rt_wrvdp
    ld hl,rv_scol
    ld b,32
.k: ld (hl),0xFE
    inc hl
    djnz .k
    ld (rv_sdirty),sp       ; the next fixed-sprite flush writes the new SAT
    ld a,(rv_spr_hi)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld hl,0x3800
    ld bc,512
    ld e,0
    call rt_vfill
    ld a,216                ; the SAT (0xFA00, right after the colours): empty
    out (VDP_DATA),a
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ret

;@@ rt_vcol
; A = a colour -> the command colour register's byte in SCRMOD (SPEC §6
; "Bytes"): c * 17 (screens 5, 7), (c & 3) * 0x55 (6), c (8). Clobbers B.
rt_vcol:
    ld b,a
    ld a,(SCRMOD)
    cp 6
    jr z,.s6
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
.s6:ld a,b
    and 3
    ld b,a
    add a,a
    add a,a
    or b
    ld b,a
    add a,a
    add a,a
    add a,a
    add a,a
    or b
    ret

;@@ rt_vpage14
; vdp.copy(..., page=A) in a program with 32 KB and 64 KB pages (screens
; 5/6 and 7/8): A = R#14 for the offset D (high byte) in page A of SCRMOD's
; page size: A*2 + D bit 6 (5, 6), A*4 + D >> 6 (7, 8). Keeps BC, DE, HL.
rt_vpage14:
    push hl
    ld l,a
    ld a,(SCRMOD)
    cp 7
    ld a,l
    pop hl
    jr nc,.w
    and 3
    add a,a
    bit 6,d
    ret z
    inc a
    ret
.w: and 1
    add a,a
    add a,a
    bit 6,d
    jr z,.h
    inc a
.h: bit 7,d
    ret z
    add a,2
    ret

;@@ rt_vline_aw
;@deps rt_vcmd_vars
; rt_vline_a with 16-bit x (screens 6 and 7: 0..511): x0 at rv_vcmd+4 and
; x1 at +8 (words), y0 at +6 and y1 at +10 (bytes). NX = the long side, NY
; = the short one (words), ARG = MAJ | DIX | DIY. Clobbers A, B, DE, HL.
rt_vline_aw:
    ld b,0                  ; ARG
    ld hl,(rv_vcmd+8)       ; x1
    ld de,(rv_vcmd+4)       ; x0
    or a
    sbc hl,de
    jr nc,.x
    xor a
    sub l
    ld l,a
    sbc a,a
    sub h
    ld h,a
    set 2,b                 ; DIX: to the left
.x: ex de,hl                ; DE = |dx|
    ld a,(rv_vcmd+10)       ; y1
    ld hl,rv_vcmd+6
    sub (hl)                ; - y0
    jr nc,.y
    neg
    set 3,b                 ; DIY: up
.y: ld l,a
    ld h,0                  ; HL = |dy|
    push hl
    or a
    sbc hl,de
    pop hl
    jr c,.xm
    set 0,b                 ; MAJ: the long side is y
    ld (rv_vcmd+8),hl       ; NX = |dy|
    ld (rv_vcmd+10),de      ; NY = |dx|
    jr .go
.xm:ld (rv_vcmd+8),de       ; NX = |dx|
    ld (rv_vcmd+10),hl      ; NY = |dy|
.go:ld a,b
    ld (rv_vcmd+13),a
    ret

;@@ rt_vline_w
;@deps rt_vline_aw rt_vcmd_dx
; rt_vline with 16-bit x (screens 6 and 7)
rt_vline_w:
    call rt_vline_aw
    jp rt_vcmd_dx

;@@ rt_put_vars
;@ram rv_put 8
; vdp.cmd.put: +0 x (word), +2 y, +3 page, +4 w (word), +6 h (word)
rt_put_vars:

;@@ rt_put
;@deps rt_put_vars rt_vout
; vdp.cmd.put (SPEC §6): h rows of w pixels' bytes from HL to (x, y) of the
; page (rv_put), through port 0x98 with the address set per row: no VDP
; command, no wait. Screens 5 and 6: 128-byte lines, 32 KB pages; 7 and 8:
; 256-byte lines, 64 KB pages (SCRMOD). Interrupts off for each row (R#14
; and the address, the bytes: `otir` up to 32 a row, else rt_vout at 18 T,
; the program's R#14 back), on between rows when A != 0. The row loop
; keeps its state in BC', DE' (the BIOS interrupt saves them).
; Clobbers A, BC, DE, HL, BC', DE'.
rt_put:
    ex af,af'
    ld de,(rv_put+6)
    ld a,d
    or e
    ret z                   ; no rows
    ld a,d
    or a
    jr z,.h
    ld e,0                  ; h >= 256: the 256 lines of a page
.h: push hl
    push de                 ; E = rows (0: 256)
    ld hl,(rv_put)          ; x
    ld de,(rv_put+4)        ; w
    ld a,(SCRMOD)
    cp 8
    jr z,.s
    srl h
    rr l
    srl d
    rr e                    ; 2 pixels a byte
    cp 6
    jr nz,.s
    srl h
    rr l
    srl d
    rr e                    ; screen 6: 4 pixels a byte
.s: ld b,a                  ; B = SCRMOD
    ld a,d
    or e
    jp z,.z                 ; no byte in a row
    ld a,e
    exx
    ld d,a                  ; D' = bytes a row (0: 256)
    pop bc
    ld b,c                  ; B' = rows (0: 256)
    ex af,af'
    ld e,a                  ; E' = interrupts on between rows
    exx
    ld a,(rv_put+2)
    ld d,a                  ; D = y
    ld a,b
    cp 7
    ld a,(rv_put+3)         ; the page
    jr nc,.w
    and 3                   ; 5, 6: page * 0x8000 + y * 128 + x
    add a,a
    bit 7,d
    jr z,.p
    inc a
.p: ld c,a                  ; C = A16..A14
    ld a,d
    and 0x7F
    rra                     ; (y & 127) >> 1, CF = y bit 0
    ld d,a
    ld a,0
    rra                     ; y bit 0 -> A7
    or l
    ld e,a                  ; DE = A13..A0
    ld a,0x80               ; the line step
    jr .g
.w: and 1                   ; 7, 8: page * 0x10000 + y * 256 + x
    add a,a
    add a,a
    ld c,a
    ld a,d
    rlca
    rlca
    and 3
    or c
    ld c,a                  ; C = A16..A14
    ld a,d
    and 0x3F
    ld d,a
    ld e,l                  ; DE = A13..A0
    xor a                   ; the line step: 256
.g: exx
    ld c,a                  ; C' = the line step (0x80, 0: 256)
    exx
    pop hl
.row:
    di
    ld a,c
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a        ; R#14
    ld a,e
    out (VDP_CTRL),a
    ld a,d
    or 0x40
    out (VDP_CTRL),a        ; the row's address, write
    push bc
    exx
    ld a,d
    exx
    ld b,a
    ld c,VDP_DATA
    dec a
    cp 32
    jr nc,.v
    otir                    ; up to 32 bytes: 23 T a byte, no set-up
    jr .o
.v: call rt_vout            ; 18 T a byte; HL advanced, keeps DE
.o: pop bc
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a        ; the program's VRAM page
    exx
    ld a,e
    or a
    jr z,.n
    ei
.n: ld a,c
    exx
    or a
    jr z,.d
    add a,e
    ld e,a
    jr nc,.c
.d: inc d                   ; the next 256 bytes (or the +128's carry)
    bit 6,d
    jr z,.c
    res 6,d
    inc c                   ; across a 16 KB boundary
.c: exx
    dec b
    exx
    jr nz,.row
    ret
.z: pop de
    pop hl
    ret

;@@ rt_put_t
;@deps rt_vcmd_ce rt_vcmd_r17 rt_vcmd_vars
; vdp.cmd.put_t (SPEC §6): LMMC with TIMP to the rectangle in rv_vcmd (DX,
; DY, NX, NY), a byte a pixel from HL (colour 0 transparent): the first
; pixel in CLR, the others on R#44 whenever S#2 TR is set, until CE falls
; (CE checked first: TR may stay set after the end). `in a,(c)` puts TR in
; the sign flag and `rrca` keeps it: 76 T a pixel when TR is already set.
; Interrupts off for the whole transfer (a handler waiting for CE would wait
; for ever: the command waits for the CPU); R#15 back to 0. Clobbers A, BC, HL.
rt_put_t:
    di
    call rt_vcmd_ce
    ld a,(hl)
    inc hl
    ld (rv_vcmd+12),a       ; CLR: the first pixel
    xor a
    ld (rv_vcmd+13),a       ; ARG
    ld a,0xB8               ; LMMC | TIMP
    ld (rv_vcmd+14),a
    ld a,36
    call rt_vcmd_r17
    push hl
    ld hl,rv_vcmd+4
    ld bc,11 * 256 + 0x9B
    otir                    ; R#36..R#46: the command starts
    pop hl
    ld a,44 + 0x80
    out (VDP_CTRL),a
    ld a,0x80 + 17
    out (VDP_CTRL),a        ; R#17 = 44, no auto-increment
    ld a,2
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 2
    ld c,VDP_CTRL
.w: in a,(c)                ; S#2, S flag = TR (bit 7)
    rrca                    ; CF = CE (bit 0), S kept
    jr nc,.e                ; CE = 0: the command is over
    jp p,.w                 ; TR = 0: the VDP is not ready for a byte
    ld a,(hl)
    inc hl
    out (0x9B),a            ; the next pixel (TR falls)
    jp .w
.e: xor a
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 0
    ret

;@@ rt_get
;@deps rt_vcmd_ce rt_vcmd_r17 rt_vcmd_vars
; vdp.cmd.get (SPEC §6): LMCM from the rectangle in rv_vcmd (SX, SY, NX,
; NY) into HL, a byte a pixel (S#7 whenever S#2 TR is set), NX * NY of them
; (or until CE falls). Interrupts off throughout; R#15 back to 0. Clobbers
; A, BC, DE, HL.
rt_get:
    di
    call rt_vcmd_ce
    ld a,7
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a
    in a,(VDP_CTRL)         ; S#7 once: TR clear
    xor a
    ld (rv_vcmd+13),a       ; ARG
    ld a,0xA0               ; LMCM
    ld (rv_vcmd+14),a
    ld a,32
    call rt_vcmd_r17
    push hl
    ld hl,rv_vcmd
    ld bc,15 * 256 + 0x9B
    otir                    ; R#32..R#46: the command starts
    pop hl
    ld de,(rv_vcmd+10)      ; NY: rows
.r: push de
    ld de,(rv_vcmd+8)       ; NX: pixels a row
.p: ld a,2
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 2
.w: in a,(VDP_CTRL)
    rlca
    jr c,.t                 ; TR: a pixel is ready
    and 2                   ; CE (bit 0, now bit 1)
    jr nz,.w
    pop de                  ; the command ended early
    jr .e
.t: ld a,7
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 7
    in a,(VDP_CTRL)         ; S#7: the pixel
    ld (hl),a
    inc hl
    dec de
    ld a,d
    or e
    jr nz,.p
    pop de
    dec de
    ld a,d
    or e
    jr nz,.r
.e: xor a
    out (VDP_CTRL),a
    ld a,0x8F
    out (VDP_CTRL),a        ; R#15 = 0
    ret

;@@ rt_img_load2
; Images.load of a 256-byte-line sheet (screens 7 and 8, 64 KB pages; SPEC
; §6): B lines (1..255) of line tokens from HL to the lines DE.. (D = page,
; E = y): as rt_img_load, a line's tokens make 256 bytes; R#14 = page * 4 +
; y >> 6, the address (y & 63) * 256. Interrupts off for one line, on
; between lines. Clobbers A, BC, DE, HL.
rt_img_load2:
.l: push bc
    di
    ld a,d
    and 1
    add a,a
    add a,a
    ld b,a
    ld a,e
    rlca
    rlca
    and 3
    or b
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a        ; R#14 = A16..A14
    xor a
    out (VDP_CTRL),a
    ld a,e
    and 0x3F
    or 0x40
    out (VDP_CTRL),a        ; A13..A0 = (y & 63) * 256, write
    push de
    ld d,0                  ; bytes left in the line (256)
    ld c,VDP_DATA
.t: ld a,(hl)
    inc hl
    cp 0x80
    jr nc,.run
    inc a                   ; n + 1 literal bytes
    ld b,a
    ld e,a
    otir
    jr .chk
.run:
    sub 0x7E                ; (c - 0x80) + 2 times
    ld b,a
    ld e,a
    ld a,(hl)
    inc hl
.f: out (c),a
    djnz .f
.chk:
    ld a,d
    sub e
    ld d,a
    jr nz,.t
    pop de
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ei
    inc de
    pop bc
    djnz .l
    ret
;@endif
;@if MSX2

;@@ rt_img_load
; Images.load: B lines (1..255) of line tokens from HL to the lines DE..
; (DE = page * 256 + y: A16..A7 of the line). Each line is decoded straight
; to the VDP, no RAM buffer (msxdsl-dun): 0x00..0x7F, n + 1 literal bytes
; follow: otir, 23 T a byte; 0x80..0xFF, the next byte (c - 0x80) + 2
; times: out (c),a / djnz, 28 T; a line's tokens make exactly 128 bytes.
; Every write is >= 23 T after the previous one (SPEC §6: 18 T on the
; V9938, 19 T in screen 0). Interrupts off for one line (R#14 = line >> 7,
; the address, the bytes, the program's R#14 back: ~3-3.7 kT), on between
; lines. Clobbers A, BC, DE, HL.
rt_img_load:
.l: push bc
    di
    ld a,e
    rlca
    ld a,d
    rla
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a        ; R#14 = A16..A14
    ld a,e
    rrca
    and 0x80
    out (VDP_CTRL),a
    ld a,e
    and 0x7E
    rrca
    or 0x40
    out (VDP_CTRL),a        ; A13..A0 = (line & 127) * 128, write
    push de
    ld d,128                ; bytes left in the line
    ld c,VDP_DATA
.t: ld a,(hl)
    inc hl
    cp 0x80
    jr nc,.run
    inc a                   ; n + 1 literal bytes
    ld b,a
    ld e,a
    otir
    jr .chk
.run:
    sub 0x7E                ; (c - 0x80) + 2 times
    ld b,a
    ld e,a
    ld a,(hl)
    inc hl
.f: out (c),a
    djnz .f
.chk:
    ld a,d
    sub e
    ld d,a
    jr nz,.t
    pop de
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ei
    inc de
    pop bc
    djnz .l
    ret
;@endif
;@if MSX2

; ---- sprite mode 2 flushes with the sprite tables outside VRAM page 0
; (screen 5: 0x7600 of page 0 is A16..A14 = 1; vdp.sprite_tables(p): 2p+1).
; The flushes address ATRBAS with rt_vram_wr (14 bits); these wrappers put
; R#14 = rv_spr_hi around them and the program's page (RG14SA) back after
; (~70 T). Screen 4 goes to the flushes directly.

;@@ rt_sprites_flush2p
;@deps rt_sprites_flush2 rt_s5_vars rt_spr_page_back
rt_sprites_flush2p:
    ld a,(rv_spr_hi)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    call rt_sprites_flush2
    jp rt_spr_page_back

;@@ rt_dl_out2p
;@deps rt_dl_out2 rt_s5_vars rt_spr_page_back
rt_dl_out2p:
    ld a,(rv_spr_hi)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    call rt_dl_out2
    jp rt_spr_page_back

;@@ rt_dl_empty2
;@deps rt_vram_wr rt_s5_vars rt_spr_page_back
; the display list is empty: the mode 2 terminator at the head of the SAT
rt_dl_empty2:
    ld a,(rv_spr_hi)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld hl,(ATRBAS)
    call rt_vram_wr
    ld a,216
    out (VDP_DATA),a
    jp rt_spr_page_back

;@@ rt_spr_colors_p
;@deps rt_spr_colors rt_s5_vars rt_spr_page_back
rt_spr_colors_p:
    ld b,a
    ld a,(rv_spr_hi)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld a,b
    call rt_spr_colors
    jp rt_spr_page_back

;@@ rt_spr_page_back
; R#14 = the program's VRAM page (RG14SA). Clobbers A.
rt_spr_page_back:
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ret
;@endif
;@if MSX2

;@@ zt_vcmd32
;@deps rt_vcmd_vars rt_vcmd_wi rt_vcmd_r17
; the command block rv_vcmd (R#32..R#46, the compiler's stores) issued
; once no command runs (HMMM, LMMM): 15 bytes on port 0x9B
zt_vcmd32:
    call rt_vcmd_wi
    ld a,32
    call rt_vcmd_r17
    ld hl,rv_vcmd
    ld bc,0x0F9B
    otir
    ei
    ret

;@@ zt_vcmd36
;@deps rt_vcmd_vars rt_vcmd_wi rt_vcmd_r17
; R#36..R#46 from rv_vcmd + 4 (HMMV: no source)
zt_vcmd36:
    call rt_vcmd_wi
    ld a,36
    call rt_vcmd_r17
    ld hl,rv_vcmd + 4
    ld bc,0x0B9B
    otir
    ei
    ret

;@@ zt_vcmd_wait
;@deps rt_vcmd_wi
; vdp.cmd.wait(): until no command runs
zt_vcmd_wait:
    call rt_vcmd_wi
    ei
    ret

;@@ zt_vcmd_busy
;@deps rt_vcmd_busy
; vdp.cmd.busy(): A = 1 while a command runs
zt_vcmd_busy:
    di
    call rt_vcmd_busy
    ei
    ret

;@@ zt_display_page
;@deps rt_wrvdp
; vdp.display_page(A): screen 5's R#2 = page << 5 | 0x1F
zt_display_page:
    and 3
    rrca
    rrca
    rrca
    or 0x1F
    ld b,a
    ld c,2
    di
    call rt_wrvdp
    ei
    ret

;@@ zt_img_load
;@deps rt_img_load
; image.load: B lines of line tokens from HL to the lines DE.. (DE = page
; * 256 + y)
zt_img_load:
    jp rt_img_load
;@endif
;@if MSX2

;@@ zt_canvas_vblank
;@deps rt_vcmd_busy rt_wrvdp
; Canvas (LIBRARY L9), the frame interrupt's half: a page posted by
; present() is shown (R#2) and swapped with the front one when no VDP
; command runs; a command still running drops the flip (the next frame
; draws on the same page again). The compiler's g_zc_front, _back, _posted.
zt_canvas_vblank:
    ld a,(g_zc_posted)
    or a
    ret z
    xor a
    ld (g_zc_posted),a
    call rt_vcmd_busy
    or a
    ret nz
    ld a,(g_zc_back)
    ld b,a
    ld a,(g_zc_front)
    ld (g_zc_back),a
    ld a,b
    ld (g_zc_front),a
    and 3
    rrca
    rrca
    rrca
    or 0x1F
    ld b,a
    ld c,2
    jp rt_wrvdp
;@endif
;@if MSX2

;@@ rt_img_load_di
; rt_img_load with the interrupts off throughout (a MegaROM bank in page 2,
; where the interrupt handler may be): the caller turns them off. Images.load: B lines (1..255) of line tokens from HL to the lines DE..
; (DE = page * 256 + y: A16..A7 of the line). Each line is decoded straight
; to the VDP, no RAM buffer (msxdsl-dun): 0x00..0x7F, n + 1 literal bytes
; follow: otir, 23 T a byte; 0x80..0xFF, the next byte (c - 0x80) + 2
; times: out (c),a / djnz, 28 T; a line's tokens make exactly 128 bytes.
; Every write is >= 23 T after the previous one (SPEC §6: 18 T on the
; V9938, 19 T in screen 0). Interrupts off for one line (R#14 = line >> 7,
; the address, the bytes, the program's R#14 back: ~3-3.7 kT), on between
; lines. Clobbers A, BC, DE, HL.
rt_img_load_di:
.l: push bc
    ld a,e
    rlca
    ld a,d
    rla
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a        ; R#14 = A16..A14
    ld a,e
    rrca
    and 0x80
    out (VDP_CTRL),a
    ld a,e
    and 0x7E
    rrca
    or 0x40
    out (VDP_CTRL),a        ; A13..A0 = (line & 127) * 128, write
    push de
    ld d,128                ; bytes left in the line
    ld c,VDP_DATA
.t: ld a,(hl)
    inc hl
    cp 0x80
    jr nc,.run
    inc a                   ; n + 1 literal bytes
    ld b,a
    ld e,a
    otir
    jr .chk
.run:
    sub 0x7E                ; (c - 0x80) + 2 times
    ld b,a
    ld e,a
    ld a,(hl)
    inc hl
.f: out (c),a
    djnz .f
.chk:
    ld a,d
    sub e
    ld d,a
    jr nz,.t
    pop de
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    inc de
    pop bc
    djnz .l
    ret
;@@ zt_img_load_b
;@deps rt_img_load_di zt_bank_vars
; image.load from a MegaROM bank: A = the bank (page 2; SCC: 8 KB 2A, 2A + 1), the
; interrupts off while it is in, then the caller's bank back (rv_bank: a
; banked proc's own). The compiler puts it, and rt_img_load_di, in page 1.
zt_img_load_b:
    di
;@if SCC
    add a,a
    ld (0x9000),a
    inc a
    ld (0xB000),a
;@else
    ld (0x77FF),a
;@endif
    call rt_img_load_di
    ld a,(rv_bank)
;@if SCC
    add a,a
    ld (0x9000),a
    inc a
    ld (0xB000),a
;@else
    ld (0x77FF),a
;@endif
    ei
    ret
;@endif

;@@ zt_line_irq
;@deps rt_wrvdp
;@if MSX2
; vdp.line_irq(on/off): A = 0x10 or 0: IE1 (R#0 bit 4)
zt_line_irq:
    ld b,a
    ld a,(RG0SAV)
    and 0xEF
    or b
    ld b,a
    ld c,0
    jp rt_wrvdp
;@endif

;@@ zt_spr_load_b
;@deps zt_spr_load zt_bank_vars
; sprites.load(G) from a MegaROM bank: A = the bank (page 2), HL, BC as
; zt_spr_load; the caller's bank back (rv_bank). The compiler puts it, the
; loader and rt_vcopy in page 1.
zt_spr_load_b:
    di
;@if SCC
    add a,a
    ld (0x9000),a
    inc a
    ld (0xB000),a
;@else
    ld (0x77FF),a
;@endif
    call zt_spr_load
    di
    ld a,(rv_bank)
;@if SCC
    add a,a
    ld (0x9000),a
    inc a
    ld (0xB000),a
;@else
    ld (0x77FF),a
;@endif
    ei
    ret

;@@ zt_spr_load
;@deps rt_vcopy
;@if MSX2
;@deps rt_spr2_vars
;@endif
; sprites.load(G): HL = a group's patterns, BC = their bytes, from pattern
; 0 of the sprite pattern table (PATBAS; in screens 5..8 its 16 KB page,
; rv_spr_hi, in R#14 around the copy)
zt_spr_load:
    di
;@if MSX2
    ld a,(SCRMOD)
    cp 5
    jr c,.lo
    ld a,(rv_spr_hi)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ld de,(PATBAS)
    ld a,d
    and 0x3F
    ld d,a
    call rt_vcopy
    ld a,(RG14SA)
    out (VDP_CTRL),a
    ld a,0x8E
    out (VDP_CTRL),a
    ei
    ret
.lo:
;@endif
    ld de,(PATBAS)
    call rt_vcopy
    ei
    ret
