(** The ULA's picture: 256 x 192 pixels and their attributes (ink, paper,
    BRIGHT, FLASH), inside a border of 32 x 24 whose colour is followed
    line by line through the frame. The picture is composed as the beam
    fetches it, two cells every 8 T-states of a line's first 128: a write
    to the screen first draws the cells fetched since the last one, so a
    picture changed while the beam passes it tears as on the real machine
    (not effects within 8 pixels; the CPU's contention is Spectrum's,
    mynos-frmu). ULAplus's 64 colours too: the plus_ functions. *)

type t

val width : int
val height : int
(** 320 and 240 *)

val create : ?m128:bool -> unit -> t
(** A 48K's ULA, or ([m128]) a 128K's: 228 T-states a line. *)

val border : t -> int
val set_border : t -> tstate:int -> int -> unit
(** A write to port 0xFE: the border's colour from this T-state of the
    frame. *)

val catch_up : t -> Bytes.t -> base:int -> flash:bool -> tstate:int -> unit
(** Before a write to the screen at T-state [tstate] of the frame (or a
    change of the screen shown): the cells the beam fetched since the last
    call drawn from the screen at [base] of the memory (0x4000 in the 64
    KB; a 128K's other screen, bank 7, at 0 of its own), the attributes
    0x1800 after. *)

val restart : t -> Bytes.t -> base:int -> flash:bool -> tstate:int -> unit
(** A frame begun again at [tstate] (a state loaded): the cells before it
    drawn from the memory now. *)

val floating : t -> Bytes.t -> base:int -> tstate:int -> int
(** The floating bus: the byte the ULA fetches at [tstate] (a cell's bitmap
    or attribute), 0xFF in the border and between fetches. *)

val frame_done : t -> Bytes.t -> base:int -> flash:bool -> unit
(** A frame's end: the rest of its picture drawn; it and its border's
    changes become those [render] shows. *)

val render : ?base:int -> t -> Bytes.t -> flash:bool -> unit
(** The last frame done: its picture as the beam composed it (after
    [invalidate], the memory's now), its border line by line. *)

val invalidate : t -> unit
(** The memory changed outside the frames (a load, a poke): [render]
    draws it until the next frame's end. *)

val pixels : t -> int array
(** [width * height], 0xRRGGBB, row by row. *)

val changed : t -> bool array
(** The rows [render] changed ([height]); the drawer clears them. *)

val plus_select : t -> int -> unit
val plus_write : t -> int -> unit
val plus_read : t -> int
(** ULAplus (mynos-4zav.10): port 0xBF3B's write (the register: bits 7-6
    its group, 00 a palette entry in bits 5-0, 01 the mode), 0xFF3B's
    write and read (its value: an entry's colour, G3 R3 B2; the mode's bit
    0 the palette on). With the palette on, a cell's ink and paper are
    entries FLASH * 32 + BRIGHT * 16 + ink, + 8 + paper (no flashing),
    the border entry 8 + its colour. The caller composes the picture up
    to now first ([catch_up]). *)

val plus_on : t -> bool
val plus_reset : t -> unit
(** The palette off, its entries 0 (a reset). *)

val count_tears : t -> Bytes.t -> base:int -> bool -> unit
val torn : t -> int
(** Counting the torn cells (tests): at each frame's end, the cells (8
    pixels of a line) the beam showed as neither the last frame's end
    left them nor this one's (caught while being drawn): [torn], the last
    frame's. *)
