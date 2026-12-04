(** A colour as Ariadne keeps it: 0xAARRGGBB, its alpha in the top byte
    (an alpha byte of 0 is, by the use, transparent or an opaque RGB: see
    the callers), or {!none} (-1: currentcolor, no colour).

    32 bits and a sentinel: more than OCaml's int holds on a 32-bit
    processor (31 bits), so the representation is the processor's
    (mynos-67if): argb_64.ml, an int, the code it always was; argb_32.ml,
    an Int64, the same values (Int32 would not do: its -1 is opaque
    white). The Makefile copies the one for its compiler's word size to
    argb.ml: a 64-bit build never sees the other. *)

type t

val none : t
(** -1: currentcolor, or no colour. *)

val transparent : t
(** 0. *)

val is_none : t -> bool
(** Negative: {!none}. *)

val of_rgb : int -> t
(** [0xRRGGBB], its alpha byte 0. *)

val opaque : int -> t
(** [0xRRGGBB], its alpha byte 255. *)

val make : int -> int -> t
(** [make a rgb]: alpha [a] (0 to 255) over [0xRRGGBB]. *)

val alpha : t -> int
(** The top byte, 0 to 255 ({!none}'s: 255). *)

val rgb : t -> int
(** [0xRRGGBB]. *)

val equal : t -> t -> bool

val to_hex : t -> string
(** [%08x] of its value (the dumps'), ["-1"] for {!none}. *)
