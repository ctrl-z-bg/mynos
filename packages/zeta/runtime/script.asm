; @script support (msxdsl/scripts.py).

;@@ rt_mt_axis
;@ram rt_mt_sp 2
;@ram rt_mt_moving 1
; One `move_to` step on one axis, unsigned 16-bit: HL = v, DE = t,
; (rt_mt_sp) = speed. Out: HL = t when |t - v| <= speed (reached), else
; v + speed / v - speed toward t and rt_mt_moving = 1. Keeps BC (the state
; machine's `self`). 179 T on a moving axis including the call.
rt_mt_axis:
    or a
    sbc hl,de           ; v - t; C: v < t
    jr z,.at
    push de
    ld de,(rt_mt_sp)
    jr c,.below
    sbc hl,de           ; (v - t) - speed (carry is clear)
    jr c,.snap
    jr z,.snap
.move:
    pop de
    add hl,de           ; v - speed, or v + speed from .below
    ld a,1
    ld (rt_mt_moving),a
    ret
.below:
    add hl,de           ; (v - t) + speed: carry iff speed >= t - v
    jr nc,.move
.snap:
    pop hl
    ret
.at:
    ex de,hl
    ret

;@@ rt_mt_axis_s
;@deps rt_mt_axis
; The same for signed 16-bit coordinates (fix, i16): biased to unsigned.
rt_mt_axis_s:
    ld a,h
    xor 0x80
    ld h,a
    ld a,d
    xor 0x80
    ld d,a
    call rt_mt_axis
    ld a,h
    xor 0x80
    ld h,a
    ret
