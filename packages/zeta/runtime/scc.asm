; Konami's SCC (a Konami SCC MegaROM's, game … megarom N scc): the song
; player of the SCC's five channels (an SCC song, mml.ml's streams with
; the SCC's periods and 0x9A n, the n-th wave), as the AY's (music.asm):
; the same timing (rv_mus_*: one song plays at a time), the same events.
; The player writes a shadow of the registers in RAM; rt_scc_flush puts
; it in the SCC at the end of the frame's update: the SCC is in page 2
; (bank 0x3F at 0x9000: its registers at 0x9800), so the flush is in
; page 1 and maps page 2's bank back from rv_bank. A frequency is written
; when a note changes it, a wave when a channel takes another (channels
; d and e share one: the SCC's fifth plays the fourth's).

;@@ rt_scc_vars
;@deps rt_music_vars zt_bank_vars
;@ram rv_scc_ch 80
;@ram rv_scc_reg 16
;@ram rv_scc_wv 4
;@ram rv_scc_fd 1
;@ram rv_scc_wd 1
;@ram rv_scc_on 1
;@ram rv_scc_stage 32
; rv_scc_ch: 16 bytes a channel: +0 volume (V), +1 ticks, +2 length,
; +3 stream, +5 repeat count, +6 repeat pointer, +8 loop pointer, +10 the
; volume sounding (the decay's), +11 decay (frames a step, 0 none), +12
; its count. rv_scc_reg: the SCC's 0x9880-0x988F (5 periods, 5 volumes,
; the channels on); rv_scc_wv: the wave of each of the 4 wave RAMs;
; rv_scc_fd, rv_scc_wd: the periods, the waves to write (a bit each);
; rv_scc_on: 1 playing, 0x80 one more flush (stopped), 0 off.
rt_scc_vars:

;@@ rt_scc_play
;@deps rt_scc_vars rt_mus_eff rt_scc_flush
; HL = an SCC song (dw 5 offsets, then the streams); every channel on
; wave 0
rt_scc_play:
    xor a
    ld (rv_scc_on),a
    ld (rv_mus_on),a        ; (the AY's song: the caller stopped it)
    ld (rv_mus_nstop),a
    push hl
    ld hl,rv_scc_ch         ; the channels, the registers, the waves: 0
    ld b,80
.z0:
    ld (hl),a
    inc hl
    djnz .z0
    ld hl,rv_scc_reg
    ld b,16
.z1:
    ld (hl),a
    inc hl
    djnz .z1
    ld hl,rv_scc_wv
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
    pop bc                  ; BC = song
    ld ix,rv_scc_ch
    ld hl,0                 ; HL = header offset 0, 2, .. 8
    ld a,(t___scc_decay)
    ld e,a                  ; E = wave 0's decay
.ch:
    push hl
    add hl,bc
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    add hl,bc               ; HL = stream start
    ld (ix+3),l
    ld (ix+4),h
    ld (ix+8),l
    ld (ix+9),h
    ld (ix+0),8             ; V8
    ld (ix+1),1             ; fetch at the first tick
    ld (ix+2),24            ; L4
    ld (ix+11),e
    pop hl
    inc hl
    inc hl
    push de
    ld de,16
    add ix,de
    pop de
    ld a,l
    cp 10
    jr nz,.ch
    ld a,0x1F
    ld (rv_scc_reg+15),a    ; the five channels on (silent: volume 0)
    ld (rv_scc_fd),a
    ld a,0x0F
    ld (rv_scc_wd),a        ; the four wave RAMs: wave 0
    ld a,120
    ld (rv_mus_tempo),a
    call rt_mus_eff
;@if MSX2
    ld a,(RG9SAV)           ; V9938 R#9 bit 1 (NT): 1 = 50 Hz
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
    ld (rv_mus_thr),hl
    ld (rv_mus_acc),hl      ; the first update plays a tick at once
    ld a,1
    ld (rv_scc_on),a
    ret

;@@ rt_scc_stop
;@deps rt_scc_vars
; the five channels silent at the next update, then the player off
rt_scc_stop:
    ld a,(rv_scc_on)
    or a
    ret z
    xor a
    ld hl,rv_scc_reg+10     ; the volumes and the channels on: 0
    ld b,6
.z:
    ld (hl),a
    inc hl
    djnz .z
    ld a,0x80
    ld (rv_scc_on),a
    ret

;@@ rt_scc_update
;@deps rt_scc_vars rt_mus_eff rt_scc_flush
; one frame of the song (VBLANK): its ticks, the decays, the flush
rt_scc_update:
    ld a,(rv_scc_on)
    or a
    ret z
    jp m,.last
    ld hl,(rv_mus_acc)
    ld de,(rv_mus_eff)
    add hl,de
    ld de,(rv_mus_thr)
.tk:
    or a
    sbc hl,de
    jr c,.done
    push hl
    ld ix,rv_scc_ch
    ld c,0
.chl:
    dec (ix+1)
    call z,.fetch
    ld de,16
    add ix,de
    inc c
    ld a,c
    cp 5
    jr nz,.chl
    pop hl
    ld de,(rv_mus_thr)
    jr .tk
.done:
    add hl,de
    ld (rv_mus_acc),hl
    ; the decays: a volume step every N frames, down to 0
    ld ix,rv_scc_ch
    ld hl,rv_scc_reg+10
    ld b,5
.env:
    ld a,(ix+11)
    or a
    jr z,.en
    dec (ix+12)
    jr nz,.en
    ld (ix+12),a
    ld a,(ix+10)
    or a
    jr z,.en
    dec a
    ld (ix+10),a
    ld (hl),a
.en:
    inc hl
    ld de,16
    add ix,de
    djnz .env
    jp rt_scc_flush
.last:
    xor a
    ld (rv_scc_on),a
    jp rt_scc_flush
.park:
    db 0x99                 ; a stopped channel reads this every 256 ticks
; ---- channel C, IX = its record (ticks now 0)
.fetch:
    ld e,(ix+3)
    ld d,(ix+4)
.ev:
    ld a,(de)
    inc de
    cp 0x80
    jr nc,.cmd
; ---- note: A = period high, next byte period low; ticks = length
    ld h,a
    ld a,(de)
    inc de
    ld (ix+3),e
    ld (ix+4),d
    ld l,a                  ; HL = period
    ld a,(ix+2)
    ld (ix+1),a
    ex de,hl
    ld a,c
    add a,a
    ld l,a
    ld h,0
    ld b,h
    push bc
    ld bc,rv_scc_reg
    add hl,bc
    pop bc
    ld (hl),e
    inc hl
    ld (hl),d
    call .bit
    ld hl,rv_scc_fd
    or (hl)
    ld (hl),a
    ld a,(ix+11)            ; the decay from the top
    ld (ix+12),a
    ld a,(ix+0)
.vout:                      ; A = the volume sounding
    ld (ix+10),a
    ld hl,rv_scc_reg+10
    ld e,c
    ld d,0
    add hl,de
    ld (hl),a
    ret
.bit:                       ; A = 1 << C (B = 0)
    ld b,c
    inc b
    ld a,1
    jr .b1
.b0:
    add a,a
.b1:
    djnz .b0
    ret
; ---- commands (DE = stream, C = channel)
.cmd:
    cp 0x90
    jr c,.vol
    sub 0x90
    jp z,.rest
    dec a
    jp z,.hold
    dec a
    jp z,.len
    dec a
    jp z,.rep
    dec a
    jp z,.endrep
    dec a
    jp z,.loop
    dec a
    jp z,.stop
    dec a
    jp z,.tempo
    dec a
    jp z,.release
    dec a
    jp nz,.wave
    ld (ix+1),0             ; 0x99 parked (stopped): ticks wrap, the
    ret                     ; stream pointer stays on .park
.vol:
    and 15
    ld (ix+0),a
    jp .ev
.len:
    ld a,(de)
    inc de
    ld (ix+2),a
    jp .ev
.tempo:
    ld a,(de)
    inc de
    ld (rv_mus_tempo),a
    push de
    push bc
    call rt_mus_eff
    pop bc
    pop de
    jp .ev
.rep:
    ld a,(de)
    inc de
    ld (ix+5),a
    ld (ix+6),e
    ld (ix+7),d
    jp .ev
.endrep:
    dec (ix+5)
    jp z,.ev
    ld e,(ix+6)
    ld d,(ix+7)
    jp .ev
.loop:
    ld e,(ix+8)
    ld d,(ix+9)
    jp .ev
.release:                   ; silent for one tick (an articulated note's end)
    ld (ix+3),e
    ld (ix+4),d
    ld (ix+1),1
    xor a
    jp .vout
.hold:                      ; the note goes on: ticks = length
    ld (ix+3),e
    ld (ix+4),d
    ld a,(ix+2)
    ld (ix+1),a
    ret
.stop:
    ld de,.park
    ld a,(rv_mus_nstop)     ; all five stopped: the player off
    inc a
    ld (rv_mus_nstop),a
    cp 5
    jr nz,.rest
    xor a
    ld (rv_scc_on),a
.rest:
    ld (ix+3),e
    ld (ix+4),d
    ld a,(ix+2)
    ld (ix+1),a
    xor a
    jp .vout
.wave:                      ; 0x9A n: wave n (its decay); e's in d's RAM
    ld a,(de)
    inc de
    push de
    ld e,a
    ld d,0
    ld hl,t___scc_decay
    add hl,de
    ld b,(hl)
    ld (ix+11),b
    ld b,a                  ; B = the wave
    ld a,c
    cp 4
    jr c,.w1
    dec a
.w1:
    ld e,a                  ; E = its wave RAM
    ld hl,rv_scc_wv
    add hl,de
    ld (hl),b
    push bc
    ld c,e
    call .bit
    pop bc
    ld hl,rv_scc_wd
    or (hl)
    ld (hl),a
    pop de
    jp .ev

;@@ rt_scc_flush
;@deps rt_scc_vars
; the shadow into the SCC (bank 0x3F at 0x9000): the waves that changed
; (each through rv_scc_stage, read with page 2's bank in), the periods
; that changed, the volumes and the channels on; then page 2's lower
; half back (rv_bank's). In page 1 (gen.ml pins it).
rt_scc_flush:
    ld a,(rv_scc_wd)
    or a
    jr z,.regs
    ld b,a
    xor a
    ld (rv_scc_wd),a
    ld de,0x9800            ; wave RAM 0
    ld hl,rv_scc_wv
.w:
    srl b
    jr nc,.wn
    push bc
    push de
    push hl
    ld l,(hl)
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld de,t___scc_waves
    add hl,de
    ld de,rv_scc_stage
    ld bc,32
    ldir
    ld a,0x3F
    ld (0x9000),a
    pop hl
    pop de
    push de
    push hl
    ld hl,rv_scc_stage
    ld bc,32
    ldir
    ld a,(rv_bank)
    add a,a
    ld (0x9000),a
    pop hl
    pop de
    pop bc
.wn:
    inc hl
    ld a,e
    add a,32
    ld e,a
    ld a,b
    or a
    jr nz,.w
.regs:
    ld a,0x3F
    ld (0x9000),a
    ld a,(rv_scc_fd)
    or a
    jr z,.v
    ld b,a
    xor a
    ld (rv_scc_fd),a
    ld hl,rv_scc_reg
    ld de,0x9880
.f:
    srl b
    jr nc,.fn
    ld a,(hl)
    ld (de),a
    inc hl
    inc de
    ld a,(hl)
    ld (de),a
    inc hl
    inc de
    jr .fm
.fn:
    inc hl
    inc hl
    inc de
    inc de
.fm:
    ld a,b
    or a
    jr nz,.f
.v:
    ld hl,rv_scc_reg+10
    ld de,0x988A
    ldi
    ldi
    ldi
    ldi
    ldi
    ldi
    ld a,(rv_bank)
    add a,a
    ld (0x9000),a
    ret
