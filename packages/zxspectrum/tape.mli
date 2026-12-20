(** A tape: a .tap's blocks or a .tzx's, played as the signal a cassette
    gives the EAR input (bit 6 of port 0xFE), edge by edge, timed in
    T-states (3.5 MHz, the TZX's own unit); and a trap on LD-BYTES that
    loads a block in the ROM's own timing at once (a .tap's, a TZX's
    standard block 0x10). A loader of its own (a TZX's turbo blocks)
    reads the signal: the tape plays from the first time the ROM wants it
    (LD-BYTES entered), on through the blocks, stopped by a TZX's pause
    of 0 (or its "stop if 48K" on a 48K) till LD-BYTES wants it again. *)

type t

val of_string : string -> t
(** A .tap. [Failure] if it is not one. *)

val of_tzx : ?m128:bool -> string -> t
(** A .tzx (1.xx): the blocks 0x10 (standard), 0x11 (turbo), 0x12 (a
    tone), 0x13 (pulses), 0x14 (pure data), 0x15 (direct recording),
    0x20 (a pause; 0: stop the tape), 0x23 (jump), 0x24 and 0x25 (a
    loop), 0x2A (stop on a 48K), 0x2B (the signal's level) played; the
    others (texts, archive information, groups, glue, and the rarer
    0x18, 0x19, 0x26 to 0x28) passed over. [Failure] if it is not one. *)

val blocks : t -> int
(** The blocks that carry a signal. *)

val left : t -> int
(** Those not yet played or loaded. *)

val trap : ?instant:bool -> t -> Z80.t -> (int -> int -> unit) -> bool
(** At LD-BYTES's entry (PC 0x0556: A the flag wanted, the carry set to
    load, clear to verify, IX where, DE how many): the tape plays from
    now; if its block is in the ROM's timing, the block at once, its
    bytes written with [poke] (loaded) or compared (verified), the carry
    set if all went well, then LD-BYTES's RET, the tape at the next
    block. [false] (nothing done) otherwise: a block in another timing
    (the ROM reads its signal, as the machine would), or the tape at its
    end. With [~instant:false] the tape plays from now and nothing more:
    every block read as a signal (a tape's true pace, or flat out). *)

val advance : t -> int -> unit
(** The tape on by this many T-states, if it plays. *)

val playing : t -> bool

val stop : t -> unit
val play : t -> unit
val rewind : t -> unit
(** The user's: the tape stopped; on from where it is; back to its start,
    stopped (the Media menu). *)

val level : t -> bool
(** The signal now: high or low (EAR, bit 6 of port 0xFE). *)
