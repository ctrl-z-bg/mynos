;@@ rt_bank_vars
;@ram rv_bank 1
; MegaRom (ASCII16): rv_bank shadows the bank switched in at 0x8000. Every
; switch writes the shadow first, then MAPPER_P2 (0x77FF), so the interrupt
; handler can always put the main world's bank back from the shadow.

;@@ rt_bank_rd8
;@deps rt_bank_vars
; A = bank, HL = address in 0x8000-0xBFFF -> A = the byte there; the bank
; that was selected is selected again. HL, BC, DE kept. 201 T with the call.
rt_bank_rd8:
    push hl
    ld hl,(rv_bank)         ; L = the current bank
    ex (sp),hl              ; HL = address, the current bank on the stack
    ld (rv_bank),a
    ld (MAPPER_P2),a
    ld a,(hl)
    ex (sp),hl              ; L = the old bank, the address on the stack
    push af
    ld a,l
    ld (rv_bank),a
    ld (MAPPER_P2),a
    pop af
    pop hl
    ret

;@@ rt_bank_rd16
;@deps rt_bank_vars
; A = bank, HL = address in 0x8000-0xBFFF -> HL = the word there; the bank
; that was selected is selected again. BC, DE kept. 198 T with the call.
rt_bank_rd16:
    push hl
    ld hl,(rv_bank)
    ex (sp),hl
    ld (rv_bank),a
    ld (MAPPER_P2),a
    ld a,(hl)
    inc hl
    ld h,(hl)
    ld l,a
    ex (sp),hl              ; L = the old bank, the word on the stack
    ld a,l
    ld (rv_bank),a
    ld (MAPPER_P2),a
    pop hl
    ret
