(** The 48K's keyboard: 40 keys in 8 half-rows of 5, read on port 0xFE,
    the address's high byte choosing the half-rows (a 0 bit each). *)

type key =
  | Caps_shift | Symbol_shift | Enter | Space
  | Digit of int        (** 0-9 *)
  | Letter of char      (** 'A'-'Z' *)
  | Nmi                 (** not a key of the keyboard: the NMI button (an
                            interface's, as the Spectranet's), pressed by
                            the machine ([set] ignores it) *)

type t

val create : unit -> t
val set : t -> key -> bool -> unit
(** [set k key down] *)

val clear : t -> unit
(** Every key up. *)

val read : t -> int -> int
(** [read k high]: bits 0-4 of port 0xFE for the half-rows whose bit in
    [high] is 0 (a key down: its bit 0), the others 1. *)

val names : string

val name : key -> string
(** A key's name as [parse] reads it ("CS", "SS", "ENTER", "Q", "5"). *)
(** The names [parse] knows: "A".."Z" "0".."9" "ENTER" "SPACE" "CS" "SS",
    and "NMI" (the NMI button). *)

val parse : string -> (key list * int) list
(** emu/1's notation: ["P 2 SS+K 2 ENTER"] (PRINT 2+2), groups separated
    by spaces, each names joined by + and held 2 frames, or as many as a
    [:n] after it says (["SS+K:5"]). Raises [Failure] on a name it does
    not know. *)
