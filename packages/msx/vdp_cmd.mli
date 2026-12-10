(** The V9938's command engine: copies, fills, lines, a search, between
    the VRAM and the CPU, on the bitmap modes' pixels or bytes (registers
    32 to 46). A command runs a unit (a byte or a pixel) at a time as the
    VDP's time goes ({!advance}), as long as it would on the chip (as
    openMSX 21 gives it), CE set until it ends; HMMC, LMMC and LMCM move a
    byte or a pixel each time the CPU writes register 44 or reads status
    register 7, TR set while they go. The mode is given as its number: 4
    to 7 (Graphics 4 to 7, 6 and 7 with the VRAM's two banks
    interleaved), 8 the others (their VRAM as 7's, not interleaved). *)

type t

val create : Bytes.t -> t
(** The engine over this VRAM. *)

val reset : t -> unit

val start : t -> int array -> int array -> int -> unit
(** Register 46 written: [start t regs status mode]. A command that ran
    stops; the new one begins (PSET and POINT are done at once). *)

val advance : t -> int array -> cycles:int -> cls:int -> unit
(** The VDP's time goes on: [cycles] (21.48 MHz, 6 to a Z80's T-state)
    spent on the running command, if one runs; [cls] says how fast it
    goes: 0 the display off or the beam outside the picture's lines, 1
    drawing them, the sprites off, 2 the sprites on. [status] for SRCH's
    result. *)

val complete : t -> int array -> unit
(** The running command run to its end at once (a VDP without a clock). *)

val busy : t -> bool
(** A command runs (CE). *)

val colour_written : t -> int array -> int -> int array -> int -> unit
(** Register 44 written ([regs], the value, [status], [mode]): the next
    unit of an HMMC or LMMC. *)

val read_colour : t -> int array -> int array -> int -> int
(** Status register 7 read: the colour there; LMCM's next fetched. *)

val status2 : t -> int
(** Status register 2's bits of the engine's: TR (7), BD (4), CE (0). *)

val state_size : int
val old_state_size : int
(** A state's size; an older one's (msx 2.4 and before), still read. *)

val save : t -> string
val restore : t -> string -> unit
