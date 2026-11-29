(** The ULA's picture: 256 x 192 pixels and their attributes (ink, paper,
    BRIGHT, FLASH), inside a border of 32 x 24 whose colour is followed
    line by line through the frame. Drawn once a frame, from memory: no
    effects within a line (none of the 48K's contention either). *)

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

val frame_done : t -> unit
(** A frame's end: its border's changes become those [render] shows. *)

val render : ?base:int -> t -> Bytes.t -> flash:bool -> unit
(** The picture of the last frame done, from the memory: the screen at
    [base] (0x4000 in the 64 KB; a 128K's other screen, bank 7, at 0 of
    its own), the attributes 0x1800 after; its border line by line. *)

val pixels : t -> int array
(** [width * height], 0xRRGGBB, row by row. *)

val changed : t -> bool array
(** The rows [render] changed ([height]); the drawer clears them. *)
