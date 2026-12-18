; tzxcore.asm: the tape's reading in Zeta's turbo loader (tzxload.asm;
; zt.ml assembles it apart, at TL_R, and puts its bytes in the loader,
; which copies them there first): at the top of memory that is never
; contended (0xBF00 on the 128K, the program's own bank 2; 0xFF00 on the
; 48K), the stack beside it. Its counts are times: in 0x4000-0x7FFF the
; ULA, drawing the screen, would slow the loop (a real machine's, Fuse's:
; the pilot never recognised there; mynos-4zav.57). Its constants zt's
; (TL_D, TL_DB0, TL_DTHR, TL_PB0, TL_PTHR, TL_PN, TL_SB0, TL_STHR).

; a block: its pilot, its sync, the flag, DE bytes to IX, the XOR; carry
; set if all went well. Between the bytes, Ariadne's thread (drawn
; beforehand, ink black on black: tzxload.asm's tl_maze): BC' added to
; IY, each carry a square lit (the attribute at HL', the next word): its
; squares spread over the bytes (the owner's: no stop for them; 35 or
; 70 T-states, inside the next bit's first half: its count a count or
; two less, a 0's 10 still a 0, a 1's 26 still a 1)
tl_block:
    if TL_DEBUG
    push hl                             ; (the tallies cleared: this chunk's only)
    push de
    push bc
    ld hl,0x7200
    ld de,0x7201
    ld bc,255
    ld (hl),0
    ldir
    pop bc
    pop de
    pop hl
    endif
    ; (two reads at once, B as the pilot's loop has it: after a pause (a
    ; chunk's end, the thread drawn, the labyrinth) Fuse, which stops its
    ; tape when two reads running look like no loader's (far apart, B
    ; not counting), sees only one: its tape plays on; stopped, it
    ; started again soon, but its "microphone off" a frame later fell in
    ; the next chunk: a chunk missed)
    ld b,TL_PB0
    ld a,0x7F
    in a,(0xFE)
    ld a,0x7F
    in a,(0xFE)
    rra
    and 0x20
    ld c,a                              ; the level now (bit 5), the border black
tl_pilot:
    ld h,TL_PN
tl_p1:
    ld b,TL_PB0
    call tl_edge2
    jr nc,tl_pilot
    ld a,TL_PTHR
    cp b
    jr nc,tl_pilot                      ; a pair too short: not the pilot
    inc h
    jr nz,tl_p1
tl_sync:
    ld b,TL_SB0
    call tl_edge1
    jr nc,tl_pilot
    ld a,TL_STHR
    cp b
    jr c,tl_sync                        ; a long half: the pilot still
    ld b,TL_SB0
    call tl_edge1                       ; the sync's second half
    jr nc,tl_pilot
    call tl_byte                        ; the flag
    ret nc
    ld a,l
    cp 0xFF
    jr nz,tl_bad
    ld h,l
tl_bytes:
    call tl_byte
    ret nc
    ld (ix+0),l
    ld a,h
    xor l
    ld h,a
    inc ix
    exx
    add iy,bc
    jr nc,tl_lit
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld a,0x42                           ; (the thread's red, bright)
    ld (de),a
tl_lit:
    exx
    dec de
    ld a,d
    or e
    jr nz,tl_bytes
    call tl_byte                        ; the XOR
    ret nc
    ld a,h
    xor l
    jr nz,tl_bad
    scf
    ret
tl_bad:
    and a
    ret

; a byte into L, its bits each two edges: a long pair a 1
tl_byte:
    ld l,1
tl_by:
    ld b,TL_DB0
    call tl_edge2
    ret nc
    if TL_DEBUG
    ; (a debugging build: the chunk's odd counts, 11-20 or 31 and over,
    ; each with its bit's number, at 0x7200: n at 0x72FF, the bit's
    ; number at 0x72FD, 3 bytes an entry)
    push hl
    push de
    ld hl,(0x72FD)
    inc hl
    ld (0x72FD),hl
    ld a,b
    sub TL_DB0 + 11
    cp 10
    jr c,tl_dbg0
    ld a,b
    sub TL_DB0 + 27
    jr c,tl_dbg1
    ld a,b
    cp 0xFE                             ; (Fuse's acceleration's long: not odd)
    jr z,tl_dbg1
tl_dbg0:
    ld a,(0x72FF)
    cp 80
    jr nc,tl_dbg1
    inc a
    ld (0x72FF),a
    dec a
    ld e,a
    add a,a
    add a,e
    ld e,a
    ld d,0x72
    ld a,h
    ld (de),a
    inc e
    ld a,l
    ld (de),a
    inc e
    ld a,b
    ld (de),a
tl_dbg1:
    pop de
    pop hl
    endif
    ld a,TL_DTHR
    cp b
    rl l
    jr nc,tl_by
    ret                                 ; (the carry: the 1 put in first, out)

; two edges, or one: B counted up while the level holds, from where it
; is (0: too long, no carry); C's bit 5 the level, its bit 1 the border's
tl_edge2:
    call tl_edge1
    ret nc
tl_edge1:
    ld a,TL_D
tl_e_d:
    dec a
    jr nz,tl_e_d
    and a
tl_e_s:
    inc b
    ret z
    ld a,0x7F
    in a,(0xFE)
    rra
    xor c
    and 0x20
    jr z,tl_e_s
    ld a,c
    xor 0x22                            ; the level the other, the border red or black
    ld c,a
    and 7
    out (0xFE),a
    scf
    ret

