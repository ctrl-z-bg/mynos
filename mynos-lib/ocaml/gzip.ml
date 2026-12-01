(* gzip files decompressed: see gzip.mli. *)

exception Error of string

external gunzip : string -> string = "caml_mynos_gunzip"

let decompress data = try gunzip data with Failure m -> raise (Error m)
