(* Confirmations as a service: see approvals.mli. The service is approvalsd
   (services/approvals/approvalsd.ml). *)

type answer = Yes | No | All

type pending = { id : int; asker : string; task : string; action : string; since : float }

type _ request =
  | Ask : string * string * string * float -> answer option request
  | Pending : pending list request
  | Wait : int * float -> pending list request
  | Answer : int * answer -> unit request

let answer_codec =
  Wire.(variant [
      case ~name:"yes" 0 unit (fun () -> Yes) (function Yes -> Some () | _ -> None);
      case ~name:"no" 1 unit (fun () -> No) (function No -> Some () | _ -> None);
      case ~name:"all" 2 unit (fun () -> All) (function All -> Some () | _ -> None) ])

let pending_codec =
  Wire.(conv
          (fun p -> ((p.id, p.asker), (p.task, p.action, p.since)))
          (fun ((id, asker), (task, action, since)) -> { id; asker; task; action; since })
          (pair (pair (field "id" int) (field "asker" string))
             (triple (field "task" string) (field "action" string) (field "since" float))))

let ask_args =
  Wire.(pair (triple (field "asker" string) (field "task" string) (field "action" string))
          (field "timeout" float))
let wait_args = Wire.(pair (field "id" int) (field "timeout" float))
let answer_args = Wire.(pair (field "id" int) (field "answer" answer_codec))

module Protocol = struct
  let id = "approvals/1"
  let summary =
    "Confirmations (approvalsd): what agents and programs ask a person before they \
     change things, waiting for the answer; the list of what waits, and the answers."
  let requests = Ipc.[
      request 0 "ask"
        "Asks a person (asker, what task, what action) and waits for the answer, at most \
         timeout seconds (0: as long as it takes); none if none came."
        ask_args (Wire.option answer_codec);
      request ~safe:true 1 "pending" "What waits for an answer, oldest first."
        Wire.unit (Wire.list pending_codec);
      request ~safe:true 2 "wait"
        "What waits with an id above id, as soon as there is some, or nothing after \
         timeout seconds."
        wait_args (Wire.list pending_codec);
      request 3 "answer" "A person's answer (yes, no, all: yes to the rest of the task) \
                          to a request that waits."
        answer_args Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Ask (a, t, x, s) -> Wire.write w Wire.int 0; Wire.write w ask_args ((a, t, x), s)
    | Pending -> Wire.write w Wire.int 1
    | Wait (i, s) -> Wire.write w Wire.int 2; Wire.write w wait_args (i, s)
    | Answer (i, a) -> Wire.write w Wire.int 3; Wire.write w answer_args (i, a)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> let (a, t, x), s = Wire.read r ask_args in Request (Ask (a, t, x, s))
    | 1 -> Request Pending
    | 2 -> let i, s = Wire.read r wait_args in Request (Wait (i, s))
    | 3 -> let i, a = Wire.read r answer_args in Request (Answer (i, a))
    | n -> raise (Wire.Error (Printf.sprintf "approvals: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Ask _ -> Wire.option answer_codec
    | Pending -> Wire.list pending_codec
    | Wait _ -> Wire.list pending_codec
    | Answer _ -> Wire.unit
end

module I = Ipc.Make (Protocol)

type t = I.client

let connect ?(service = "approvals") () = I.connect service
let call = I.call

let answer_name = function Yes -> "yes" | No -> "no" | All -> "all"

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

let serve ~spawn name h = I.serve_sessions ~spawn name h
