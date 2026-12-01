; V9938 palette (MSX2, SPEC §6): R#16 = first entry, then two bytes per
; entry on port 0x9A (R<<4|B, then G); R#16 auto-increments. The palette
; port has no access-slot limit (it is not VRAM), but a change in the middle
; of the active display shows from that line on: call these in VBLANK (right
; after sys.wait_vblank) or with the display off. Main-world callers wrap
; them in DI/EI (the R#16 write shares the control latch with the BIOS
; interrupt's status read).

;@@ rt_palette
; the 16 entries from HL (32 bytes, V9938 order). HL += 32. Clobbers A, BC.
; 790 T (otir: 21 T + 2 M1 waits per byte).
rt_palette:
    xor a
    out (VDP_CTRL),a
    ld a,0x90               ; R#16 = 0
    out (VDP_CTRL),a
    ld bc,0x209A            ; B = 32 bytes, C = port 0x9A
    otir
    ret

;@@ rt_pal_color
; entry C = E (R<<4|B), A (G). Clobbers A.
rt_pal_color:
    push af
    ld a,c
    out (VDP_CTRL),a
    ld a,0x90               ; R#16 = C
    out (VDP_CTRL),a
    ld a,e
    out (0x9A),a
    pop af
    out (0x9A),a
    ret

;@@ rt_pal_step
;@deps rt_palette
;@ram rv_pal_cur 2
;@ram rv_pal_ptr 2
;@ram rv_pal_left 1
; palette.step(fade): HL = the fade's palettes, B = how many. A fade other
; than the one playing (rv_pal_cur) starts from its first palette; then the
; next palette is written and A = 1, or A = 0 (nothing written) once all
; were. vdp.palette_restart() clears rv_pal_cur.
rt_pal_step:
    ld de,(rv_pal_cur)
    ld a,l
    cp e
    jr nz,.new
    ld a,h
    cp d
    jr z,.go
.new:
    ld (rv_pal_cur),hl
    ld (rv_pal_ptr),hl
    ld a,b
    ld (rv_pal_left),a
.go:
    ld a,(rv_pal_left)
    or a
    ret z                   ; done: A = 0
    dec a
    ld (rv_pal_left),a
    ld hl,(rv_pal_ptr)
    call rt_palette
    ld (rv_pal_ptr),hl
    ld a,1
    ret

;@@ zt_palette
;@deps rt_palette
; palette P: HL = its 32 bytes (the V9938's order), written now (best
; right after the frame's interrupt)
zt_palette:
    di
    call rt_palette
    ei
    ret

;@@ zt_fade
;@deps rt_palette
; fade A, B, n: HL = n + 1 palettes of 32 bytes, B = n + 1: one written a
; frame, after the frame's interrupt (the game waits: the music plays on)
zt_fade:
.l: push bc
    ld a,(sys_frame)
.w: halt
    ld de,sys_frame
    ex de,hl
    cp (hl)
    ex de,hl
    jr z,.w
    di
    call rt_palette
    ei
    pop bc
    djnz .l
    ret
