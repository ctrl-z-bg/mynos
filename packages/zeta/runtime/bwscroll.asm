; BitmapWorld scroll (LIBRARY L3, the MSX2): the frame and line interrupt
; halves of msxdsl's BitmapWorld(scroll="y", bottom=n) (msxdsl/game/
; bitmapworld.py's _HUD_VBLANK and _HUD_SPLIT, its timing constants): the
; scrolled page's view (R#23 = vs) and, under it, the HUD strip: lines
; ZBW_HUDY.. of the HUD's page shown from screen line Q by the line
; interrupt (R#2 and R#23 written in the horizontal blanking before line
; Q, the sprites off for the strip). The world's procs (lib.ml) set
; zbw_vs and zbw_active; the equates (ZBW_*) come from the compiler.

;@@ zbw_vars
;@ram zbw_vs 1
;@ram zbw_active 1
;@ram zbw_spl 1 2
; vs: R#23 (world_y & 255); active: the scroll on (scroll_to); spl: the
; split due (1), or none (2)
zbw_vars:

;@@ zbw_vblank
;@deps zbw_vars rt_v9938_vars
; the frame interrupt, before the sprites' flush: the view at once, R#19 =
; the split's interrupt + vs (an FH the R#19 / R#23 pair makes on the way
; cleared, S#1 read)
zbw_vblank:
    ld a,(zbw_active)
    or a
    ret z
    ld a,(zbw_vs)
    ld (rv_vscroll),a
    ld c,VDP_CTRL
    ld l,a
    add a,ZBW_EB
    out (c),a
    ld a,0x93
    out (c),a
    out (c),l
    ld a,0x97
    out (c),a
    ld a,ZBW_R2V
    out (c),a
    ld a,0x82
    out (c),a
    ld a,(RG8SAV)
    out (c),a
    ld a,0x88
    out (c),a
    ld a,1
    ld (zbw_spl),a
    out (c),a
    ld a,0x8F
    out (c),a
    in a,(c)
    xor a
    out (c),a
    ld a,0x8F
    out (c),a
    ret

;@@ zbw_split
;@deps zbw_vars rt_v9938_vars
; the line interrupt: the strip's split, 5 lines early: R#19 re-armed for
; the reference line Q - 2, S#1 FH polled, then after a fixed delay R#2 =
; the HUD's page and R#23 = hud_y - Q in the blanking before line Q; R#19
; = a line gone by, the sprites off for the strip
zbw_split:
    ld a,(zbw_spl)
    cp 1
    jp z,.bot
    ret
.bot:
    ld c,VDP_CTRL
    ld a,(rv_vscroll)
    add a,ZBW_XB
    out (c),a
    ld a,0x93
    out (c),a
    ld a,1
    out (c),a
    ld a,0x8F
    out (c),a
.q:
    dup ZBW_NPOLL * 8
    in a,(0x99)
    rra
    jp c,.gq
    edup
.gq:
    ld a,0x82
    out (c),a
    ld a,0x80 + 17
    out (c),a
    ld a,(RG8SAV)
    or 2
    out (c),a
    ld a,0x88
    out (c),a
    ld hl,0x9700 + ZBW_HUDV
    ld a,ZBW_R2H
    ld b,ZBW_DBB
    djnz $
    dup ZBW_DB5
    nop
    edup
    dup ZBW_DB8
    or 0
    edup
    out (c),l
    out (c),h
    out (0x9B),a
.bw:
    ld a,ZBW_HUDV
    out (c),a
    ld a,0x93
    out (c),a
    in a,(0x99)
    xor a
    out (c),a
    ld a,0x8F
    out (c),a
    ld a,2
    ld (zbw_spl),a
    ret

;@@ zbw_off
;@deps zbw_vars
; a scene's enter: the scroll's interrupt halves stop (scroll_to turns them on)
zbw_off:
    xor a
    ld (zbw_active),a
    ld a,2
    ld (zbw_spl),a
    ret
