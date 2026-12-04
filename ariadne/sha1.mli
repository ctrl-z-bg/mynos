(** SHA-1 (FIPS 180-4), for the WebSocket handshake's Sec-WebSocket-Accept:
    the 20 bytes of a string's digest.

    Its 32-bit words in the processor's way (mynos-67if): sha1_64.ml, ints
    (the code it always was); sha1_32.ml, Int32s (an int of a 32-bit OCaml
    has 31 bits). The Makefile copies the one for its compiler's word size
    to sha1.ml. *)

val sha1 : string -> string
