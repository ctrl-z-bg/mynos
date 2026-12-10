;@@ rt_music_vars
;@deps rt_snd_vars
;@ram rv_mus_on 1
;@ram rv_mus_acc 2
;@ram rv_mus_eff 2
;@ram rv_mus_thr 2
;@ram rv_mus_tempo 1
;@ram rv_mus_delta 1
;@ram rv_mus_nstop 1
; Song player state; the channel records are rv_snd_ch (runtime/sfx.asm).
; Timing: every frame acc += tempo + music.tempo delta (rv_mus_eff); one tick
; per 150 (60 Hz) or 125 (50 Hz) units; 24 ticks per quarter note (mml.py).
rt_music_vars:

;@@ rt_mus_eff
;@deps rt_music_vars
; rv_mus_eff = max(1, tempo + delta)
rt_mus_eff:
    ld a,(rv_mus_delta)
    ld e,a
    rla
    sbc a,a
    ld d,a
    ld a,(rv_mus_tempo)
    ld l,a
    ld h,0
    add hl,de
    bit 7,h
    jr nz,.one
    ld a,h
    or l
    jr nz,.ok
.one:
    ld hl,1
.ok:
    ld (rv_mus_eff),hl
    ret

;@@ rt_music_tempo
;@deps rt_mus_eff
; A = tempo offset (signed, added to the song's T)
rt_music_tempo:
    ld (rv_mus_delta),a
    jp rt_mus_eff

;@@ rt_music_play
;@deps rt_music_vars rt_snd_mix rt_mus_eff
; HL = song image (dw off_a, off_b, off_c, then the streams)
rt_music_play:
    ; the mixer: the three tones on, the noise off (bits 6-7: 10). Its
    ; power-on 0 has the noise on in every channel, and only the effects
    ; wrote it (one channel's bits each): white noise under the songs
    ld a,7
    out (PSG_ADDR),a
    ld a,0xB8
    out (PSG_WR),a
    xor a
    ld (rv_mus_on),a
    ld (rv_mus_nstop),a
    ld c,l
    ld b,h                  ; BC = song
    ld de,rv_snd_ch+4       ; DE = record, volume field
    ld hl,0                 ; HL = header offset 0, 2, 4
.ch:
    push hl
    add hl,bc
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    add hl,bc               ; HL = stream start
    ex de,hl                ; HL = record +4, DE = stream
    ld (hl),8               ; +4 volume: V8
    inc hl
    ld (hl),1               ; +5 ticks: fetch at the first tick
    inc hl
    ld (hl),24              ; +6 length: L4
    inc hl
    ld (hl),e               ; +7 stream
    inc hl
    ld (hl),d
    inc hl
    inc hl
    inc hl
    inc hl
    ld (hl),e               ; +12 loop pointer
    inc hl
    ld (hl),d
    ld de,5
    add hl,de
    ex de,hl                ; DE = next record +4
    pop hl
    inc hl
    inc hl
    ld a,l
    cp 6
    jr nz,.ch
    ld a,120
    ld (rv_mus_tempo),a
    call rt_mus_eff
;@if ZX
    ld hl,125               ; the Spectrum: 50 Hz
;@else
;@if MSX2
    ld a,(RG9SAV)           ; V9938 R#9 bit 1 (NT): 1 = 50 Hz (vdp.hz may change it)
    rrca
    rrca
;@else
    ld a,(0x002B)           ; BIOS ROM: bit 7 set = 50 Hz machine
    rla
;@endif
    ld hl,150
    jr nc,.hz
    ld l,125
.hz:
;@endif
    ld (rv_mus_thr),hl
    ld (rv_mus_acc),hl      ; the first update plays a tick at once
    ld c,0                  ; tones on, noise off where no effect plays
    ld hl,rv_snd_ch
.mx:
    ld a,(hl)               ; +0 owned
    or a
    jr nz,.own
    push hl
    ld b,0
    call rt_snd_mix
    pop hl
.own:
    ld de,14
    add hl,de
    inc c
    ld a,c
    cp 3
    jr nz,.mx
    ld a,1
    ld (rv_mus_on),a
    ret

;@@ rt_music_stop
;@deps rt_music_vars
; silence the channels the music has (not those an effect owns)
rt_music_stop:
    xor a
    ld (rv_mus_on),a
    ld hl,rv_snd_ch
    ld c,8
.l: ld a,(hl)               ; +0 owned
    inc hl
    ld (hl),0               ; +1 output volume
    or a
    jr nz,.n
    ld a,c
    out (PSG_ADDR),a
    xor a
    out (PSG_WR),a
.n: ld de,13
    add hl,de
    inc c
    ld a,c
    cp 11
    jr nz,.l
    ret

;@@ rt_music_update
;@deps rt_music_vars rt_mus_eff
; one frame of the song (VBLANK)
rt_music_update:
    ld a,(rv_mus_on)
    or a
    ret z
    ld hl,(rv_mus_acc)
    ld de,(rv_mus_eff)
    add hl,de
    ld de,(rv_mus_thr)
.tk:
    or a
    sbc hl,de
    jr c,.done
    push hl
    ld hl,rv_snd_ch+5
    dec (hl)
    call z,.c0
    ld hl,rv_snd_ch+19
    dec (hl)
    call z,.c1
    ld hl,rv_snd_ch+33
    dec (hl)
    call z,.c2
    pop hl
    ld de,(rv_mus_thr)
    jr .tk
.done:
    add hl,de
    ld (rv_mus_acc),hl
    ret
.park:
    db 0x99                 ; a stopped channel reads this every 256 ticks
.c0:
    ld c,0
    jr .fetch
.c1:
    ld c,1
    jr .fetch
.c2:
    ld c,2
; ---- channel C, HL = record +5 (ticks, now 0)
.fetch:
    inc hl
    inc hl
    ld e,(hl)
    inc hl
    ld d,(hl)               ; HL = +8, DE = stream
.ev:
    ld a,(de)
    inc de
    cp 0x80
    jp nc,.cmd
; ---- note: A = period high, next byte period low; ticks = length
    ld b,a
    ld a,(de)
    inc de
    ld (hl),d               ; +8 stream
    dec hl
    ld (hl),e
    ld e,a                  ; E = period low
    ld d,b                  ; D = period high
    dec hl
    ld a,(hl)               ; +6 length
    dec hl
    ld (hl),a               ; +5 ticks
    dec hl
    ld b,(hl)               ; +4 volume
    dec hl
    ld (hl),e               ; +3 period low
    dec hl
    ld (hl),d               ; +2 period high
    dec hl
    ld (hl),b               ; +1 output volume
    dec hl
    ld a,(hl)               ; +0 owned
    or a
    ret nz                  ; an effect has the channel: shadow only
    ld a,c
    add a,a
    out (PSG_ADDR),a
    ld l,a
    ld a,e
    out (PSG_WR),a
    inc l
    ld a,l
    out (PSG_ADDR),a
    ld a,d
    out (PSG_WR),a
    ld a,c
    add a,8
    out (PSG_ADDR),a
    ld a,b
    out (PSG_WR),a
    ret
; ---- commands (HL = +8, DE = stream, C = channel)
.cmd:
    cp 0x90
    jr c,.vol
    sub 0x90
    jp z,.rest
    dec a
    jr z,.hold
    dec a
    jr z,.len
    dec a
    jr z,.rep
    dec a
    jr z,.endrep
    dec a
    jr z,.loop
    dec a
    jr z,.stop
    dec a
    jr z,.tempo
    dec a
    jr z,.release
    dec hl                  ; 0x99 parked (stopped): ticks wrap. HL = +8,
    dec hl                  ; the stream pointer, which stays on .park
    dec hl                  ; (msxdsl wrote 0 into its high byte: the
    ld (hl),0               ; channel then read the BIOS ROM 256 ticks on)
    ret
.vol:
    and 15
    dec hl
    dec hl
    dec hl
    dec hl
    ld (hl),a               ; +4
    inc hl
    inc hl
    inc hl
    inc hl
    jp .ev
.len:
    ld a,(de)
    inc de
    dec hl
    dec hl
    ld (hl),a               ; +6
    inc hl
    inc hl
    jp .ev
.tempo:
    ld a,(de)
    inc de
    ld (rv_mus_tempo),a
    push hl
    push de
    push bc
    call rt_mus_eff
    pop bc
    pop de
    pop hl
    jp .ev
.rep:
    ld a,(de)
    inc de
    inc hl
    ld (hl),a               ; +9 count
    inc hl
    ld (hl),e               ; +10 repeat pointer
    inc hl
    ld (hl),d
    dec hl
    dec hl
    dec hl
    jp .ev
.endrep:
    inc hl
    dec (hl)                ; +9
    jr z,.e0
    inc hl
    ld e,(hl)               ; back to the repeat start
    inc hl
    ld d,(hl)
    dec hl
    dec hl
.e0:dec hl
    jp .ev
.loop:
    push hl
    inc hl
    inc hl
    inc hl
    inc hl
    ld e,(hl)               ; +12 loop pointer
    inc hl
    ld d,(hl)
    pop hl
    jp .ev
.release:                   ; mute for one tick (end of an articulated note)
    ld (hl),d
    dec hl
    ld (hl),e
    dec hl
    dec hl
    ld (hl),1               ; +5 ticks
    jr .mute
.hold:                      ; extend the note: ticks = length, no retrigger
    ld (hl),d
    dec hl
    ld (hl),e
    dec hl
    ld a,(hl)
    dec hl
    ld (hl),a
    ret
.stop:
    ld de,.park
    ld a,(rv_mus_nstop)     ; all three stopped: music.playing() is false
    inc a
    ld (rv_mus_nstop),a
    cp 3
    jr nz,.rest
    xor a
    ld (rv_mus_on),a
.rest:
    ld (hl),d
    dec hl
    ld (hl),e
    dec hl
    ld a,(hl)
    dec hl
    ld (hl),a               ; +5 ticks
.mute:                      ; HL = +5
    dec hl
    dec hl
    dec hl
    dec hl
    ld (hl),0               ; +1 output volume
    dec hl
    ld a,(hl)
    or a
    ret nz                  ; an effect owns the channel
    ld a,c
    add a,8
    out (PSG_ADDR),a
    xor a
    out (PSG_WR),a
    ret
