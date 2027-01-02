(* time/1, the time from the network: see timed.mli. *)

type status = {
  synchronized : bool;
  server : string;
  offset : float;
  age : float;
  error : string;
}

type zone = { name : string; short : string; ahead : int }

type _ request =
  | Status : status request
  | Sync : status request
  | Zone : zone request
  | Set_zone : string -> unit request

let status_codec =
  Wire.(conv
          (fun s -> ((s.synchronized, s.server, s.offset), (s.age, s.error)))
          (fun ((synchronized, server, offset), (age, error)) ->
             { synchronized; server; offset; age; error })
          (pair
             (triple (field "synchronized" bool) (field "server" string) (field "offset" float))
             (pair (field "age" float) (field "error" string))))

let zone_codec =
  Wire.(conv (fun z -> (z.name, z.short, z.ahead)) (fun (name, short, ahead) -> { name; short; ahead })
          (triple (field "name" string) (field "short" string) (field "ahead" int)))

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
        Wire.unit status_codec;
      request ~safe:true 2 "zone"
        "The machine's time zone: its name (Europe/Rome), what it is called today (CET), and how far \
         ahead of UTC it is now (seconds)."
        Wire.unit zone_codec;
      request 3 "set_zone" "Another time zone for the machine, by its name in /share/zoneinfo: an administrator's."
        (Wire.field "name" Wire.string) Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    match r with
    | Status -> case 0
    | Sync -> case 1
    | Zone -> case 2
    | Set_zone name -> case 3; Wire.write w Wire.string name

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Status
    | 1 -> Request Sync
    | 2 -> Request Zone
    | 3 -> Request (Set_zone (Wire.read r Wire.string))
    | n -> raise (Wire.Error (Printf.sprintf "time: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Status -> status_codec
    | Sync -> status_codec
    | Zone -> zone_codec
    | Set_zone _ -> Wire.unit
end

module I = Ipc.Make (Protocol)

let call r = I.call (I.connect "time") r
let status () = call Status
let sync () = call Sync
let zone () = call Zone
let set_zone name = call (Set_zone name)

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
let serve h = I.serve "time" h
