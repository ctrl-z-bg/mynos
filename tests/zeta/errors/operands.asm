; expect: rt:3: ld: these operands are not a Z80 instruction
    org 0x4000
    ld (hl),(hl)
