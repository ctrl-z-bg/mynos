(* registry/1, the protocol of the name registry: see registry.mli. *)

type _ request =
  | Register : string -> int request
  | Lookup : string -> int request
  | List : (string * int * int) list request
  | Keep : string -> unit request
  | Unregister : string -> unit request
  | Allow : int * string list -> unit request
  | Opened : (string * int * int) list request

let name = Wire.(field "name" string)
let fence = Wire.(pair (field "ns" int) (field "names" (list string)))
let entries = Wire.(list (triple (field "name" string) (field "port" int) (field "owner" int)))
let opened = Wire.(list (triple (field "name" string) (field "user" int) (field "owner" int)))

module Protocol = struct
  let id = "registry/1"
  let summary =
    "The names of the services (the registry, in C since 2002): a name gives a \
     port to connect to. The registry itself answers at a well-known port."
  let requests = Ipc.[
      request 0 "register"
        "Register a name: a new port, the caller's; the name is the caller's while \
         it runs. No \"@\" in it." name Wire.int;
      request ~safe:true 1 "lookup"
        "The port of a name: the caller's user's or the system's. NAME@NUMBER: that user's, \
         if its program opened it to the others." name Wire.int;
      request ~safe:true 2 "list"
        "Every name the caller sees (its namespace's and the system's), with its port and \
         the process that registered it." Wire.unit entries;
      request 3 "keep"
        "Keep a name: from now on only the caller's children may register it (init's, for a \
         service with more than one provider). For a process with the io privilege."
        name Wire.unit;
      request 4 "unregister"
        "Give a name back: only the process that registered it; its port stays the \
         caller's (to free)." name Wire.unit;
      request 5 "allow"
        "The services a confined namespace may look up: the others are not there for it, \
         and the kernel refuses their ports. For mountd, which reads the profile."
        fence Wire.unit;
      request ~safe:true 6 "opened"
        "The names the users' programs opened to the other users, whose each is (a user's \
         number) and the process that registered it: looked up as NAME@NUMBER." Wire.unit opened ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Register n -> Wire.write w Wire.int 0; Wire.write w name n
    | Lookup n -> Wire.write w Wire.int 1; Wire.write w name n
    | List -> Wire.write w Wire.int 2; Wire.write w Wire.unit ()
    | Keep n -> Wire.write w Wire.int 3; Wire.write w name n
    | Unregister n -> Wire.write w Wire.int 4; Wire.write w name n
    | Allow (ns, l) -> Wire.write w Wire.int 5; Wire.write w fence (ns, l)
    | Opened -> Wire.write w Wire.int 6; Wire.write w Wire.unit ()

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request (Register (Wire.read r name))
    | 1 -> Request (Lookup (Wire.read r name))
    | 2 -> Wire.read r Wire.unit; Request List
    | 3 -> Request (Keep (Wire.read r name))
    | 4 -> Request (Unregister (Wire.read r name))
    | 5 -> let ns, l = Wire.read r fence in Request (Allow (ns, l))
    | 6 -> Wire.read r Wire.unit; Request Opened
    | n -> raise (Wire.Error (Printf.sprintf "registry: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Register _ -> Wire.int
    | Lookup _ -> Wire.int
    | List -> entries
    | Keep _ -> Wire.unit
    | Unregister _ -> Wire.unit
    | Allow _ -> Wire.unit
    | Opened -> opened
end

module I = Ipc.Make (Protocol)

let call r = I.call (I.connect "registry") r
