; ayFX effect player for MSXDSL.
;
; Written for MSXDSL from the ayFX format of AY Sound FX Editor (Shiru,
; readme "File formats"); it contains no code of other ayFX players. Its
; behaviour is specified by msxdsl/audio.py `ayfx_frames`. See
; docs/THIRD_PARTY.md.
;
; Effect data, one frame per entry: a flags byte (bits 0-3 volume, bit 4 tone
; off, bit 5 a tone period word follows, bit 6 a noise period byte follows,
; bit 7 noise off); the sequence D0 20 (noise period >= 0x20) ends it.
;
; One effect plays at a time, on a fixed channel or (0xFF) on the channel
; where the music is quietest (record +1, an owned channel never; ties go to
; the higher channel). The channel's record is marked owned (+0) so the music
; (MML or PT3) leaves it alone; when the effect ends, is stopped or replaced,
; the music's volume, period and mixer bits come back from the record and
; rv_snd_mixm. PSG writes are plain `out` pairs.
; Registers: AF BC DE HL (no IX/IY).

;@@ rt_snd_mixm
;@ram rv_snd_mixm 1 0xB8
; the mixer (R7) the music wants: PT3 writes it every frame; 0xB8 (tones on,
; noise off: the MML player) otherwise
rt_snd_mixm:

;@@ rt_afx_vars
;@deps rt_snd_vars rt_snd_mixm
;@ram rv_afx 8
rv_afx_on    equ rv_afx+0       ; 1 while an effect plays
rv_afx_ptr   equ rv_afx+1       ; next frame
rv_afx_ch    equ rv_afx+3       ; channel 0..2
rv_afx_prio  equ rv_afx+4
rv_afx_tone  equ rv_afx+5       ; current tone period (word)
rv_afx_noise equ rv_afx+7       ; current noise period
rt_afx_vars:

;@@ rt_afx_mask
; mixer bits (tone | noise) of channel A: HL = rt_afx_mask + A
rt_afx_mask:
    db 0x09,0x12,0x24

;@@ rt_afx_play
;@deps rt_afx_vars rt_snd_rec rt_afx_release
;@if SNDATT
;@deps rt_sfx_vol
;@endif
; HL = effect, B = priority, C = channel 0..2 or 0xFF (quietest music channel).
; Replaces the playing effect only if B >= its priority.
rt_afx_play:
    ld a,(rv_afx_on)
    or a
    jr z,.go
    ld a,(rv_afx_prio)
    ld d,a
    ld a,b
    cp d
    ret c
    push hl
    push bc
    call rt_afx_release     ; give the channel back first
    pop bc
    pop hl
.go:
;@if SNDATT
    call rt_sfx_natt        ; (sound S volume n)
    ld (rv_afx_att),a
;@endif
    ld a,b
    ld (rv_afx_prio),a
    ld (rv_afx_ptr),hl
    xor a
    ld (rv_afx_tone),a
    ld (rv_afx_tone+1),a
    ld (rv_afx_noise),a
    ld a,c
    cp 3
    jr c,.fix
    ld de,0x02FF            ; D = best channel, E = its music volume
    ld hl,rv_snd_ch+28
    ld c,2
.q: ld a,(hl)               ; owned by another effect: skip
    or a
    jr nz,.qn
    inc hl
    ld a,(hl)               ; +1 the music's volume
    dec hl
    cp e
    jr nc,.qn
    ld e,a
    ld d,c
.qn:
    ld a,l
    sub 14
    ld l,a
    jr nc,.qc
    dec h
.qc:
    dec c
    jp p,.q
    ld c,d
.fix:
    ld a,c
    ld (rv_afx_ch),a
    call rt_snd_rec
    ld (hl),1               ; +0 owned
    ld a,1
    ld (rv_afx_on),a
    ret

;@@ rt_afx_update
;@deps rt_afx_vars rt_afx_release rt_afx_mask
;@if SNDATT
;@deps rt_sfx_vol
;@endif
; one frame of the effect (VBLANK hook)
rt_afx_update:
    ld a,(rv_afx_on)
    or a
    ret z
    ld hl,(rv_afx_ptr)
    ld c,(hl)               ; flags
    inc hl
    bit 5,c
    jr z,.nt
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld (rv_afx_tone),de
.nt:
    bit 6,c
    jr z,.nn
    ld a,(hl)
    inc hl
    cp 0x20
    jp nc,rt_afx_release    ; D0 20: the end
    ld (rv_afx_noise),a
.nn:
    ld (rv_afx_ptr),hl
    ld a,(rv_afx_ch)
    ld b,a
    add a,a
    out (PSG_ADDR),a        ; tone period
    ld e,a
    ld a,(rv_afx_tone)
    out (PSG_WR),a
    ld a,e
    inc a
    out (PSG_ADDR),a
    ld a,(rv_afx_tone+1)
    out (PSG_WR),a
    ld a,b
    add a,8
    out (PSG_ADDR),a        ; volume
    ld a,c
    and 15
;@if SNDATT
    ld e,a                  ; less its attenuation, not below 0
    ld a,(rv_afx_att)
    ld d,a
    ld a,e
    sub d
    jr nc,.va
    xor a
.va:
;@endif
    out (PSG_WR),a
    bit 7,c
    jr nz,.nz
    ld a,6
    out (PSG_ADDR),a        ; noise period, when the noise is on
    ld a,(rv_afx_noise)
    out (PSG_WR),a
.nz:
    ld hl,rt_afx_mask
    ld a,b
    add a,l
    ld l,a
    jr nc,.m0
    inc h
.m0:
    ld d,(hl)               ; D = the channel's mixer bits
    xor a
    bit 4,c
    jr z,.m1
    ld a,d
    and 0x07                ; tone off
.m1:
    bit 7,c
    jr z,.m2
    ld e,a
    ld a,d
    and 0x38                ; noise off
    or e
.m2:
    ld e,a
    ld a,7
    out (PSG_ADDR),a
    in a,(PSG_RD)
    ld h,a
    ld a,d
    cpl
    and h
    or e
    and 0x3F
    or 0x80
    out (PSG_WR),a
    ret

;@@ rt_afx_release
;@deps rt_afx_vars rt_snd_rec rt_afx_mask
;@if SNDATT
;@deps rt_snd_att
;@endif
; stop the effect; the music gets its channel back (volume, period and mixer
; bits from the channel record and rv_snd_mixm)
rt_afx_release:
    ld a,(rv_afx_on)
    or a
    ret z
    xor a
    ld (rv_afx_on),a
    ld a,(rv_afx_ch)
    ld c,a
    call rt_snd_rec
    ld (hl),0               ; +0 not owned
    inc hl
    ld e,(hl)               ; +1 volume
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
    ld hl,rt_afx_mask
    ld a,c
    add a,l
    ld l,a
    jr nc,.m0
    inc h
.m0:
    ld d,(hl)
    ld a,7
    out (PSG_ADDR),a
    in a,(PSG_RD)
    ld e,a
    ld a,d
    cpl
    and e
    ld e,a
    ld a,(rv_snd_mixm)
    and d
    or e
    and 0x3F
    or 0x80
    out (PSG_WR),a
    ret
