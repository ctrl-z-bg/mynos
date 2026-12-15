; PT3 (Vortex Tracker II / Pro Tracker 3.4-3.7) player for MSXDSL.
;
; Written for MSXDSL from the PT3 format (docs/IMPLEMENTATION.md "Audio: PT3
; and ayFX", msxdsl/audio.py); it contains no code of other PT3 players. Its
; behaviour is specified by msxdsl/audio.py `Pt3Reference` (tests compare the
; PSG registers of both every frame), which was checked against S.V. Bulba's
; Vortex Tracker II player on real modules. See docs/THIRD_PARTY.md.
;
; * The module plays from ROM as it is (the .pt3 file is a const table); the
;   state is ~130 bytes of RAM. The tone table (96 words) and the volume table
;   (256 bytes) of the module's version are ROM tables chosen at build time
;   and passed to rt_pt3_play.
; * Arbiter: the player keeps the shared channel records (rv_snd_ch,
;   runtime/sfx.asm) up to date (+1 volume, +2/+3 period) and does not write
;   the tone, volume or mixer bits of a channel an effect owns (+0 != 0);
;   rv_snd_mixm holds its mixer for an effect that gives a channel back.
; * PSG writes are plain `out` pairs (no otir); R13 (envelope shape) is
;   written only when a pattern sets it (writing it restarts the envelope).
; * Registers: rt_pt3_update uses AF BC DE HL IX (VBLANK hook: the BIOS
;   interrupt saved them all); rt_pt3_play, rt_pt3_stop: AF BC DE HL (no IX).
;   No self-modifying code, no stack tricks, interrupts untouched.

;@@ rt_pt3_vars
;@deps rt_snd_vars rt_snd_mixm
;@ram rv_pt3 127
; state block (see the offsets); +0..+13 are set by rt_pt3_play, the rest is
; cleared by it
rv_pt3_on    equ rv_pt3+0       ; 1 while playing
rv_pt3_loop  equ rv_pt3+1       ; bit 7: loop at the end of the positions
rv_pt3_ver   equ rv_pt3+2       ; module version 3.x (x)
rv_pt3_mod   equ rv_pt3+3       ; module address
rv_pt3_nt    equ rv_pt3+5       ; tone table
rv_pt3_vt    equ rv_pt3+7       ; volume table
rv_pt3_tdelta equ rv_pt3+9      ; music.tempo offset (subtracted from the speed)
rv_pt3_smpt  equ rv_pt3+10      ; address of the sample offsets (module + 105)
rv_pt3_ornt  equ rv_pt3+12      ; address of the ornament offsets (module + 169)
rv_pt3_clr   equ rv_pt3+14      ; from here: cleared by rt_pt3_play
rv_pt3_pos   equ rv_pt3+14      ; address of the current position byte
rv_pt3_delay equ rv_pt3+16      ; speed (frames per line)
rv_pt3_dcnt  equ rv_pt3+17      ; frames left in the line
rv_pt3_eb    equ rv_pt3+18      ; envelope base (period)
rv_pt3_es    equ rv_pt3+20      ; envelope slide (current)
rv_pt3_ed    equ rv_pt3+22      ; envelope glide delay
rv_pt3_edc   equ rv_pt3+23      ; envelope glide counter
rv_pt3_ea    equ rv_pt3+24      ; envelope glide step
rv_pt3_nb    equ rv_pt3+26      ; noise base
rv_pt3_na    equ rv_pt3+27      ; noise added by the samples
rv_pt3_eacc  equ rv_pt3+28      ; envelope added by the samples (this frame)
rv_pt3_r13   equ rv_pt3+29      ; envelope shape to write, 0xFF none
rv_pt3_mix   equ rv_pt3+30      ; mixer being built
rv_pt3_prn   equ rv_pt3+31      ; note before the line (portamento)
rv_pt3_prs   equ rv_pt3+32      ; tone slide before the line (portamento, 3.6+)
rv_pt3_ch    equ rv_pt3+34      ; 3 channel records of PT3_CHSZ bytes
PT3_CHSZ     equ 31
PT3_CLRSZ    equ 34-14+3*PT3_CHSZ
; channel record (IX); +0..+11 are cleared by a note and by a release
PT3C_PSORN   equ 0              ; position in the ornament
PT3C_PSSMP   equ 1              ; position in the sample
PT3C_AMSL    equ 2              ; amplitude slide -15..15
PT3C_NSSL    equ 3              ; noise slide
PT3C_ENSL    equ 4              ; envelope slide
PT3C_TSCNT   equ 5              ; tone slide counter
PT3C_TNSL    equ 6              ; tone slide (word)
PT3C_TNACC   equ 8              ; tone accumulator (word)
PT3C_ONOFF   equ 10             ; on/off counter
PT3C_OND     equ 11             ; on time
PT3C_OFFD    equ 12             ; off time
PT3C_ORN     equ 13             ; ornament address (word)
PT3C_SMP     equ 15             ; sample address (word)
PT3C_SKIP    equ 17             ; lines per row step
PT3C_NOTE    equ 18
PT3C_SLTO    equ 19             ; portamento target note
PT3C_ENVEN   equ 20             ; 16: envelope on
PT3C_FLAGS   equ 21             ; bit 0 sounding, bit 2 glissando (else portamento)
PT3C_TSDL    equ 22             ; tone slide delay
PT3C_TSSTP   equ 23             ; tone slide step (word)
PT3C_TDELT   equ 25             ; portamento distance (word)
PT3C_SKCNT   equ 27             ; lines left before the next line is read
PT3C_VOL     equ 28             ; volume * 16
PT3C_PTR     equ 29             ; pattern data address (word)
rt_pt3_vars:

;@@ rt_pt3_empty
; default sample and ornament: loop 0, length 1; ornament value 0; sample
; line 00 90 0000 (amplitude 0, tone and noise off)
rt_pt3_empty:
    db 0,1,0,0x90,0,0

;@@ rt_pt3_load
;@deps rt_pt3_vars
; HL = address of a position byte (pattern * 3): the channels' pattern addresses
rt_pt3_load:
    ld l,(hl)
    ld h,0
    add hl,hl               ; pattern * 6
    ex de,hl
    ld hl,(rv_pt3_mod)
    ld bc,103
    add hl,bc
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a                  ; patterns table offset
    add hl,de
    ld bc,(rv_pt3_mod)
    add hl,bc               ; HL = channel A's entry
    ld de,rv_pt3_ch+PT3C_PTR
    ld a,3
.ch:
    push af
    ld a,(hl)
    inc hl
    push hl
    ld h,(hl)
    ld l,a
    add hl,bc
    ex de,hl
    ld (hl),e
    inc hl
    ld (hl),d
    ld de,PT3_CHSZ-1
    add hl,de
    ex de,hl                ; DE = next channel's pointer field
    pop hl
    inc hl
    pop af
    dec a
    jr nz,.ch
    ret

;@@ rt_pt3_play
;@deps rt_pt3_vars rt_pt3_load rt_pt3_empty
;@if SNDATT
;@deps rt_snd_att
;@endif
; HL = module, DE = tone table, BC = volume table,
; A = version (bits 0-6) + 0x80 to loop. Uses AF BC DE HL.
; SNDATT: a module begins at full volume, its channels' music volume 15
rt_pt3_play:
    push af
    xor a
;@if SNDATT
    ld (rv_mus_att),a
    ld (rv_mus_att+1),a
    ld (rv_mus_att+2),a
;@endif
    ld (rv_pt3_on),a
    ld (rv_snd_ch+1),a      ; the music's channel records: silent, period 0
    ld (rv_snd_ch+15),a
    ld (rv_snd_ch+29),a
    ld (rv_snd_ch+2),a
    ld (rv_snd_ch+16),a
    ld (rv_snd_ch+30),a
    ld (rv_snd_ch+3),a
    ld (rv_snd_ch+17),a
    ld (rv_snd_ch+31),a
    pop af
    ld (rv_pt3_mod),hl
    ld (rv_pt3_nt),de
    ld (rv_pt3_vt),bc
    ld de,105
    add hl,de
    ld (rv_pt3_smpt),hl
    ld de,64
    add hl,de
    ld (rv_pt3_ornt),hl
    ld c,a
    and 0x7F
    ld (rv_pt3_ver),a
    ld a,c
    and 0x80
    ld (rv_pt3_loop),a
    ld hl,rv_pt3_clr
    ld de,rv_pt3_clr+1
    ld bc,PT3_CLRSZ-1
    ld (hl),0
    ldir
    ld hl,(rv_pt3_mod)
    ld de,100
    add hl,de
    ld a,(hl)
    ld (rv_pt3_delay),a     ; speed
    ld de,101
    add hl,de               ; module + 201: the first position
    ld (rv_pt3_pos),hl
    ld a,1
    ld (rv_pt3_dcnt),a      ; the first update reads a line
    ld hl,rv_pt3_ch
    ld b,3
.ci:
    push hl
    ld de,PT3C_ORN
    add hl,de
    ld de,rt_pt3_empty
    ld (hl),e               ; +13 ornament
    inc hl
    ld (hl),d
    inc hl
    ld (hl),e               ; +15 sample
    inc hl
    ld (hl),d
    inc hl
    ld (hl),1               ; +17 one line per row
    ld de,PT3C_SKCNT-PT3C_SKIP
    add hl,de
    ld (hl),1               ; +27 read a line at the first update
    inc hl
    ld (hl),0xF0            ; +28 volume 15
    pop hl
    ld de,PT3_CHSZ
    add hl,de
    djnz .ci
    ld hl,(rv_pt3_pos)
    call rt_pt3_load
    ld hl,rv_snd_ch         ; tone registers 0 (a silent channel leaves them as they are)
    ld e,0
.tz:
    ld a,(hl)
    or a
    jr nz,.tn
    ld a,e
    out (PSG_ADDR),a
    xor a
    out (PSG_WR),a
    ld a,e
    inc a
    out (PSG_ADDR),a
    xor a
    out (PSG_WR),a
.tn:
    ld a,l
    add a,14
    ld l,a
    jr nc,.tc
    inc h
.tc:
    inc e
    inc e
    ld a,e
    cp 6
    jr nz,.tz
    ld a,1
    ld (rv_pt3_on),a
    ret

;@@ rt_pt3_stop
;@deps rt_pt3_vars
; stop the song and silence the channels it has (not those an effect owns).
; Uses AF DE HL.
rt_pt3_stop:
    xor a
    ld (rv_pt3_on),a
    ld a,0xB8               ; music mixer back to "tones on, noise off"
    ld (rv_snd_mixm),a
    ld hl,rv_snd_ch
    ld e,8
.l: ld a,(hl)               ; +0 owned
    inc hl
    ld (hl),0               ; +1 output volume
    or a
    jr nz,.n
    ld a,e
    out (PSG_ADDR),a
    xor a
    out (PSG_WR),a
.n: ld a,l
    add a,13
    ld l,a
    jr nc,.c
    inc h
.c: inc e
    ld a,e
    cp 11
    jr nz,.l
    ret

;@@ rt_pt3_update
;@deps rt_pt3_vars rt_pt3_load rt_pt3_stop
;@if SNDATT
;@deps rt_snd_att
;@endif
; one frame of the song (VBLANK hook). Uses AF BC DE HL IX.
rt_pt3_update:
    ld a,(rv_pt3_on)
    or a
    ret z
    xor a
    ld (rv_pt3_eacc),a
    ld (rv_pt3_mix),a
    dec a
    ld (rv_pt3_r13),a
    ld hl,rv_pt3_dcnt
    dec (hl)
    jp nz,.regs
; ---- a new line: channel A first (it detects the end of the pattern)
    ld ix,rv_pt3_ch
    dec (ix+PT3C_SKCNT)
    jr nz,.lb
    ld l,(ix+PT3C_PTR)
    ld h,(ix+PT3C_PTR+1)
    ld a,(hl)
    or a
    jr nz,.la
    ld (rv_pt3_nb),a        ; end of the pattern: noise base 0, next position
    ld hl,(rv_pt3_pos)
    inc hl
    ld a,(hl)
    inc a
    jr nz,.np
    ld a,(rv_pt3_loop)      ; end of the positions
    or a
    jp z,rt_pt3_stop
    ld hl,(rv_pt3_mod)
    ld de,102
    add hl,de
    ld e,(hl)               ; loop position
    ld d,0
    add hl,de
    ld de,99
    add hl,de               ; module + 201 + loop
.np:
    ld (rv_pt3_pos),hl
    call rt_pt3_load
.la:
    call .decode
.lb:
    ld ix,rv_pt3_ch+PT3_CHSZ
    dec (ix+PT3C_SKCNT)
    call z,.decode
    ld ix,rv_pt3_ch+2*PT3_CHSZ
    dec (ix+PT3C_SKCNT)
    call z,.decode
    ld a,(rv_pt3_tdelta)
    or a
    ld a,(rv_pt3_delay)
    jr z,.dset
    ld l,a                  ; speed - music.tempo offset, 1..255
    ld h,0
    ld a,(rv_pt3_tdelta)
    ld e,a
    rla
    sbc a,a
    ld d,a
    or a
    sbc hl,de
    ld a,h
    or a
    ld a,l
    jr z,.d1
    ld a,1
    bit 7,h
    jr nz,.dset
    ld a,255
    jr .dset
.d1:
    or a
    jr nz,.dset
    inc a
.dset:
    ld (rv_pt3_dcnt),a
; ---- registers of the three channels
.regs:
    ld ix,rv_pt3_ch
    call .chregs            ; A = amplitude, HL = tone; carry: silent, tone unchanged
    ld (rv_snd_ch+1),a      ; record: volume, period
    ld e,a
    ld a,(rv_snd_ch)        ; owned by an effect?
    jr c,.q0
    ld d,a
    ld a,h
    ld (rv_snd_ch+2),a
    ld a,l
    ld (rv_snd_ch+3),a
    ld a,d
    or a
    jr nz,.o0
    ld a,0
    out (PSG_ADDR),a
    ld a,l
    out (PSG_WR),a
    ld a,1
    out (PSG_ADDR),a
    ld a,h
    out (PSG_WR),a
    jr .v0
.q0:
    or a
    jr nz,.o0
.v0:
    ld a,8
    out (PSG_ADDR),a
    ld a,e
;@if SNDATT
    call rt_snd_att0        ; (music volume n)
;@endif
    out (PSG_WR),a
.o0:
    ld ix,rv_pt3_ch+PT3_CHSZ
    call .chregs            ; A = amplitude, HL = tone; carry: silent, tone unchanged
    ld (rv_snd_ch+15),a      ; record: volume, period
    ld e,a
    ld a,(rv_snd_ch+14)        ; owned by an effect?
    jr c,.q1
    ld d,a
    ld a,h
    ld (rv_snd_ch+16),a
    ld a,l
    ld (rv_snd_ch+17),a
    ld a,d
    or a
    jr nz,.o1
    ld a,2
    out (PSG_ADDR),a
    ld a,l
    out (PSG_WR),a
    ld a,3
    out (PSG_ADDR),a
    ld a,h
    out (PSG_WR),a
    jr .v1
.q1:
    or a
    jr nz,.o1
.v1:
    ld a,9
    out (PSG_ADDR),a
    ld a,e
;@if SNDATT
    call rt_snd_att1        ; (music volume n)
;@endif
    out (PSG_WR),a
.o1:
    ld ix,rv_pt3_ch+2*PT3_CHSZ
    call .chregs            ; A = amplitude, HL = tone; carry: silent, tone unchanged
    ld (rv_snd_ch+29),a      ; record: volume, period
    ld e,a
    ld a,(rv_snd_ch+28)        ; owned by an effect?
    jr c,.q2
    ld d,a
    ld a,h
    ld (rv_snd_ch+30),a
    ld a,l
    ld (rv_snd_ch+31),a
    ld a,d
    or a
    jr nz,.o2
    ld a,4
    out (PSG_ADDR),a
    ld a,l
    out (PSG_WR),a
    ld a,5
    out (PSG_ADDR),a
    ld a,h
    out (PSG_WR),a
    jr .v2
.q2:
    or a
    jr nz,.o2
.v2:
    ld a,10
    out (PSG_ADDR),a
    ld a,e
;@if SNDATT
    call rt_snd_att2        ; (music volume n)
;@endif
    out (PSG_WR),a
.o2:
; ---- noise, mixer (owned channels keep their bits), envelope
    ld a,6
    out (PSG_ADDR),a
    ld hl,(rv_pt3_nb)       ; L = noise base, H = sample noise
    ld a,h
    add a,l
    out (PSG_WR),a
    ld a,(rv_pt3_mix)
    and 0x3F
    or 0x80
    ld (rv_snd_mixm),a
    ld c,a
    ld b,0                  ; mixer bits of the owned channels
    ld a,(rv_snd_ch)
    or a
    jr z,.m0
    ld b,0x09
.m0:
    ld a,(rv_snd_ch+14)
    or a
    jr z,.m1
    ld a,b
    or 0x12
    ld b,a
.m1:
    ld a,(rv_snd_ch+28)
    or a
    jr z,.m2
    ld a,b
    or 0x24
    ld b,a
.m2:
    ld a,7
    out (PSG_ADDR),a
    ld a,b
    or a
    jr z,.m3
    in a,(PSG_RD)
    and b
    ld e,a
    ld a,b
    cpl
    and c
    or e
    ld c,a
.m3:
    ld a,c
    out (PSG_WR),a
    ld a,(rv_pt3_eacc)      ; envelope period = base + samples + slide
    ld e,a
    add a,a
    sbc a,a
    ld d,a
    ld hl,(rv_pt3_eb)
    add hl,de
    ld de,(rv_pt3_es)
    add hl,de
    ld a,11
    out (PSG_ADDR),a
    ld a,l
    out (PSG_WR),a
    ld a,12
    out (PSG_ADDR),a
    ld a,h
    out (PSG_WR),a
    ld a,(rv_pt3_r13)
    inc a
    jr z,.e0
    dec a
    ld e,a
    ld a,13
    out (PSG_ADDR),a
    ld a,e
    out (PSG_WR),a
.e0:
    ld a,(rv_pt3_edc)       ; envelope glide
    or a
    ret z
    dec a
    ld (rv_pt3_edc),a
    ret nz
    ld a,(rv_pt3_ed)
    ld (rv_pt3_edc),a
    ld hl,(rv_pt3_ea)
    ld de,(rv_pt3_es)
    add hl,de
    ld (rv_pt3_es),hl
    ret

; ---- one channel's frame (IX): HL = tone, A = amplitude; mixer bits into
; rv_pt3_mix (shifted one channel)
.chregs:
    bit 0,(ix+PT3C_FLAGS)
    jp z,.choff
    ld l,(ix+PT3C_ORN)
    ld h,(ix+PT3C_ORN+1)
    ld e,(hl)               ; loop
    inc hl
    ld d,(hl)               ; length
    inc hl
    ld a,(ix+PT3C_PSORN)
    ld c,a
    ld b,0
    add hl,bc
    inc a
    cp d
    jr c,.c1
    ld a,e
.c1:
    ld (ix+PT3C_PSORN),a
    ld a,(ix+PT3C_NOTE)
    add a,(hl)              ; + ornament, clamped to 0..95
    jp p,.c2
    xor a
.c2:
    cp 96
    jr c,.c3
    ld a,95
.c3:
    add a,a
    ld l,a
    ld h,0
    ld de,(rv_pt3_nt)
    add hl,de
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    push hl                 ; tone of the note
    ld l,(ix+PT3C_SMP)
    ld h,(ix+PT3C_SMP+1)
    ld e,(hl)               ; loop
    inc hl
    ld d,(hl)               ; length
    inc hl
    ld a,(ix+PT3C_PSSMP)
    ld c,a
    ld b,0
    add hl,bc
    add hl,bc
    add hl,bc
    add hl,bc               ; the sample line (4 bytes)
    inc a
    cp d
    jr c,.c4
    ld a,e
.c4:
    ld (ix+PT3C_PSSMP),a
    ld c,(hl)               ; C = b0: env/noise slide, amplitude slide, env off
    inc hl
    ld b,(hl)               ; B = b1: amplitude, mixer, accumulate flags
    inc hl
    ld e,(hl)
    inc hl
    ld d,(hl)               ; DE = tone offset
    ld l,(ix+PT3C_TNACC)
    ld h,(ix+PT3C_TNACC+1)
    add hl,de
    bit 6,b
    jr z,.c5
    ld (ix+PT3C_TNACC),l
    ld (ix+PT3C_TNACC+1),h
.c5:
    pop de
    add hl,de
    ld e,(ix+PT3C_TNSL)
    ld d,(ix+PT3C_TNSL+1)
    add hl,de
    push hl                 ; the tone
    ld a,(ix+PT3C_TSCNT)    ; tone slide (DE = slide)
    or a
    jr z,.amp
    dec (ix+PT3C_TSCNT)
    jr nz,.amp
    ld a,(ix+PT3C_TSDL)
    ld (ix+PT3C_TSCNT),a
    ld l,(ix+PT3C_TSSTP)
    ld h,(ix+PT3C_TSSTP+1)
    ld a,h
    add hl,de
    ld (ix+PT3C_TNSL),l
    ld (ix+PT3C_TNSL+1),h
    bit 2,(ix+PT3C_FLAGS)
    jr nz,.amp
    ld e,(ix+PT3C_TDELT)    ; portamento: has the slide reached the note?
    ld d,(ix+PT3C_TDELT+1)
    or a
    jr z,.c6
    ex de,hl
.c6:
    sbc hl,de
    jp m,.amp
    ld a,(ix+PT3C_SLTO)
    ld (ix+PT3C_NOTE),a
    xor a
    ld (ix+PT3C_TSCNT),a
    ld (ix+PT3C_TNSL),a
    ld (ix+PT3C_TNSL+1),a
.amp:
    ld a,(ix+PT3C_AMSL)
    bit 7,c
    jr z,.a3
    bit 6,c
    jr z,.a1
    cp 15
    jr z,.a3
    inc a
    jr .a2
.a1:
    cp 0xF1                 ; -15
    jr z,.a3
    dec a
.a2:
    ld (ix+PT3C_AMSL),a
.a3:
    ld l,a
    ld a,b
    and 15
    add a,l
    jp p,.a4
    xor a
.a4:
    cp 16
    jr c,.a5
    ld a,15
.a5:
    or (ix+PT3C_VOL)
    ld l,a
    ld h,0
    ld de,(rv_pt3_vt)
    add hl,de
    ld a,(hl)
    bit 0,c
    jr nz,.a6
    or (ix+PT3C_ENVEN)
.a6:
    ld e,a                  ; E = amplitude
    bit 7,b
    ld a,c
    jr z,.ns
    add a,a                 ; envelope slide: bits 1-5 of b0, signed
    add a,a
    sra a
    sra a
    sra a
    add a,(ix+PT3C_ENSL)
    bit 5,b
    jr z,.e1
    ld (ix+PT3C_ENSL),a
.e1:
    ld hl,rv_pt3_eacc
    add a,(hl)
    ld (hl),a
    jr .mx
.ns:
    srl a                   ; noise: b0 / 2
    add a,(ix+PT3C_NSSL)
    ld (rv_pt3_na),a
    bit 5,b
    jr z,.mx
    ld (ix+PT3C_NSSL),a
.mx:
    ld a,b
    rra
    and 0x48                ; tone off (b1 bit 4), noise off (b1 bit 7)
    ld hl,rv_pt3_mix
    or (hl)
    rrca
    ld (hl),a
    ld a,(ix+PT3C_ONOFF)    ; on/off effect
    or a
    jr z,.ret
    dec a
    ld (ix+PT3C_ONOFF),a
    jr nz,.ret
    ld a,(ix+PT3C_FLAGS)
    xor 1
    ld (ix+PT3C_FLAGS),a
    rra
    ld a,(ix+PT3C_OND)
    jr c,.on
    ld a,(ix+PT3C_OFFD)
.on:
    ld (ix+PT3C_ONOFF),a
.ret:
    pop hl
    ld a,e
    or a                    ; carry clear: HL is the tone
    ret
.choff:                     ; silent: amplitude 0, tone and noise bits 0
    ld hl,rv_pt3_mix
    ld a,(hl)
    rrca
    ld (hl),a
    ld a,(ix+PT3C_ONOFF)
    or a
    jr z,.off
    dec a
    ld (ix+PT3C_ONOFF),a
    jr nz,.off
    ld a,(ix+PT3C_FLAGS)
    xor 1
    ld (ix+PT3C_FLAGS),a
    rra
    ld a,(ix+PT3C_OND)
    jr c,.on2
    ld a,(ix+PT3C_OFFD)
.on2:
    ld (ix+PT3C_ONOFF),a
.off:
    xor a
    scf
    ret

; ---- read one line of a channel (IX); BC = pattern data
.decode:
    ld a,(ix+PT3C_NOTE)
    ld (rv_pt3_prn),a
    ld l,(ix+PT3C_TNSL)
    ld h,(ix+PT3C_TNSL+1)
    ld (rv_pt3_prs),hl
    ld c,(ix+PT3C_PTR)
    ld b,(ix+PT3C_PTR+1)
    ld hl,0
    push hl                 ; end of the special commands on the stack
.dl:
    ld a,(bc)
    inc bc
    cp 0x50
    jr c,.low
    cp 0xB0
    jp c,.note
    cp 0xF0
    jr nc,.orsm
    cp 0xD0
    jp z,.fin
    jr nc,.smp
    cp 0xC0
    jp z,.rel
    jr nc,.vol
    cp 0xB0
    jr z,.eoff
    jr .sore
.low:
    cp 0x40
    jr nc,.orn
    cp 0x20
    jr nc,.noise
    cp 0x10
    jr nc,.esam
    ld l,a                  ; 00-0F: a special command, parameters after the note
    ld h,1
    push hl
    jr .dl
.orsm:                      ; F0-FF: ornament, envelope off, sample * 2
    ld (ix+PT3C_ENVEN),0
    sub 0xF0
    call .setorn
    ld a,(bc)
    inc bc
    call .setsmp
    jr .dl
.smp:                       ; D1-EF: sample
    sub 0xD0
    add a,a
    call .setsmp
    jr .dl
.vol:                       ; C1-CF: volume
    add a,a
    add a,a
    add a,a
    add a,a
    ld (ix+PT3C_VOL),a
    jr .dl
.eoff:                      ; B0: envelope off
    xor a
    ld (ix+PT3C_ENVEN),a
    ld (ix+PT3C_PSORN),a
    jr .dl
.sore:                      ; B1 n: lines per row; B2-BF: envelope
    sub 0xB1
    jr nz,.env
    ld a,(bc)
    inc bc
    ld (ix+PT3C_SKIP),a
    jr .dl
.env:
    call .setenv
    jr .dl
.orn:                       ; 40-4F: ornament
    sub 0x40
    call .setorn
    jr .dl
.noise:                     ; 20-3F: noise base
    sub 0x20
    ld (rv_pt3_nb),a
    jr .dl
.esam:                      ; 10: envelope off, 11-1F: envelope; then sample * 2
    sub 0x10
    ld (ix+PT3C_ENVEN),0
    ld (ix+PT3C_PSORN),0
    call nz,.setenv
    ld a,(bc)
    inc bc
    call .setsmp
    jp .dl
.note:                      ; 50-AF: note (ends the line)
    sub 0x50
    ld (ix+PT3C_NOTE),a
    set 0,(ix+PT3C_FLAGS)
    jr .reset
.rel:                       ; C0: release (ends the line)
    res 0,(ix+PT3C_FLAGS)
.reset:
    push ix
    pop hl
    xor a
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
    inc hl
    ld (hl),a
.fin:                       ; D0, or after a note/release
    ld a,(ix+PT3C_SKIP)
    ld (ix+PT3C_SKCNT),a
.cmds:                      ; the special commands, last one first
    pop hl
    ld a,h
    or a
    jr z,.cend
    ld a,l
    cp 1
    jr z,.gliss
    cp 2
    jr z,.portm
    cp 3
    jr z,.smpos
    cp 4
    jr z,.orpos
    cp 5
    jp z,.vib
    cp 8
    jp z,.eglide
    cp 9
    jp z,.speed
    jr .cmds
.cend:
    ld (ix+PT3C_PTR),c
    ld (ix+PT3C_PTR+1),b
    ret
.smpos:
    ld a,(bc)
    inc bc
    ld (ix+PT3C_PSSMP),a
    jr .cmds
.orpos:
    ld a,(bc)
    inc bc
    ld (ix+PT3C_PSORN),a
    jr .cmds
.gliss:                     ; 1: delay, step
    set 2,(ix+PT3C_FLAGS)
    ld a,(bc)
    inc bc
    ld (ix+PT3C_TSDL),a
    or a
    jr nz,.g1
    ld a,(rv_pt3_ver)       ; delay 0: 3.7+ slides every frame
    cp 7
    ld a,0
    jr c,.g1
    inc a
.g1:
    ld (ix+PT3C_TSCNT),a
    ld a,(bc)
    inc bc
    ld (ix+PT3C_TSSTP),a
    ld a,(bc)
    inc bc
    ld (ix+PT3C_TSSTP+1),a
    ld (ix+PT3C_ONOFF),0
    jr .cmds
.portm:                     ; 2: delay, 2 ignored bytes, step
    res 2,(ix+PT3C_FLAGS)
    ld a,(bc)
    inc bc
    inc bc
    inc bc
    ld (ix+PT3C_TSDL),a
    ld (ix+PT3C_TSCNT),a
    ld a,(ix+PT3C_NOTE)
    ld (ix+PT3C_SLTO),a
    call .ntval
    push hl
    ld a,(rv_pt3_prn)
    ld (ix+PT3C_NOTE),a
    call .ntval
    ex de,hl
    pop hl
    or a
    sbc hl,de               ; distance to the target note
    ld (ix+PT3C_TDELT),l
    ld (ix+PT3C_TDELT+1),h
    ld a,(rv_pt3_ver)
    cp 6
    jr c,.p1
    ld de,(rv_pt3_prs)      ; 3.6+: from the slide before the line
    ld (ix+PT3C_TNSL),e
    ld (ix+PT3C_TNSL+1),d
.p1:
    ld e,(ix+PT3C_TNSL)
    ld d,(ix+PT3C_TNSL+1)
    ld a,(bc)
    inc bc
    ld (ix+PT3C_TSSTP),a
    ld a,(bc)
    inc bc
    or a
    jr z,.p2
    ex de,hl
.p2:
    sbc hl,de
    jp p,.p3
    cpl                     ; the step goes towards the target
    ld l,a
    ld a,(ix+PT3C_TSSTP)
    neg
    ld (ix+PT3C_TSSTP),a
    ld a,l
.p3:
    ld (ix+PT3C_TSSTP+1),a
    ld (ix+PT3C_ONOFF),0
    jp .cmds
.vib:                       ; 5: on time, off time
    ld a,(bc)
    inc bc
    ld (ix+PT3C_OND),a
    ld (ix+PT3C_ONOFF),a
    ld a,(bc)
    inc bc
    ld (ix+PT3C_OFFD),a
    xor a
    ld (ix+PT3C_TSCNT),a
    ld (ix+PT3C_TNSL),a
    ld (ix+PT3C_TNSL+1),a
    jp .cmds
.eglide:                    ; 8: delay, step
    ld a,(bc)
    inc bc
    ld (rv_pt3_ed),a
    ld (rv_pt3_edc),a
    ld a,(bc)
    inc bc
    ld l,a
    ld a,(bc)
    inc bc
    ld h,a
    ld (rv_pt3_ea),hl
    jp .cmds
.speed:                     ; 9: speed
    ld a,(bc)
    inc bc
    ld (rv_pt3_delay),a
    jp .cmds
; A = ornament number
.setorn:
    ld (ix+PT3C_PSORN),0
    add a,a
    ld l,a
    ld h,0
    ld de,(rv_pt3_ornt)
    add hl,de
    ld de,(rv_pt3_mod)
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    add hl,de
    ld (ix+PT3C_ORN),l
    ld (ix+PT3C_ORN+1),h
    ret
; A = sample * 2
.setsmp:
    and 0xFE
    ld l,a
    ld h,0
    ld de,(rv_pt3_smpt)
    add hl,de
    ld de,(rv_pt3_mod)
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    add hl,de
    ld (ix+PT3C_SMP),l
    ld (ix+PT3C_SMP+1),h
    ret
; A = envelope shape; period (high, low) in the stream
.setenv:
    ld (rv_pt3_r13),a
    ld (ix+PT3C_ENVEN),16
    ld a,(bc)
    inc bc
    ld h,a
    ld a,(bc)
    inc bc
    ld l,a
    ld (rv_pt3_eb),hl
    xor a
    ld (ix+PT3C_PSORN),a
    ld (rv_pt3_edc),a
    ld h,a
    ld l,a
    ld (rv_pt3_es),hl
    ret
; HL = tone of note A
.ntval:
    add a,a
    ld l,a
    ld h,0
    ld de,(rv_pt3_nt)
    add hl,de
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    ret
