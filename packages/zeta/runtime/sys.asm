;@@ rt_rand
;@ram rv_seed 2 0xACE1
; xorshift16 (7,9,8); returns A = new high byte, HL = state
rt_rand:
    ld hl,(rv_seed)
    ld a,h
    rra
    ld a,l
    rra
    xor h
    ld h,a
    ld a,l
    rra
    ld a,h
    rra
    xor l
    ld l,a
    xor h
    ld h,a
    ld (rv_seed),hl
    ret

;@@ rt_joy
;@deps rt_joy_port
; A = port (0 = keyboard cursors, space and M merged with joystick 1, 1/2 =
; joystick); returns A = UP 1, DOWN 2, LEFT 4, RIGHT 8, A 16, B 32 (active
; high)
rt_joy:
    or a
    jr z,.kb
    dec a
    jp rt_joy_port
.kb:
    in a,(PPI_ROW)
    and 0xF0
    or 8
    out (PPI_ROW),a
    in a,(PPI_KBD)
    cpl
    ld b,a
    and 0x01
    rlca
    rlca
    rlca
    rlca
    ld c,a              ; space -> A button (bit 4)
    ld a,b
    rlca
    rlca
    rlca
    rlca
    and 0x0F            ; bits: 0 LEFT 1 UP 2 DOWN 3 RIGHT
    ld hl,.map
    add a,l
    ld l,a
    jr nc,.n
    inc h
.n: ld a,(hl)
    or c
    ld c,a
    in a,(PPI_ROW)          ; M (row 4, bit 2) -> B button (bit 5), msxdsl's joy(0)
    and 0xF0
    or 4
    out (PPI_ROW),a
    in a,(PPI_KBD)
    cpl
    and 0x04
    rlca
    rlca
    rlca
    or c
    ld c,a
    xor a
    call rt_joy_port
    or c
    ret
.map:
    db 0,4,1,5,2,6,3,7,8,12,9,13,10,14,11,15

;@@ rt_joy_port
; A = 0 (port 1) or 1 (port 2): A = joystick bits active high
rt_joy_port:
    ld b,a
    ld a,15
    out (PSG_ADDR),a
    in a,(PSG_RD)
    and 0xBF
    inc b
    dec b
    jr z,.p1
    or 0x4C
    jr .w
.p1:or 0x03
.w: out (PSG_WR),a
    ld a,14
    out (PSG_ADDR),a
    in a,(PSG_RD)
    cpl
    and 0x3F
    ret

;@@ rt_stick
;@deps rt_joy
; A = port -> A = 0..8 like BASIC STICK
rt_stick:
    call rt_joy
    and 0x0F
    ld hl,.map
    add a,l
    ld l,a
    jr nc,.n
    inc h
.n: ld a,(hl)
    ret
.map:   ; index: UP 1 DOWN 2 LEFT 4 RIGHT 8
    db 0,1,5,0,7,8,6,7,3,2,4,3,0,1,5,0

;@@ rt_trig
;@deps rt_joy_port
; A = 0 space, 1/3 port-1 A/B, 2/4 port-2 A/B. Returns A = 1 pressed, 0 not
rt_trig:
    or a
    jr nz,.j
    in a,(PPI_ROW)
    and 0xF0
    or 8
    out (PPI_ROW),a
    in a,(PPI_KBD)
    cpl
    and 1
    ret
.j: dec a
    ld c,0x10
    cp 2
    jr c,.p
    ld c,0x20
    sub 2
.p: call rt_joy_port
    and c
    ret z
    ld a,1
    ret

;@@ rt_psg_write
; PSG register A = E (keeps the I/O direction bits of R7)
rt_psg_write:
    cp 7
    jr nz,.w
    ld d,a
    ld a,e
    and 0x3F
    or 0x80
    ld e,a
    ld a,d
.w: out (PSG_ADDR),a
    ld a,e
    out (PSG_WR),a
    ret

;@@ rt_psg_mixer
; PSG R7 (mixer) = A bits 0..5, keeping bits 6..7 (I/O port directions)
rt_psg_mixer:
    and 0x3F
    ld e,a
    ld a,7
    out (PSG_ADDR),a
    in a,(PSG_RD)
    and 0xC0
    or e
    out (PSG_WR),a
    ret

;@@ rt_sprites_flush
;@deps rt_vram_wr
;@ram rv_sat 128
; copy the 128-byte shadow sprite attribute table to VRAM. `outi / jp nz`
; is 29 T per byte (~3.8 kT in all, was 3 kT), the TMS9918 limit with the display on,
; so a flush is correct at any point of the frame: the frame interrupt (and
; with it a flush in the handler) is late whenever the main world kept
; interrupts disabled across the start of VBLANK (a long `vdp.copy`/`fill`/
; `screen`); `otir` (23 T) there lost bytes (msxdsl-rmv). Called in VBLANK
; (the handler, or first thing after sys.wait_vblank) it also does not tear.
rt_sprites_flush:
;@if MSX2
;@deps rt_sprites_flush2 rt_sprites_flush2p rt_spr2_vars
    ld a,(rv_mchg)
    or a
    ret nz                      ; vdp.screen is changing the mode: nothing (25 T)
    ld a,(SCRMOD)
    cp 4
    jp z,rt_sprites_flush2      ; screen 4: sprite mode 2
    jp nc,rt_sprites_flush2p    ; screens 5..8: the same, R#14 = rv_spr_hi around it
;@endif
    ld hl,(ATRBAS)
    call rt_vram_wr
    ld hl,rv_sat
    ld bc,0x8000 + VDP_DATA
;@if MSX2
;@deps rt_vout
    jp rt_vout                  ; V9938: 18 T a byte (SPEC §6)
;@else
.l: outi
    jp nz,.l
    ret
;@endif

;@@ rt_sprites_size
;@deps rt_wrvdp
; A = R1 bits (bit1 = 16x16, bit0 = magnified)
rt_sprites_size:
    ld b,a
    ld a,(RG1SAV)
    and 0xFC
    or b
    ld b,a
    ld c,1
    jp rt_wrvdp

;@@ rt_dbg_str
; print zero-terminated string HL on the debugdevice (ASCII mode, no newline)
rt_dbg_str:
    ld a,0x63
    out (DBG_MODE),a
.l: ld a,(hl)
    or a
    ret z
    out (DBG_DATA),a
    inc hl
    jr .l

;@@ rt_dbg_num
;@keeps bc de
;@deps rt_utoa
;@ram rv_numbuf 5
; print HL (unsigned decimal) on the debugdevice, then newline. Keeps BC, DE
; (so adding a debug.log does not change the register allocation of a loop).
rt_dbg_num:
    push bc
    push de
    call rt_utoa
    ld a,0x63
    out (DBG_MODE),a
    ld hl,rv_numbuf
    ld b,4
.z: ld a,(hl)
    cp '0'
    jr nz,.p
    inc hl
    djnz .z
.p: inc b
.o: ld a,(hl)
    out (DBG_DATA),a
    inc hl
    djnz .o
    ld a,10
    out (DBG_DATA),a
    pop de
    pop bc
    ret

;@@ rt_dbg_inum
;@deps rt_dbg_num
; print HL (signed decimal) on the debugdevice, then newline
rt_dbg_inum:
    bit 7,h
    jp z,rt_dbg_num
    ld a,0x63
    out (DBG_MODE),a
    ld a,'-'
    out (DBG_DATA),a
    xor a
    sub l
    ld l,a
    sbc a,a
    sub h
    ld h,a
    jp rt_dbg_num

;@@ rt_dbg_nl
; newline on the debugdevice
rt_dbg_nl:
    ld a,0x63
    out (DBG_MODE),a
    ld a,10
    out (DBG_DATA),a
    ret

;@@ rt_input_state
;@ram rv_keys 9
;@ram rv_keys_old 9
;@ram rv_joy 1
;@ram rv_joy_old 1
;@ram rv_joy1 1
;@ram rv_hold 12
; state written by rt_input_poll: keyboard rows 0..8 (1 = pressed), the
; previous poll's rows, joy(0) (cursors + SPACE + M merged with joystick 1),
; its previous value, and joystick 1 alone.
; rv_hold: the hold-off mask (input.hold_off, every scene entry): byte 0 is
; nonzero while any bit is held off, bytes 1..9 keyboard rows 0..8, 10 joy(0),
; 11 joy(1). A held-off bit reads released (it is cleared from the stored
; state at poll time) until the physical key/button is released.

;@@ rt_input_poll
;@di-out (MSX2: ei between rows only when called with interrupts on)
;@deps rt_input_state rt_joy_port rt_input_merge
;@keeps bc de
; input.poll(): keyboard matrix rows 0..8 and joystick 1, no BIOS (~1200 T;
; ~750 T more while a hold-off is pending, see rv_hold).
; joy(0) bits: UP 1 DOWN 2 LEFT 4 RIGHT 8 A 16 (SPACE / trigger A) B 32 (M / trigger B)
rt_input_poll:
    push bc
    push de
;@if MSX2
    ld a,i                  ; P/V = IFF2: were interrupts enabled? (D = 1)
    ld d,0
    jp po,.i0
    inc d
.i0:
;@endif
    ld hl,rv_keys
    ld de,rv_keys_old
    ld bc,9
    ldir
    ld a,(rv_joy)
    ld (rv_joy_old),a
    in a,(PPI_ROW)
    and 0xF0
    ld c,a
    ld hl,rv_keys
    ld b,9
.r: ld a,c
;@if MSX2
    di                      ; MSX2: interrupts off per row only (a line interrupt
;@endif
    out (PPI_ROW),a         ; is not held back by the whole scan, SPEC §6)
    in a,(PPI_KBD)
;@if MSX2
    inc d
    dec d
    jr z,.r1                ; called with interrupts off: leave them off
    ei
.r1:
;@endif
    cpl
    ld (hl),a
    inc hl
    inc c
    djnz .r
    xor a
;@if MSX2
    di
;@endif
    call rt_joy_port
;@if MSX2
    inc d
    dec d
    jr z,.j1
    ei
.j1:
;@endif
    call rt_input_merge
    pop de
    pop bc
    ret

;@@ rt_input_merge
;@deps rt_input_state rt_input_unhold
; the end of a poll: A = joystick 1 -> rv_joy1, rv_joy (merged with the
; cursors, SPACE and M of rv_keys), then the hold-off masks. Clobbers A, BC,
; DE, HL.
rt_input_merge:
    ld (rv_joy1),a
    ld c,a
    ld a,(rv_keys+8)
    ld b,a
    ld a,c
    bit 5,b
    jr z,.m1
    or 1
.m1: bit 6,b
    jr z,.m2
    or 2
.m2: bit 4,b
    jr z,.m3
    or 4
.m3: bit 7,b
    jr z,.m4
    or 8
.m4: bit 0,b
    jr z,.m5
    or 16
.m5: ld c,a
    ld a,(rv_keys+4)
    and 4
    ld a,c
    jr z,.m6
    or 32
.m6: ld (rv_joy),a
    ld a,(rv_hold)          ; hold-off: 24 T when none is pending
    or a
    ret z
; a hold-off is pending (~750 T): mask &= down (a released bit leaves the
; mask), state &= ~mask (a held-off bit reads released)
.hold:
    ld hl,rv_keys
    ld de,rv_hold+1
    ld bc,0x0900            ; B = 9 rows, C = OR of the masks left
.h: ld a,(de)
    or a
    jr z,.hn
    call rt_input_unhold
.hn: inc hl
    inc de
    djnz .h
    ld hl,rv_joy
    call rt_input_unhold
    inc de
    ld hl,rv_joy1
    call rt_input_unhold
    ld a,c
    ld (rv_hold),a
    ret

;@@ rt_input_latch
;@deps rt_joy_port
;@ram rv_keys_raw 10
; msxdsl-9q6: the scene loop's input, read in the frame interrupt (H.TIMI,
; first thing: before the user handler, the players and the BIOS's own
; scan), so a key pressed at a frame reaches the same update on every
; machine (in the scene loop the read came after the sprite flush, or
; after the BIOS keyboard scan every third frame: ~7 kT, past openMSX's
; frame event at ~6.3 kT on C-BIOS at 60 Hz). Keyboard rows 0..8 (1 =
; pressed) and joystick 1 into rv_keys_raw; rt_input_take hands them to
; the scene loop. Interrupts off (the handler); PPI_ROW put back. ~800 T.
rt_input_latch:
    in a,(PPI_ROW)
    ld e,a
    and 0xF0
    ld c,a
    ld hl,rv_keys_raw
    ld b,9
.r: ld a,c
    out (PPI_ROW),a
    in a,(PPI_KBD)
    cpl
    ld (hl),a
    inc hl
    inc c
    djnz .r
    ld a,e
    out (PPI_ROW),a
    push hl
    xor a
    call rt_joy_port
    pop hl
    ld (hl),a               ; rv_keys_raw + 9: joystick 1
    ret

;@@ rt_input_take
;@di-out (ei only when called with interrupts on)
;@deps rt_input_state rt_input_latch rt_input_merge
;@keeps bc de
; the scene loop's poll (msxdsl-9q6): the state of input.poll() from the
; rows and joystick latched by the frame interrupt (rt_input_latch): the
; previous state saved, the latched bytes copied with interrupts off, the
; merge and hold-off of input.poll. ~600 T.
rt_input_take:
    push bc
    push de
    ld hl,rv_keys
    ld de,rv_keys_old
    ld bc,9
    ldir
    ld a,(rv_joy)
    ld (rv_joy_old),a
    ld a,i                  ; P/V = IFF2: were interrupts enabled?
    push af
    di
    ld hl,rv_keys_raw
    ld de,rv_keys
    ld bc,9
    ldir
    ld c,(hl)               ; joystick 1
    pop af
    jp po,.n
    ei
.n: ld a,c
    call rt_input_merge
    pop de
    pop bc
    ret

;@@ rt_input_unhold
; one byte of the polled state: HL = state, DE = its hold-off mask, C |= the
; mask left. mask &= down (a released bit leaves it), state &= ~mask
rt_input_unhold:
    ld a,(de)
    and (hl)
    ld (de),a
    or c
    ld c,a
    ld a,(de)
    cpl
    and (hl)
    ld (hl),a
    ret

;@@ rt_input_hold
;@deps rt_input_state
; input.hold_off(): the keys/buttons down now (in the polled state) among
; those asked read released until they are physically released. A = bits of
; joy(0) and joy(1), C = keyboard rows 0..7, D = more of row 4 (M), E = row 8.
; Each captured bit joins the mask and leaves the state and the previous
; state (no pressed()/released() edge either). ~650 T, +~160 T per byte
; with a key down.
rt_input_hold:
    push af
    push de
    ld hl,rv_keys
    ld de,rv_hold+1
    ld b,8
.r: ld a,(hl)
    and c
    call nz,.ak
    inc hl
    inc de
    djnz .r
    pop bc                  ; B = more of row 4, C = row 8
    ld a,(hl)
    and c
    call nz,.ak
    ld hl,rv_keys+4
    ld de,rv_hold+5
    ld a,(hl)
    and b
    call nz,.ak
    pop bc                  ; B = joy bits
    ld hl,rv_joy
    ld de,rv_hold+10
    ld a,(hl)
    and b
    call nz,.aj
    inc de
    ld hl,rv_joy1           ; (no previous state)
    ld a,(hl)
    and b
    jr z,.e
    ld c,a
    ex de,hl
    or (hl)
    ld (hl),a
    ex de,hl
    ld a,(hl)
    xor c
    ld (hl),a
.e: ld a,1
    ld (rv_hold),a
    ret
; A = captured bits (down, asked), HL = state, DE = its mask: previous state
; &= ~A, mask |= A, state &= ~A
.ak: push bc
    ld bc,rv_keys_old-rv_keys
    jr .a
.aj: push bc
    ld bc,rv_joy_old-rv_joy
.a: push hl
    add hl,bc
    ld b,a
    cpl
    and (hl)
    ld (hl),a
    pop hl
    ld a,(de)
    or b
    ld (de),a
    ld a,(hl)
    xor b
    ld (hl),a
    pop bc
    ret
