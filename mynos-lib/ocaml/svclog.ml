(* Each service's output, kept by logd: see svclog.mli. *)

type _ request =
  | Lines : string * int -> string list request
  | Name : int * string -> unit request
  | Names : string list request

module Protocol = struct
  let id = "svclog/1"
  let summary =
    "Each service's output, kept by logd: the services init starts after the disk and the \
     packages' write to logd's console service, log; their last lines here, all of them in \
     /var/log/services/NAME.log."
  let lines_args = Wire.(pair (field "name" string) (field "n" int))
  let name_args = Wire.(pair (field "pid" int) (field "name" string))
  let requests = Ipc.[
      request ~safe:true 0 "lines" "A service's last n lines (0: all that are kept), the oldest first."
        lines_args Wire.(list string);
      request 1 "name" "init's: the process pid is the service name." name_args Wire.unit;
      request ~safe:true 2 "names" "The services that wrote something, this boot." Wire.unit
        Wire.(list string) ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Lines (n, k) -> Wire.write w Wire.int 0; Wire.write w lines_args (n, k)
    | Name (p, n) -> Wire.write w Wire.int 1; Wire.write w name_args (p, n)
    | Names -> Wire.write w Wire.int 2; Wire.write w Wire.unit ()

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> let n, k = Wire.read r lines_args in Request (Lines (n, k))
    | 1 -> let p, n = Wire.read r name_args in Request (Name (p, n))
    | 2 -> Wire.read r Wire.unit; Request Names
    | n -> raise (Wire.Error (Printf.sprintf "svclog: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Lines _ -> Wire.(list string)
    | Name _ -> Wire.unit
    | Names -> Wire.(list string)
end

module I = Ipc.Make (Protocol)

let call r = I.call (I.connect "svclog") r
let lines ?(n = 0) s = call (Lines (s, n))
let name pid s = call (Name (pid, s))
let names () = call Names

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
let serve h = I.serve "svclog" h
