;@@ rt_dl_vars
;@ram rv_dl 128
;@ram rv_dlb 128
;@ram rv_dl_ptr 2
;@ram rv_dl_base 2
;@ram rv_dl_end 1
;@ram rv_dl_front 2
;@ram rv_dl_len 1
;@ram rv_dl_rot 1
; Sprite display list (msxdsl.game.Actor), double-buffered (SPEC §7):
; draw() appends 4-byte SAT entries (y-1, x, pattern, colour) to the back
; list at rv_dl_ptr (it ends where the low byte of the pointer is rv_dl_end);
; rt_dl_swap publishes it as the front list, which the flush reads, so a
; flush from the interrupt handler never sees a half-built list.
rt_dl_vars:

;@@ rt_dl_reset
;@deps rt_dl_vars
; empty both lists (back = rv_dl, front = rv_dlb)
rt_dl_reset:
    ld hl,rv_dl
    ld (rv_dl_ptr),hl
    ld (rv_dl_base),hl
    ld a,l
    add a,128
    ld (rv_dl_end),a
    ld hl,rv_dlb
    ld (rv_dl_front),hl
    xor a
    ld (rv_dl_len),a
    ret

;@@ rt_dl_swap
;@deps rt_dl_vars
; the back list becomes the front one (what the flush shows), the other
; buffer the new, empty, back list (~150 T)
rt_dl_swap:
    ld hl,(rv_dl_ptr)
    ld de,(rv_dl_base)
    or a
    sbc hl,de
    ld a,l
    ld (rv_dl_len),a
    ld (rv_dl_front),de
    ld hl,0xFFFF & (rv_dl + rv_dlb)
    or a
    sbc hl,de
    ld (rv_dl_base),hl
    ld (rv_dl_ptr),hl
    ld a,l
    add a,128
    ld (rv_dl_end),a
    ret

;@@ rt_dl_mux
;@deps rt_dl_out
; Multiplexed flush of the front list (best in VBLANK, safe anywhere): the SAT gets the list
; starting one entry further each frame (wrapping), so with more than 4
; sprites on a line a different one is dropped every frame: flicker instead
; of a vanished sprite.
rt_dl_mux:
    ld a,(rv_dl_len)
    ld c,a
    or a
    jr z,rt_dl_empty
    ld a,(rv_dl_rot)
    add a,4
    cp c
    jr c,.ok
    xor a
.ok:
    ld (rv_dl_rot),a
    ld b,a
    jr rt_dl_out

;@@ rt_dl_flush
;@deps rt_dl_out
; Flush the front list in display-list order (best in VBLANK, safe anywhere)
rt_dl_flush:
    ld a,(rv_dl_len)
    ld c,a
    or a
    jr z,rt_dl_empty
    ld b,0
    jr rt_dl_out

;@@ rt_dl_out
;@deps rt_vram_wr rt_dl_vars
; C = bytes in the front list (4..128), B = start offset (multiple of 4, < C):
; SAT <- list[B..C) + list[0..B) + terminator 208 (unless 32 sprites).
; 29 T per byte (`outi / jp nz`, safe with the display on, see
; rt_sprites_flush) + ~200 T.
rt_dl_out:
;@if MSX2
;@deps rt_dl_out2 rt_dl_out2p rt_spr2_vars
    ld a,(rv_mchg)
    or a
    ret nz                      ; vdp.screen is changing the mode: nothing (25 T)
    ld a,(SCRMOD)
    cp 4
    jp z,rt_dl_out2             ; screen 4: sprite mode 2
    jp nc,rt_dl_out2p           ; screens 5..8: the same, R#14 = rv_spr_hi around it
;@endif
    ld hl,(ATRBAS)
    call rt_vram_wr
    ld e,c              ; E = total
    ld a,c
    sub b               ; bytes from the start offset to the end (> 0)
    ld hl,(rv_dl_front)
    ld c,b
    ld b,0
    add hl,bc           ; list + start
    ld d,c              ; D = start offset
    ld b,a
    ld c,VDP_DATA
;@if MSX2
;@deps rt_vout
    call rt_vout                ; V9938: 18 T a byte (SPEC §6)
;@else
.a: outi
    jp nz,.a
;@endif
    ld a,d
    or a
    jr z,.term
    ld b,a
    ld hl,(rv_dl_front)
;@if MSX2
    call rt_vout
;@else
.b: outi
    jp nz,.b
;@endif
.term:
    ld a,e
    cp 128
    ret z
    ld a,208
    out (VDP_DATA),a
    ret
rt_dl_empty:
;@if MSX2
;@deps rt_dl_empty2 rt_spr2_vars
    ld a,(rv_mchg)
    or a
    ret nz                      ; vdp.screen is changing the mode: nothing
    ld a,(SCRMOD)
    cp 4
    jp nc,rt_dl_empty2          ; screens 4..8: the terminator 216 (R#14 = rv_spr_hi)
;@endif
    ld hl,(ATRBAS)
    call rt_vram_wr
    ld a,208
    out (VDP_DATA),a
    ret

;@@ rt_dl_rotk
;@deps rt_dl_out rt_dl_vars rt_vram_wr
; sprites.flush(multiplex=True, keep=n) (msxdsl-4oy): A = 4 * n bytes at the
; start of the front list (the first n draws of the frame: the player) that
; always come first in the SAT; the rest rotates one entry a frame as in
; rt_dl_mux. Sprite mode 2 (MSX2 screens 4..8): rt_dl_mux (all rotate).
; 29 T a byte (18 T on MSX2) + ~350 T.
rt_dl_rotk:
    ld e,a                  ; E = head bytes
;@if MSX2
;@deps rt_dl_mux rt_vout rt_spr2_vars
    ld a,(rv_mchg)
    or a
    ret nz                      ; vdp.screen is changing the mode: nothing
    ld a,(SCRMOD)
    cp 4
    jp nc,rt_dl_mux
;@endif
    ld a,(rv_dl_len)
    ld c,a
    or a
    jp z,rt_dl_empty
    sub e                   ; A = tail bytes
    jr z,.flat
    jr nc,.rot
.flat:                      ; nothing past the head: in list order
    ld b,0
    jp rt_dl_out
.rot:
    ld d,a                  ; D = tail bytes
    ld a,(rv_dl_rot)
    add a,4
    cp d
    jr c,.ok
    xor a
.ok:
    ld (rv_dl_rot),a        ; the rotation inside the tail (< D)
    push af
    ld hl,(ATRBAS)
    call rt_vram_wr
    ld hl,(rv_dl_front)
    ld b,e
    ld c,VDP_DATA
;@if MSX2
    call rt_vout
;@else
.h: outi                    ; the head, in list order
    jp nz,.h
;@endif
    pop af
    push hl                 ; the tail
    ld e,a                  ; E = rotation
    ld c,a
    ld b,0
    add hl,bc
    ld a,d
    sub e
    ld b,a                  ; tail[rot..)
    ld c,VDP_DATA
;@if MSX2
    call rt_vout
;@else
.t: outi
    jp nz,.t
;@endif
    pop hl
    ld a,e
    or a
    jr z,.term
    ld b,a                  ; tail[0..rot)
;@if MSX2
    call rt_vout
;@else
.r: outi
    jp nz,.r
;@endif
.term:
    ld a,(rv_dl_len)
    cp 128
    ret z
    ld a,208
    out (VDP_DATA),a
    ret
