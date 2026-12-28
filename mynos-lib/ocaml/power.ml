(* Turning the machine off: see power.mli. *)

type people = { at_once : bool; others : (string * string) list; admins : string list }

type _ request =
  | Shutdown : unit request
  | Reboot : unit request
  | People : people request
  | Allowed : bool * string * string -> unit request

let people =
  Wire.(conv (fun p -> (p.at_once, p.others, p.admins)) (fun (at_once, others, admins) -> { at_once; others; admins })
          (triple (field "at_once" bool)
             (field "others" (list (pair (field "name" string) (field "what" string))))
             (field "admins" (list string))))
let allowed_args = Wire.(triple (field "restart" bool) (field "name" string) (field "password" string))

module Protocol = struct
  let id = "power/1"
  let summary = "The machine's power (init): turn it off, or restart it."
  let requests = Ipc.[
      request 0 "shutdown" "End the graphical session, then turn the machine off."
        Wire.unit Wire.unit;
      request 1 "reboot" "End the graphical session, then restart the machine."
        Wire.unit Wire.unit;
      request ~safe:true 2 "people"
        "Whether the caller's shutdown would be done at once; who else is in, and with what; \
         the administrators who have a password."
        Wire.unit people;
      request 3 "allowed"
        "The machine turned off, or restarted, with an administrator's name and password, for \
         who is none."
        allowed_args Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Shutdown -> Wire.write w Wire.int 0
    | Reboot -> Wire.write w Wire.int 1
    | People -> Wire.write w Wire.int 2
    | Allowed (restart, name, password) ->
      Wire.write w Wire.int 3; Wire.write w allowed_args (restart, name, password)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Shutdown
    | 1 -> Request Reboot
    | 2 -> Request People
    | 3 -> let a, n, p = Wire.read r allowed_args in Request (Allowed (a, n, p))
    | n -> raise (Wire.Error (Printf.sprintf "power: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Shutdown -> Wire.unit
    | Reboot -> Wire.unit
    | People -> people
    | Allowed _ -> Wire.unit
end

module I = Ipc.Make (Protocol)

let call r = I.call (I.connect "power") r
let shutdown () = call Shutdown
let reboot () = call Reboot

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
(* (each request apart: one that waits for an administrator keeps no other) *)
let serve h = I.serve_sessions ~spawn:(fun f -> ignore (Domain.spawn f)) "power" h
