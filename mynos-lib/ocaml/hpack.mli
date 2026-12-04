(** HPACK, HTTP/2's header compression (RFC 7541). *)

exception Error of string

type decoder
(** A connection's decoding state: its dynamic table. *)

val decoder : ?limit:int -> unit -> decoder
(** [limit]: SETTINGS_HEADER_TABLE_SIZE as this side announced it (4096). *)

val decode : decoder -> string -> (string * string) list
(** A whole header block's fields, in order. @raise Error if malformed. *)

val encode : (string * string) list -> string
(** A header block for these fields (names in lower case): literals not
    indexed, so the peer's table is untouched (any decoder takes it). *)

val huffman_decode : string -> string
(**/**)
