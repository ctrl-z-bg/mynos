(* The services init supervises: see supervisor.mli. *)

type info = {
  name : string;
  command : string;
  package : string;
  pid : int;
  state : string;
}

type detail = {
  info : info;
  essential : bool;
  driver : bool;
  at_boot : bool;
  default_boot : bool;
  since : float;
  restarts : int;
  needs : string list;
  needed_by : string list;
}

type _ request =
  | List : info list request
  | Start : string -> info list request
  | Stop : string -> info list request
  | Restart : string -> info list request
  | Details : detail list request
  | On : string -> detail list request
  | Off : string -> detail list request
  | Default : string -> detail list request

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

let info1 =
  Wire.(conv
          (fun i -> ((i.name, i.command, i.package), (i.pid, i.state)))
          (fun ((name, command, package), (pid, state)) -> { name; command; package; pid; state })
          (pair
             (triple (field "name" string) (field "command" string) (field "package" string))
             (pair (field "pid" int) (field "state" string))))

let details =
  Wire.(list (conv
                (fun d -> (d.info, ((d.essential, d.driver, (d.at_boot, d.default_boot)),
                                    ((d.since, d.restarts), (d.needs, d.needed_by)))))
                (fun (info, ((essential, driver, (at_boot, default_boot)),
                             ((since, restarts), (needs, needed_by)))) ->
                   { info; essential; driver; at_boot; default_boot; since; restarts; needs;
                     needed_by })
                (pair info1
                   (pair
                      (triple (field "essential" bool) (field "driver" bool)
                         (pair (field "at_boot" bool) (field "default_boot" bool)))
                      (pair
                         (pair (field "since" float) (field "restarts" int))
                         (pair (field "needs" (list string)) (field "needed_by" (list string))))))))

module Protocol = struct
  let id = "supervisor/1"
  let summary =
    "The services init supervises: the system's (init.rc) and the packages' \
     (/usr/local/pkg/services); what starts at boot (/etc/services). The essential ones \
     (init.rc's first phase, the shell) can be restarted only; the others stopped too; \
     the drivers turned on or off at boot only."
  let requests = Ipc.[
      request ~safe:true 0 "list"
        "Every service: its name, its command line, its package (empty: the system's), \
         its pid (0: not running), its state." Wire.unit infos;
      request 1 "start" "Start a service, if it is not running; the reply when it is ready."
        name infos;
      request 2 "stop" "End a service that is not essential, until it is started again or \
                        the next boot."
        name infos;
      request 3 "restart" "End a service and start it again, from its file as it is now."
        name infos;
      request ~safe:true 4 "details"
        "Every service, with whether it is essential or a driver, whether it starts at boot \
         and by default, since when it runs (seconds since boot), its restarts, what it \
         needs and what needs it." Wire.unit details;
      request 5 "on" "Start it at boot (/etc/services), from the next boot." name details;
      request 6 "off" "Do not start it at boot (/etc/services), from the next boot: not an \
                       essential one." name details;
      request 7 "default" "At boot as the system or its package says (its line out of \
                           /etc/services)." name details ]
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
    | Details -> Wire.write w Wire.int 4; Wire.write w Wire.unit ()
    | On s -> named 5 s
    | Off s -> named 6 s
    | Default s -> named 7 s

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Wire.read r Wire.unit; Request List
    | 1 -> Request (Start (Wire.read r name))
    | 2 -> Request (Stop (Wire.read r name))
    | 3 -> Request (Restart (Wire.read r name))
    | 4 -> Wire.read r Wire.unit; Request Details
    | 5 -> Request (On (Wire.read r name))
    | 6 -> Request (Off (Wire.read r name))
    | 7 -> Request (Default (Wire.read r name))
    | n -> raise (Wire.Error (Printf.sprintf "supervisor: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | List -> infos
    | Start _ -> infos
    | Stop _ -> infos
    | Restart _ -> infos
    | Details -> details
    | On _ -> details
    | Off _ -> details
    | Default _ -> details
end

module I = Ipc.Make (Protocol)

let call r = I.call (I.connect "supervisor") r
let exit_no_device = 69

let list () = call List
let start s = call (Start s)
let stop s = call (Stop s)
let restart s = call (Restart s)
let details () = call Details
let on s = call (On s)
let off s = call (Off s)
let default s = call (Default s)

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
let serve h = I.serve "supervisor" h
