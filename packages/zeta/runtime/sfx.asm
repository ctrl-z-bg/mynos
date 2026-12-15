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

;@@ rt_snd_att
;@ram rv_mus_att 3
; (SNDATT: a game with music volume or sound ... volume; the others get
; the players as they were) A = the music's volume on channel C (0-2;
; bit 4, the envelope's: kept as it is): less that channel's attenuation
; (music volume n [channel c]: 15 - n), not below 0. Keeps BC, DE, HL.
; rt_snd_att0/1/2: channel 0, 1, 2 (C kept)
rt_snd_att:
    bit 4,a
    ret nz
    push hl
    push bc
    ld b,a
    ld a,c
    ld hl,rv_mus_att
    add a,l
    ld l,a
    jr nc,.h
    inc h
.h: ld a,b
    sub (hl)
    jr nc,.k
    xor a
.k: pop bc
    pop hl
    ret
rt_snd_att0:
    push bc
    ld c,0
    call rt_snd_att
    pop bc
    ret
rt_snd_att1:
    push bc
    ld c,1
    call rt_snd_att
    pop bc
    ret
rt_snd_att2:
    push bc
    ld c,2
    call rt_snd_att
    pop bc
    ret

;@@ rt_mus_volume
;@deps rt_snd_vars rt_snd_att
;@if ECHO
;@deps rt_mus_echo
;@endif
; music volume n [channel c] (A = n, 0-15, 15 as written; C = the
; channel, 0-2, or 255 all three): the attenuation 15 - n; the channels'
; volumes written again at once (not those an effect has: theirs come
; back attenuated when it ends)
rt_mus_volume:
    cp 16
    jr c,.v
    ld a,15
.v: ld b,a
    ld a,15
    sub b
    ld hl,rv_mus_att
    ld b,a
    ld a,c
    cp 3
    jr nc,.all
    add a,l
    ld l,a
    jr nc,.h
    inc h
.h: ld (hl),b
    jr .w
.all:
    ld (hl),b
    inc hl
    ld (hl),b
    inc hl
    ld (hl),b
.w: di
;@if ECHO
    xor a
    ld (rv_echo+3),a        ; (C's volume written: the echo's again)
;@endif
    ld hl,rv_snd_ch
    ld c,0
.l: ld a,(hl)               ; +0 owned
    inc hl
    or a
    jr nz,.n
    ld a,c
    add a,8
    out (PSG_ADDR),a
    ld a,(hl)               ; +1 output volume
    call rt_snd_att
    out (PSG_WR),a
.n: ld de,13
    add hl,de
    inc c
    ld a,c
    cp 3
    jr nz,.l
    ei
    ret

;@@ rt_sfx_vol
;@ram rv_sfx_vnext 1 15
;@ram rv_sfx_att 1
;@ram rv_afx_att 1
; sound S volume n: A = n (0-15), the next effect's volume (taken by
; rt_sfx_play or rt_afx_play, then 15 again: as written). Their
; attenuations (15 - n) as they play
rt_sfx_vol:
    ld (rv_sfx_vnext),a
    ret
; A = the next effect's attenuation (15 - its volume, 15 at most); the
; next volume 15 again. Keeps BC, DE, HL
rt_sfx_natt:
    ld a,(rv_sfx_vnext)
    cp 16
    jr c,.v
    ld a,15
.v: cpl
    add a,16                ; 15 - A
    push af
    ld a,15
    ld (rv_sfx_vnext),a
    pop af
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

;@@ rt_sfx_rep
;@ram rv_sfx_rep 1
;@ram rv_sfx_start 2
; an effect's repeats (sfx … repeat N, mynos-4zav.53): the times it plays
; again (its flags' bits 6-7), and its first step
rt_sfx_rep:

;@@ rt_sfx_play
;@deps rt_sfx_vars rt_snd_rec rt_sfx_release rt_snd_mix
;@if SNDATT
;@deps rt_sfx_vol
;@endif
;@if SFXREP
;@deps rt_sfx_rep
;@endif
; HL = effect (flags byte: bit 0 noise, bit 1 tone and noise mixed, bits
; 6-7 the times it plays again; then volume/lo/hi per frame, 0xFF; mixed,
; hi's bits 4-7 the noise period / 2, 0 none, a period 0 no tone), B = priority,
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
;@if SNDATT
    call rt_sfx_natt        ; (sound S volume n)
    ld (rv_sfx_att),a
;@endif
    ld a,b
    ld (rv_sfx_prio),a
    ld a,c
    ld (rv_sfx_ch),a
    ld a,(hl)
    inc hl
    ld (rv_sfx_ptr),hl
;@if SFXREP
    ld (rv_sfx_start),hl
    ld d,a
    rlca
    rlca
    and 3
    ld (rv_sfx_rep),a
    ld a,d
;@endif
;@if SFXMIX
    and 3                   ; (bit 1: tone and noise, step by step)
;@else
    and 1
;@endif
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
;@if SNDATT
;@deps rt_sfx_vol
;@endif
;@if SFXREP
;@deps rt_sfx_rep
;@endif
; one frame of the current effect (VBLANK)
rt_sfx_update:
    ld a,(rv_sfx_on)
    or a
    ret z
    ld hl,(rv_sfx_ptr)
    ld a,(hl)
    cp 0xFF
;@if SFXREP
    jr nz,.st
    ld a,(rv_sfx_rep)       ; its end: again from its first step, if it repeats
    or a
    jp z,rt_sfx_release
    dec a
    ld (rv_sfx_rep),a
    ld hl,(rv_sfx_start)
    ld a,(hl)
.st:
;@else
    jp z,rt_sfx_release
;@endif
    inc hl
    ld e,a
;@if SNDATT
    ld a,(rv_sfx_att)       ; its volume less its attenuation, not below 0
    ld d,a
    ld a,e
    sub d
    jr nc,.va
    xor a
.va:
    ld e,a
;@endif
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
;@if SFXMIX
    cp 2
    jr z,.mixed
;@endif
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
;@if SFXMIX
; a mixed step (sfx … noise [ … ], mynos-4zav.53): E the tone period's low
; byte, D its high (bits 0-3) and the noise period / 2 (bits 4-7); the
; channel's tone on unless its period is 0, its noise on unless 0
.mixed:
    ld a,c
    add a,a
    out (PSG_ADDR),a
    ld a,e
    out (PSG_WR),a
    ld a,c
    add a,a
    inc a
    out (PSG_ADDR),a
    ld a,d
    and 15
    out (PSG_WR),a
    or e
    ld b,0                  ; B: bit 0 the tone off, bit 1 the noise off
    jr nz,.mt
    inc b
.mt:
    ld a,d
    and 0xF0
    jr z,.mo
    rrca
    rrca
    rrca                    ; the noise period
    ld e,a
    ld a,6
    out (PSG_ADDR),a
    ld a,e
    out (PSG_WR),a
    jr .mm
.mo:
    set 1,b
.mm:
    ld a,c                  ; (rt_snd_mix's bits: channel C's tone, its noise)
    cp 2
    ld a,4
    jr z,.mb
    ld a,c
    inc a
.mb:
    ld e,a
    add a,a
    add a,a
    add a,a
    ld d,a
    or e
    cpl
    ld h,a
    ld a,7
    out (PSG_ADDR),a
    in a,(PSG_RD)
    and h
    and 0x3F
    or 0x80
    bit 0,b
    jr z,.m1
    or e
.m1:
    bit 1,b
    jr z,.m2
    or d
.m2:
    out (PSG_WR),a
    ret
;@endif

;@@ rt_sfx_release
;@deps rt_sfx_vars rt_snd_rec rt_snd_mix
;@if SNDATT
;@deps rt_snd_att
;@endif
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
;@if SNDATT
    call rt_snd_att
;@endif
    out (PSG_WR),a
    ret
