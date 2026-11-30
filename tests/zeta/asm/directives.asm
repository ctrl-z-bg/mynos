; zasm against sjasmplus: labels, locals, equ, expressions, directives
    org 0x4000
start:
    nop
.a: nop
K equ 5
.b: nop
glob2 nop
.c: db 1 < 2, 2 < 1, -1, 'A', "xy", 0FFh, %101, $10, #20, 0b11, 0x1F
    jr .c
    jr nz,.c
    djnz glob2
    ld a,(ix-3)
    ld (iy+127),-128
    rlc (ix+2),b
    dw low 0x1234, high 0x1234, $, forward
    dw K * 3 + 1, (K << 4) | 3, ~0 & 0xFF, 7 / 2, 7 % 2, -7 / 2
    ds 4, 0xAA
    ds 3
    rept 3
    db 0x55
    endr
    DUP 2
    dw $
    EDUP
    IF K > 4
    db "big"
    ELSE
    db "small"
    ENDIF
    if 0
    db "never"
    endif
    ld hl,forward + 1
    ld (forward),a
    jp (hl)
    ex af,af'
    ex (sp),ix
    in a,(0xA8)
    out (c),e
    im 1
    rst 0x38
    ASSERT forward - start < 0x200, "too big"
    DISPLAY "size ", /D, forward - start
forward:
    ret
END = 0x1234
    ds 0x4100 - $, 0xFF
