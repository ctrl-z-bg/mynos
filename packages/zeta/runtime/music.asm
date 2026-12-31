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
;@if TONES
;@deps rt_mus_tones
;@endif
;@if ECHO
;@deps rt_mus_echo
;@endif
;@if SONGZ
;@deps zx_dzx0
;@endif
;@if SNDATT
;@deps rt_snd_att
;@endif
;@if RESUME
;@deps rt_mus_keep
;@endif
; HL = song image (dw off_a, off_b, off_c, then the streams); SONGZ: the
; program's songs packed (song … packed, ZX0: the 128K's), unpacked into
; zt_song_buf first (the music off meanwhile: the frame's update leaves it);
; SNDATT: a song begins at full volume, its channels' music volume 15
rt_music_play:
;@if RESUME
    call rt_mus_keep        ; (the resumable song's place kept, if it was playing)
    ld (rv_mus_cur),hl
;@endif
    xor a
    ld (rv_mus_on),a
    ld (rv_mus_nstop),a
;@if SNDATT
    ld de,rv_mus_att        ; (DE free here: set below)
    ld (de),a
    inc de
    ld (de),a
    inc de
    ld (de),a
;@endif
;@if SONGZ
    ld de,zt_song_buf
    call zx_dzx0
    ld hl,zt_song_buf
    xor a
;@endif
;@if TONES
    push hl                 ; no tones (the song's own set them)
    ld hl,rv_tone
    ld b,15
.tz:ld (hl),a
    inc hl
    djnz .tz
    pop hl
;@endif
;@if ECHO
    ld (rv_echo),a          ; no echo (the song's own sets it)
;@endif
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
;@if RESUME
    ; (music resume S's request: S's place back, if kept; a plain play of
    ; the resumable song: its place forgotten, begun again)
    ld a,(rv_mus_rq)
    or a
    jr z,.plain
    xor a
    ld (rv_mus_rq),a
    ld a,(rv_mus_svs)
    or a
    ret z
    xor a
    ld (rv_mus_svs),a
    inc a
;@if ZX
    jp rt_mus_move
;@else
    call rt_mus_move
    jp rt_mus_out
;@endif
.plain:
    ld hl,(rv_mus_cur)
    ld de,(rv_mus_res)
    sbc hl,de
    ret nz
    ld (rv_mus_svs),a
;@endif
    ret

;@@ rt_music_stop
;@deps rt_music_vars
;@if RESUME
;@deps rt_mus_keep
;@endif
; silence the channels the music has (not those an effect owns)
rt_music_stop:
;@if RESUME
    call rt_mus_keeps
;@endif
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

;@@ rt_mus_keep
;@deps rt_music_vars rt_snd_vars
;@if SNDATT
;@deps rt_snd_att
;@endif
;@ram rv_mus_cur 2
;@ram rv_mus_res 2
;@ram rv_mus_svs 1
;@ram rv_mus_rq 1
;@ram rv_mus_sv 70
; music resume (RESUME): the resumable song (the last music resume's,
; rv_mus_res) left while playing (another begun, or the music stopped):
; its place kept (rv_mus_sv: the channels' +1..+13, the player's state,
; the tones, the echo's), rv_mus_svs 1; the same song begun again keeps
; nothing. HL (the song beginning) kept
rt_mus_keep:
    push hl
    ld de,(rv_mus_cur)
    or a
    sbc hl,de
    pop hl
    ret z
rt_mus_keeps:
    ld a,(rv_mus_on)
    or a
    ret z
    push hl
    ld hl,(rv_mus_cur)
    ld de,(rv_mus_res)
    sbc hl,de
    pop hl
    ret nz
    ld a,1
    ld (rv_mus_svs),a
    push hl
    xor a
    call rt_mus_move
    pop hl
    ret

; A 0: the state into rv_mus_sv; else back from it
rt_mus_move:
    ld hl,rv_snd_ch+1
    ld de,rv_mus_sv
    ld c,3
.ch:
    push bc
    ld bc,13
    call .mv
    inc hl
    pop bc
    dec c
    jr nz,.ch
    ASSERT rv_mus_nstop == rv_mus_on + 9, "music resume: the player's state not one block"
    ld hl,rv_mus_on
    ld bc,10
    call .mv
;@if TONES
    ld hl,rv_tone
    ld bc,15
    call .mv
;@endif
;@if ECHO
    ld hl,rv_echo
    ld bc,6
    call .mv
;@endif
    ret
.mv:
    or a
    jr z,.k
    ex de,hl
    ldir
    ex de,hl
    ret
.k: ldir
    ret

;@if ZX
;@else
; (back from rv_mus_sv: the channels no effect has written again, their
; periods and volumes, at once: a note held when the song was left sounds
; on, not silent until its next; the room's music volume may have come
; before the player took the resume, Knossos's lyre after a close-up).
; The interrupts as they were
rt_mus_out:
    ld a,i                  ; (read again if off: an NMOS Z80's)
    jp pe,.on
    ld a,i
.on:
    push af
    di
    ld hl,rv_snd_ch
    ld c,0
.l: ld a,(hl)               ; +0 owned
    or a
    jr nz,.n
    push hl
    inc hl
    ld b,(hl)               ; +1 output volume
    inc hl
    ld d,(hl)               ; +2 period high
    inc hl
    ld e,(hl)               ; +3 period low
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
;@if SNDATT
    call rt_snd_att         ; (music volume n)
;@endif
    out (PSG_WR),a
    pop hl
.n: ld de,14
    add hl,de
    inc c
    ld a,c
    cp 3
    jr nz,.l
    pop af
    ret po
    ei
    ret
;@endif

;@@ rt_music_update
;@deps rt_music_vars rt_mus_eff
;@if SNDATT
;@deps rt_snd_att
;@endif
;@if TONES
;@deps rt_mus_tones
;@endif
;@if ECHO
;@deps rt_mus_echo
;@endif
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
;@if TONES
;@if ECHO
    call rt_mus_tframe      ; the tones' frame (after the notes begun)
;@else
    jp rt_mus_tframe
;@endif
;@endif
;@if ECHO
    jp rt_mus_echo          ; channel A again on C (after A's frame)
;@else
;@if TONES
;@else
    ret
;@endif
;@endif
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
;@if TONES
    call rt_mus_ton         ; its tone from its start
;@endif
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
;@if SNDATT
    call rt_snd_att         ; (music volume n)
;@endif
    out (PSG_WR),a
    ret
; ---- commands (HL = +8, DE = stream, C = channel)
.cmd:
;@if MUSX
    cp 0x9A
    jp nc,.xcmd             ; 0x9A, 0x9B: the tones'; 0x9C: the echo
;@endif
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
;@if TONES
.rel:                       ; (a tone: its release's volume, not silence)
    call rt_mus_trel
    ret nz
;@endif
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
;@if TONES
    push hl
    call rt_mus_tst
    inc hl
    inc hl
    inc hl
    ld (hl),0               ; (its tone's steps stopped too)
    pop hl
;@endif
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
;@if MUSX
.xcmd:
    sub 0x9A
;@if TONES
    jr z,.tone
    dec a
    jr z,.reln
;@endif
;@if ECHO
    ld a,(de)               ; 0x9C d k: the echo, d frames, k steps down
    inc de
    ld (rv_echo),a
    ld a,(de)
    inc de
    ld (rv_echo+1),a
;@endif
    jp .ev
;@endif
;@if TONES
.tone:
    push hl                 ; 0x9A d: the tone d bytes from d (0 none),
    ex de,hl                ; from the next note
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    push hl
    ld a,d
    or e
    jr z,.t0
    add hl,de
    dec hl
    dec hl
    ex de,hl
.t0:call rt_mus_tst
    ld (hl),e
    inc hl
    ld (hl),d
    pop de
    pop hl
    jp .ev
.reln:                      ; 0x9B r: a release of r ticks
    ld a,(de)
    inc de
    ld (hl),d
    dec hl
    ld (hl),e
    dec hl
    dec hl
    ld (hl),a               ; +5 ticks
    jp .rel
;@endif

;@@ rt_mus_tones
;@deps rt_snd_rec
;@if SNDATT
;@deps rt_snd_att
;@endif
;@ram rv_tone 15
; The songs' tones (mynos-4zav.28): each a tone at a volume, in the song
; after its streams (mml.ml's tone_image): its release's volume, then its
; steps, a byte each: the AY's volume (bits 0-3) for 1 to 15 frames (bits
; 4-7, less one); 0xF0 n: back n bytes (its loop). A record of 5 bytes a
; channel (rv_tone + 5 c): +0 its tone (0: none), +2 its next step (0:
; none: a rest's, a release's), +4 frames left of the step playing

; HL = channel C's record (keeps BC, DE)
rt_mus_tst:
    ld a,c
    add a,a
    add a,a
    add a,c
    ld hl,rv_tone
    add a,l
    ld l,a
    ret nc
    inc h
    ret

; a note begins on channel C: its tone's steps from the first. Keeps all
rt_mus_ton:
    push hl
    push de
    call rt_mus_tst
    ld e,(hl)
    inc hl
    ld d,(hl)
    inc hl
    ld a,d
    or a
    jr nz,.t
    inc hl
    ld (hl),a               ; +3 none: no steps
    jr .x
.t: inc de                  ; (past its release's volume)
    ld (hl),e
    inc hl
    ld (hl),d
    inc hl
    ld (hl),1               ; +4 its first step at this frame
.x: pop de
    pop hl
    ret

; a release on channel C (NZ; no tone: Z): its tone's release volume, its
; steps stopped. Keeps C, HL
rt_mus_trel:
    push hl
    call rt_mus_tst
    ld e,(hl)
    inc hl
    ld d,(hl)
    ld a,d
    or a
    jr z,.x
    inc hl
    inc hl
    ld (hl),0               ; +3
    ld a,(de)
    call rt_mus_tvol
    or h                    ; (NZ)
.x: pop hl
    ret

; a frame of the three channels' tones (after the notes begun)
rt_mus_tframe:
    ld c,0
    ld hl,rv_tone+3
    call .ch
    ld c,1
    ld hl,rv_tone+8
    call .ch
    ld c,2
    ld hl,rv_tone+13
.ch:ld a,(hl)               ; +3: no next step, no tone (or a rest)
    or a
    ret z
    inc hl
    dec (hl)                ; +4
    ret nz                  ; its step goes on
    dec hl
    ld d,a
    dec hl
    ld e,(hl)               ; DE = the next step
    ld a,(de)
    cp 0xF0
    jr c,.e
    inc de                  ; back to its loop
    ld a,(de)
    dec de
    neg
    add a,e
    ld e,a
    ld a,d
    adc a,0xFF
    ld d,a
    ld a,(de)
.e: inc de
    ld (hl),e
    inc hl
    ld (hl),d
    inc hl
    ld b,a
    rrca
    rrca
    rrca
    rrca
    and 15
    inc a
    ld (hl),a               ; +4 its frames
    ld a,b
    and 15
; A = channel C's music volume: written if another (not where an effect
; plays). Keeps C
rt_mus_tvol:
    ld b,a
    call rt_snd_rec
    inc hl                  ; +1 the music's volume
    ld a,(hl)
    cp b
    ret z
    ld (hl),b
    dec hl
    ld a,(hl)               ; +0 owned: an effect's
    or a
    ret nz
    ld a,c
    add a,8
    out (PSG_ADDR),a
    ld a,b
;@if SNDATT
    call rt_snd_att
;@endif
    out (PSG_WR),a
    ret

;@@ rt_mus_echo
;@deps rt_snd_vars
;@if SNDATT
;@deps rt_snd_att
;@endif
;@ram rv_echo 6
;@ram rv_echo_buf 64
; The song's echo (mynos-4zav.28): channel A again on C, rv_echo frames
; later (1 to 32), rv_echo+1 volume steps down, while C is free (no note
; of its own: its volume 0; no effect). A ring of A's frames (rv_echo+2
; the one now), 2 bytes each: its volume as heard (music volume's) and
; its period's high bits (bits 4-7, 0-3), its period's low byte. On C
; only when it changed: rv_echo+4 the frame written last, rv_echo+3 0
; when C had something else since (rt_mus_volume's too)
rt_mus_echo:
    ld a,(rv_echo)
    or a
    ret z                   ; none
    ld b,a
    ld hl,rv_echo+2
    ld a,(hl)
    inc a
    cp b
    jr c,.p
    xor a
.p: ld (hl),a
    add a,a
    ld e,a
    ld d,0
    ld hl,rv_echo_buf
    add hl,de               ; the frame D ago: A's now in its place
    ld e,(hl)
    inc hl
    ld d,(hl)
    ld a,(rv_snd_ch+3)
    ld (hl),a
    dec hl
    ld a,(rv_snd_ch+1)
;@if SNDATT
    call rt_snd_att0
;@endif
    rlca
    rlca
    rlca
    rlca
    ld b,a
    ld a,(rv_snd_ch+2)
    or b
    ld (hl),a
    ld a,(rv_snd_ch+28)     ; C: an effect's, or its own note's
    ld hl,rv_snd_ch+29
    or (hl)
    ld hl,rv_echo+3
    jr nz,.busy
    ld a,(hl)
    or a
    jr z,.w
    ld a,(rv_echo+4)
    cp e
    jr nz,.w
    ld a,(rv_echo+5)
    cp d
    ret z                   ; as written
.w: ld (hl),h               ; (non-zero)
    ld (rv_echo+4),de
    ld a,4
    out (PSG_ADDR),a
    ld a,d
    out (PSG_WR),a
    ld a,5
    out (PSG_ADDR),a
    ld a,e
    and 15
    out (PSG_WR),a
    ld a,e
    rrca
    rrca
    rrca
    rrca
    and 15
    ld hl,rv_echo+1
    sub (hl)
    jr nc,.v
    xor a
.v: ld b,a
    ld a,10
    out (PSG_ADDR),a
    ld a,b
    out (PSG_WR),a
    ret
.busy:
    ld (hl),0
    ret
