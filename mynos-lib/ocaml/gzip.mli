(** gzip files (RFC 1952) decompressed, string to string: up to 16 MB on the
    i386, a string's limit. (pkg reads its archives by pieces, of any size:
    pkg/archive.ml, mynos-7wqy.44.) A module of its own, as {!Machine}: its C
    primitive ([caml_mynos_gunzip], mynos-runtime's gzip_stubs.c) came after
    MyNOS 1.0.1, and a bytecode program carries the primitives of every
    module it links. Link it only in the system's own programs. *)

exception Error of string
(** What is wrong with the data: not gzip, cut short, a bad code, a
    CRC-32 or a length not the trailer's. *)

val decompress : string -> string
(** The contents of a gzip file (its members, one after the other), checked against the
    CRC-32 and the length of its trailer. In C: megabytes in a moment,
    a Raspberry Pi's too. @raise Error *)
