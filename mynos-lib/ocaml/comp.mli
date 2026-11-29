(** Compression, over typed IPC with the service [comp] (compd,
    services/comp, in C with zlib and Brotli's decoder; doc/decisions/compd.md):
    gzip, deflate, zlib, raw deflate and br decoded up to a limit (a
    compression bomb stopped there), gzip, zlib and raw deflate encoded.
    Protocol ["comp/1"].

    {[
      let page = Comp.decode ~coding:"br" body in ...
    ]} *)

type _ request =
  | Decode : string * string * int -> string request
      (** [(coding, data, limit)]: gzip, deflate, zlib, raw, br; an error past
          [limit] bytes of output *)
  | Encode : string * int * string -> string request
      (** [(coding, level, data)]: gzip, zlib, raw; level 0-9, -1 zlib's default *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : unit -> t
(** @raise Mynos.Error if compd is not there *)

val call : t -> 'a request -> 'a
(** @raise Ipc.Remote_error with compd's message (bad data, past the limit) *)

val decode : ?comp:t -> ?limit:int -> coding:string -> string -> string
(** [limit]: 64 MB by default *)

val encode : ?comp:t -> ?level:int -> coding:string -> string -> string
