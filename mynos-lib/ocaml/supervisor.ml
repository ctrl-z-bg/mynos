(* The services init supervises: see supervisor.mli. *)

type info = {
  name : string;
  command : string;
  package : string;
  pid : int;
  state : string;
}

type _ request =
  | List : info list request
  | Start : string -> info list request
  | Stop : string -> info list request
  | Restart : string -> info list request

let name = Wire.(field "name" string)

let infos =
  Wire.(list (conv
                (fun i -> ((i.name, i.command, i.package), (i.pid, i.state)))
                (fun ((name, command, package), (pid, state)) ->
                   { name; command; package; pid; state })
                (pair
                   (triple (field "name" string) (field "command" string)
                      (field "package" string))
                   (pair (field "pid" int) (field "state" string)))))

module Protocol = struct
  let id = "supervisor/1"
  let summary =
    "The services init supervises: the system's (init.rc) and the packages' \
     (/usr/local/pkg/services). The system's can be restarted, the packages' stopped too; \
     not the drivers."
  let requests = Ipc.[
      request ~safe:true 0 "list"
        "Every service: its name, its command line, its package (empty: the system's), \
         its pid (0: not running), its state." Wire.unit infos;
      request 1 "start" "Start a service, if it is not running; the reply when it is ready."
        name infos;
      request 2 "stop" "End a package's service, until it is started again or the next boot."
        name infos;
      request 3 "restart" "End a service and start it again, from its file as it is now."
        name infos ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let named n s = Wire.write w Wire.int n; Wire.write w name s in
    match r with
    | List -> Wire.write w Wire.int 0; Wire.write w Wire.unit ()
    | Start s -> named 1 s
    | Stop s -> named 2 s
    | Restart s -> named 3 s

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Wire.read r Wire.unit; Request List
    | 1 -> Request (Start (Wire.read r name))
    | 2 -> Request (Stop (Wire.read r name))
    | 3 -> Request (Restart (Wire.read r name))
    | n -> raise (Wire.Error (Printf.sprintf "supervisor: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | List -> infos
    | Start _ -> infos
    | Stop _ -> infos
    | Restart _ -> infos
end

module I = Ipc.Make (Protocol)

let call r = I.call (I.connect "supervisor") r
let list () = call List
let start s = call (Start s)
let stop s = call (Stop s)
let restart s = call (Restart s)

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
let serve h = I.serve "supervisor" h
