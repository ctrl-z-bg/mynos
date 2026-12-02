(* Compression over typed IPC: see comp.mli. The service is compd
   (services/comp/compd.c), which follows the case numbers below. *)

type _ request =
  | Decode : string * string * int -> string request
  | Encode : string * int * string -> string request

let decode_args = Wire.(triple (field "coding" string) (field "data" string) (field "limit" int))
let encode_args = Wire.(triple (field "coding" string) (field "level" int) (field "data" string))
let data_r = Wire.(field "data" string)

module Protocol = struct
  let id = "comp/1"
  let summary =
    "Compression (compd, in C, with zlib 1.3.1 and Brotli 1.1.0's decoder): gzip, deflate, zlib \
     and br decoded up to a limit, gzip, zlib and deflate encoded, for Ariadne and any program."
  let requests = Ipc.[
      request ~safe:true 0 "decode"
        "Bytes decoded: gzip, deflate (zlib or a bare stream, as servers send both), zlib, raw, br; \
         an error past limit bytes of output (a compression bomb)."
        decode_args data_r;
      request ~safe:true 1 "encode" "Bytes encoded: gzip, zlib, raw (deflate), at level 0-9 (-1: zlib's default)."
        encode_args data_r ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Decode (c, d, l) -> Wire.write w Wire.int 0; Wire.write w decode_args (c, d, l)
    | Encode (c, l, d) -> Wire.write w Wire.int 1; Wire.write w encode_args (c, l, d)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> let c, d, l = Wire.read r decode_args in Request (Decode (c, d, l))
    | 1 -> let c, l, d = Wire.read r encode_args in Request (Encode (c, l, d))
    | n -> raise (Wire.Error (Printf.sprintf "comp: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Decode _ -> data_r
    | Encode _ -> data_r
end

module C = Ipc.Make (Protocol)

type t = C.client

let connect () = C.connect "comp"
let call = C.call

let get = function Some c -> c | None -> connect ()

let decode ?comp ?(limit = 64 * 1024 * 1024) ~coding data = call (get comp) (Decode (coding, data, limit))
let encode ?comp ?(level = -1) ~coding data = call (get comp) (Encode (coding, level, data))
