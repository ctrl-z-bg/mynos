;@@ rt_snd_vars
;@ram rv_snd_ch 42
; Per-channel sound state shared by the music and sfx players: 3 records of
; 14 bytes (channel c at rv_snd_ch + 14*c), laid out so that a music note-on
; writes it in one descending pass:
;   +0 owned: non-zero while an effect has the channel (the music then only
;      updates +1..+3)
;   +1 output volume, +2 period high, +3 period low: what the music has on the
;      channel (an effect restores it when it ends; zero without music)
;   +4 volume, +5 ticks left, +6 length (ticks), +7 stream pointer,
;   +9 repeat count, +10 repeat pointer, +12 loop pointer (music)
rt_snd_vars:

;@@ rt_snd_rec
;@deps rt_snd_vars
; HL = record of channel C (keeps BC, DE)
rt_snd_rec:
    ld a,c
    add a,a
    add a,a
    add a,a
    sub c
    add a,a
    ld hl,rv_snd_ch
    add a,l
    ld l,a
    ret nc
    inc h
    ret

;@@ rt_snd_mix
; mixer (R7) for channel C: B = 0 tone on + noise off, B = 1 noise on + tone off.
; Keeps the other channels and BC; bits 6-7 = 10 (port A input: joysticks).
rt_snd_mix:
    ld a,c
    cp 2
    ld a,4
    jr z,.b
    ld a,c
    inc a
.b: ld e,a              ; tone bit
    add a,a
    add a,a
    add a,a
    ld d,a              ; noise bit
    or e
    cpl
    ld h,a
    ld a,7
    out (PSG_ADDR),a
    in a,(PSG_RD)
    and h
    and 0x3F
    or 0x80
    ld l,a
    ld a,b
    or a
    ld a,d              ; tone: noise off
    jr z,.t
    ld a,e              ; noise: tone off
.t: or l
    out (PSG_WR),a
    ret

;@@ rt_sfx_vars
;@ram rv_sfx_on 1
;@ram rv_sfx_ptr 2
;@ram rv_sfx_ch 1
;@ram rv_sfx_prio 1
;@ram rv_sfx_noise 1
rt_sfx_vars:

;@@ rt_sfx_play
;@deps rt_sfx_vars rt_snd_rec rt_sfx_release rt_snd_mix
; HL = effect (flags byte, then volume/lo/hi per frame, 0xFF), B = priority,
; C = channel. Replaces the playing effect only if B >= its priority.
rt_sfx_play:
    ld a,(rv_sfx_on)
    or a
    jr z,.go
    ld a,(rv_sfx_prio)
    ld d,a
    ld a,b
    cp d
    ret c
    ld a,(rv_sfx_ch)
    cp c
    jr z,.go
    push hl
    push bc
    call rt_sfx_release     ; another channel: give it back to the music
    pop bc
    pop hl
.go:
    ld a,b
    ld (rv_sfx_prio),a
    ld a,c
    ld (rv_sfx_ch),a
    ld a,(hl)
    inc hl
    ld (rv_sfx_ptr),hl
    and 1
    ld (rv_sfx_noise),a
    ld b,a
    call rt_snd_rec
    ld (hl),1               ; +0 owned
    call rt_snd_mix
    ld a,1
    ld (rv_sfx_on),a
    ret

;@@ rt_sfx_update
;@deps rt_sfx_vars rt_sfx_release
; one frame of the current effect (VBLANK)
rt_sfx_update:
    ld a,(rv_sfx_on)
    or a
    ret z
    ld hl,(rv_sfx_ptr)
    ld a,(hl)
    cp 0xFF
    jp z,rt_sfx_release
    inc hl
    ld e,a
    ld a,(rv_sfx_ch)
    ld c,a
    add a,8
    out (PSG_ADDR),a
    ld a,e
    out (PSG_WR),a
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld (rv_sfx_ptr),hl
    ld a,(rv_sfx_noise)
    or a
    jr nz,.noise
    ld a,c
    add a,a
    out (PSG_ADDR),a
    ld b,a
    ld a,e
    out (PSG_WR),a
    ld a,b
    inc a
    out (PSG_ADDR),a
    ld a,d
    out (PSG_WR),a
    ret
.noise:
    ld a,6
    out (PSG_ADDR),a
    ld a,e
    out (PSG_WR),a
    ret

;@@ rt_sfx_release
;@deps rt_sfx_vars rt_snd_rec rt_snd_mix
; stop the effect and give its channel back to the music: mixer (tone on,
; noise off), period and volume from the channel record
rt_sfx_release:
    ld a,(rv_sfx_on)
    or a
    ret z
    xor a
    ld (rv_sfx_on),a
    ld a,(rv_sfx_ch)
    ld c,a
    ld b,0
    call rt_snd_mix
    call rt_snd_rec
    ld (hl),0               ; +0 not owned
    inc hl
    ld e,(hl)               ; +1 output volume
    inc hl
    ld d,(hl)               ; +2 period high
    inc hl
    ld a,c
    add a,a
    out (PSG_ADDR),a
    ld b,a
    ld a,(hl)               ; +3 period low
    out (PSG_WR),a
    inc b
    ld a,b
    out (PSG_ADDR),a
    ld a,d
    out (PSG_WR),a
    ld a,c
    add a,8
    out (PSG_ADDR),a
    ld a,e
    out (PSG_WR),a
    ret
