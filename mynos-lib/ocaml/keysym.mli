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

val accented : int ref -> int -> int list
(** Dead keys (X11's 0xFE50 on: an accent, then its letter). The accent
    held (0: none) and a keysym pressed: the keysyms it types, for
    {!press}. None for an accent; then the letter with it, or both if there
    is no such letter; a space or the accent again, the accent alone;
    BackSpace and Escape take it back. *)
