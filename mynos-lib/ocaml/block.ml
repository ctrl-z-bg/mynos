(* Block devices over typed IPC: see block.mli. *)

let sector = 512
let max_count = 32

type _ request =
  | Info : int request
  | Read : int * int -> string request
  | Write : int * string -> unit request
  | Flush : unit request
  | Model : string request
  | Eject : unit request

let read_args = Wire.(pair (field "lba" int) (field "count" int))
let write_args = Wire.(pair (field "lba" int) (field "bytes" string))

module Protocol = struct
  let id = "block/1"
  let summary = "A block device (a disk): sectors of 512 bytes, numbered from 0 (LBA)."
  let requests = Ipc.[
      request ~safe:true 0 "info" "The number of sectors of the device."
        Wire.unit Wire.int;
      request ~safe:true 1 "read"
        "Read count sectors (1 to 32) from sector lba: their bytes."
        read_args Wire.string;
      request 2 "write"
        "Write bytes (a whole number of sectors, up to 32) from sector lba."
        write_args Wire.unit;
      request 3 "flush"
        "Write what the device's cache holds to its medium (the driver also does it \
         by itself, half a second after the last write)."
        Wire.unit Wire.unit;
      request ~safe:true 4 "model"
        "What the device is, as it names itself (a USB drive's product, a disk's \
         model); \"\" if it does not say. A driver older than the request \
         refuses it."
        Wire.unit Wire.string;
      request 5 "eject"
        "The drive let go, to be taken out: what its cache holds written, its motor \
         stopped; every request fails from here, until it is plugged in again. Its \
         file service asks, once it has ended its own work. A drive that stays \
         refuses it."
        Wire.unit Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Info -> Wire.write w Wire.int 0
    | Read (lba, count) ->
      Wire.write w Wire.int 1; Wire.write w read_args (lba, count)
    | Write (lba, bytes) ->
      Wire.write w Wire.int 2; Wire.write w write_args (lba, bytes)
    | Flush -> Wire.write w Wire.int 3
    | Model -> Wire.write w Wire.int 4
    | Eject -> Wire.write w Wire.int 5

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Info
    | 1 -> let lba, count = Wire.read r read_args in
      Request (Read (lba, count))
    | 2 -> let lba, bytes = Wire.read r write_args in
      Request (Write (lba, bytes))
    | 3 -> Request Flush
    | 4 -> Request Model
    | 5 -> Request Eject
    | n -> raise (Wire.Error (Printf.sprintf "block: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Info -> Wire.int
    | Read _ -> Wire.string
    | Write _ -> Wire.unit
    | Flush -> Wire.unit
    | Model -> Wire.string
    | Eject -> Wire.unit
end

module I = Ipc.Make (Protocol)

type t = { client : I.client; size : int }

let call d r = I.call d.client r

let connect ?(service = "ata0") () =
  let client = I.connect service in
  { client; size = I.call client Info }

let sectors d = d.size

(* the convenience functions keep the old errors: Failure *)
let checked f =
  try f () with Ipc.Remote_error (s, m) -> failwith (Printf.sprintf "io: Block: %s: %s" s m)   (* (Fs.io, if a file service passes it on) *)

let read d lba count =
  let buf = Buffer.create (count * sector) in
  let rec go lba count =
    if count > 0 then begin
      let n = min count max_count in
      Buffer.add_string buf (checked (fun () -> call d (Read (lba, n))));
      go (lba + n) (count - n)
    end in
  go lba count;
  Buffer.contents buf

let write d lba bytes =
  if String.length bytes mod sector <> 0 then
    invalid_arg "Block.write: not a whole number of sectors";
  let rec go lba off =
    if off < String.length bytes then begin
      let n = min ((String.length bytes - off) / sector) max_count in
      checked (fun () -> call d (Write (lba, String.sub bytes off (n * sector))));
      go (lba + n) (off + n * sector)
    end in
  go lba 0

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

(* a disk's sectors are every file of it, whatever the file services refuse:
   only for the system's namespace (C's mynos_fromSystem; mynos-bn4n) *)
external namespace_raw : int -> int -> int -> int = "caml_mynos_namespace"

let serve name h =
  I.serve name { handle = fun caller r ->
      if namespace_raw 0 caller.Ipc.pid 0 <> 0 then failwith "denied: a disk's sectors are not for a confined program";
      h.handle caller r }
let answer = I.answer
let request_message = I.request_message
let read_reply = I.read_reply

let flush d = checked (fun () -> call d Flush)
