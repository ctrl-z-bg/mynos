;@@ rt_mul8
;@cycles 276
; HL = A * E (unsigned 8x8 -> 16). Unrolled shift-and-add.
rt_mul8:
    ld h,a
    ld l,0
    ld d,l
    sla h
    jr nc,$+3
    ld l,e
    REPT 7
    add hl,hl
    jr nc,$+3
    add hl,de
    ENDR
    ret

;@@ rt_mul16
;@keeps bc
; HL = HL * DE (low 16 bits; correct for signed and unsigned). Keeps BC.
rt_mul16:
    push bc
    ld b,h
    ld c,l
    ld hl,0
    ld a,16
;@loop 16 rt_mul16
.l: add hl,hl
    sla e
    rl d
    jr nc,.s
    add hl,bc
.s: dec a
    jr nz,.l
;@endloop
    pop bc
    ret

;@@ rt_mul16x32
; DEHL = DE * BC (unsigned 16x16 -> 32)
rt_mul16x32:
    ld hl,0
    ld a,16
;@loop 16 rt_mul16x32
.l: add hl,hl
    rl e
    rl d
    jr nc,.s
    add hl,bc
    jr nc,.s
    inc de
.s: dec a
    jr nz,.l
;@endloop
    ret

;@@ rt_mulfix
;@keeps bc
;@deps rt_mul16x32
; HL = HL * DE, signed 8.8 fixed point: the middle 16 bits of the signed
; 32-bit product (floor). Unsigned product, then the two's complement fix-up
; of byte 2: P = Pu - [a<0]*b*2^16 - [b<0]*a*2^16. Keeps BC.
rt_mulfix:
    push bc
    push hl
    push de
    ld b,h
    ld c,l
    call rt_mul16x32
    ld l,h
    ld h,e
    pop de
    pop bc
    bit 7,b
    jr z,.a
    ld a,h
    sub e
    ld h,a
.a: bit 7,d
    jr z,.b
    ld a,h
    sub c
    ld h,a
.b: pop bc
    ret

;@@ rt_mulufix
;@keeps bc
;@deps rt_mul16x32
; HL = HL * DE, unsigned 8.8 fixed point (middle 16 bits of the product). Keeps BC.
rt_mulufix:
    push bc
    ld b,h
    ld c,l
    call rt_mul16x32
    ld l,h
    ld h,e
    pop bc
    ret

;@@ rt_sdiv8
;@deps rt_div8
; A = A / E, H = A % E, signed, truncating toward zero (the remainder has the
; dividend's sign). rt_div8 on the magnitudes. Keeps BC.
rt_sdiv8:
    ld d,a
    xor e
    push af             ; bit 7: sign of the quotient
    ld a,e
    or a
    jp p,.e
    neg
    ld e,a
.e: ld a,d
    or a
    jp p,.d
    neg
.d: call rt_div8        ; A = q, H = r (keeps D)
    ld l,a
    bit 7,d
    jr z,.r
    ld a,h
    neg
    ld h,a
.r: pop af
    rla
    ld a,l
    ret nc
    neg
    ret

;@@ rt_sdiv16
;@deps rt_div16
; HL = HL / DE, DE = HL % DE, signed, truncating toward zero
rt_sdiv16:
    ld a,h
    xor d
    push af
    ld a,h
    push af
    bit 7,d
    jr z,.e
    xor a
    sub e
    ld e,a
    sbc a,a
    sub d
    ld d,a
.e: bit 7,h
    jr z,.d
    xor a
    sub l
    ld l,a
    sbc a,a
    sub h
    ld h,a
.d: call rt_div16
    pop af
    bit 7,a
    jr z,.r
    xor a
    sub e
    ld e,a
    sbc a,a
    sub d
    ld d,a
.r: pop af
    bit 7,a
    ret z
    xor a
    sub l
    ld l,a
    sbc a,a
    sub h
    ld h,a
    ret

;@@ rt_div8
; A = A / E, H = A % E (unsigned). E=0 gives A=255. Keeps BC, DE.
rt_div8:
    ld h,8
    ld l,a
    xor a
;@loop 8 rt_div8
.l: sla l
    rla
    jr c,.o
    cp e
    jr c,.s
.o: sub e
    inc l
.s: dec h
    jr nz,.l
;@endloop
    ld h,a
    ld a,l
    ret

;@@ rt_div16
;@keeps bc
; HL = HL / DE, DE = HL % DE (unsigned). Keeps BC.
rt_div16:
    push bc
    ld a,h
    ld c,l
    ld hl,0
    ld b,16
;@loop 16 rt_div16
.l: sla c
    rla
    adc hl,hl
    jr c,.o
    sbc hl,de
    jr nc,.s
    add hl,de
    jr .n
.o: or a
    sbc hl,de
.s: inc c
.n: djnz .l
;@endloop
    ex de,hl
    ld h,a
    ld l,c
    pop bc
    ret

;@@ rt_fmul8
;@deps rt_sqlo
; A = low byte of A * E, by quarter squares: ab = f(a+b) - f(|a-b|),
; f(n) = n*n/4 (target(..., fastmul=True)). ~95 T + call. Keeps BC, E.
rt_fmul8:
    ld d,a
    add a,e
    ld l,a
    ld a,rt_sqlo >> 8
    adc a,0
    ld h,a
    ld a,d
    ld d,(hl)
    sub e
    jr nc,.p
    neg
.p: ld l,a
    ld h,rt_sqlo >> 8
    ld a,d
    sub (hl)
    ret

;@@ rt_fmul16
;@deps rt_sqtab
; HL = A * E (unsigned 8x8 -> 16) by quarter squares; the low and high byte
; tables are contiguous (rt_sqtab). ~145 T.
rt_fmul16:
    ld d,a
    add a,e
    ld l,a
    ld a,0
    adc a,rt_sqlo >> 8
    ld h,a
    ld a,d
    sub e
    jr nc,.p
    neg
.p: ld e,(hl)
    inc h
    inc h
    ld d,(hl)
    ld l,a
    ld h,(rt_sqlo >> 8) + 2
    ld a,(hl)
    dec h
    dec h
    ld l,(hl)
    ld h,a
    ex de,hl
    or a
    sbc hl,de
    ret

;@@ rt_sqlo
; low bytes of n*n/4 for n = 0..511, page-aligned (fastmul)
    ALIGN 256
rt_sqlo:
SQLO_N = 0
    DUP 512
    db ((SQLO_N * SQLO_N) / 4) & 255
SQLO_N = SQLO_N + 1
    EDUP

;@@ rt_sqtab
;@provides rt_sqlo
; n*n/4 for n = 0..511: low bytes (rt_sqlo) then high bytes (rt_sqlo + 512),
; page-aligned (fastmul with 16-bit products)
    ALIGN 256
rt_sqlo:
SQT_N = 0
    DUP 512
    db ((SQT_N * SQT_N) / 4) & 255
SQT_N = SQT_N + 1
    EDUP
SQT_N = 0
    DUP 512
    db ((SQT_N * SQT_N) / 4) >> 8
SQT_N = SQT_N + 1
    EDUP
