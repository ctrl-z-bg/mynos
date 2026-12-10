(* time/1, the time from the network: see timed.mli. *)

type status = {
  synchronized : bool;
  server : string;
  offset : float;
  age : float;
  error : string;
}

type _ request =
  | Status : status request
  | Sync : status request

let status_codec =
  Wire.(conv
          (fun s -> ((s.synchronized, s.server, s.offset), (s.age, s.error)))
          (fun ((synchronized, server, offset), (age, error)) ->
             { synchronized; server; offset; age; error })
          (pair
             (triple (field "synchronized" bool) (field "server" string) (field "offset" float))
             (pair (field "age" float) (field "error" string))))

module Protocol = struct
  let id = "time/1"
  let summary =
    "The time from the network (timed): the clock set by NTP servers when the network \
     is up, and each hour."
  let requests = Ipc.[
      request ~safe:true 0 "status"
        "Whether a server set the clock or found it right, which, how far behind it was \
         (seconds), how long ago (seconds), and why the last try failed, if it did."
        Wire.unit status_codec;
      request 1 "sync" "Ask the servers now, and set the clock: the status after."
        Wire.unit status_codec ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    Wire.write w Wire.int (match r with Status -> 0 | Sync -> 1)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Status
    | 1 -> Request Sync
    | n -> raise (Wire.Error (Printf.sprintf "time: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Status -> status_codec
    | Sync -> status_codec
end

module I = Ipc.Make (Protocol)

let call r = I.call (I.connect "time") r
let status () = call Status
let sync () = call Sync

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
let serve h = I.serve "time" h
