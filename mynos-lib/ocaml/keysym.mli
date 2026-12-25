(** X11's keysyms (VNC's keys too) as MyNOS's keyboard gives them
    (consoled's raw mode): vncd, and nettools' xbridge. *)

type mods = { mutable shift : bool; mutable ctrl : bool; mutable alt : bool }
(** What is held down (AltGr is not [alt]). *)

val press : mods -> int -> int option * (string * string) option
(** A keysym pressed: its scan code (set 1, US positions; 0xE000 + the
    byte for the grey keys), then the text it types (UTF-8, VT100
    sequences) and the sequence of that text's release. *)

val scan_seq : ?release:bool -> int -> string
(** A scan code as consoled says it. *)

val utf8 : int -> string
(** A code point. *)
