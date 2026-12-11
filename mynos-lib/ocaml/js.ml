(* JavaScript over typed IPC: see js.mli. The service is jsd
   (services/js/jsd.c), which follows the case numbers below. *)

type _ request =
  | Create : string -> int request
  | Eval : int * string * string -> (bool * string * string) request
  | Destroy : int -> unit request
  | Realm : int -> int request
  | Call : int * string * string -> (bool * string * string) request
  | Sweep : unit request
  | Contexts : int request

let context_f = Wire.(field "context" int)
let dom_f = Wire.(field "dom" string)
let eval_args = Wire.(triple (field "context" int) (field "code" string) (field "name" string))
let eval_reply = Wire.(triple (field "ok" bool) (field "value" string) (field "console" string))
let call_args = Wire.(triple (field "context" int) (field "entry" string) (field "args" string))

module Protocol = struct
  let id = "js/1"
  let summary =
    "JavaScript (jsd, in C: QuickJS-ng): contexts of their own, code run in them, console; \
     for Ariadne and any program."
  let requests = Ipc.[
      request 0 "create"
        "A JavaScript context of its own (a page's): its globals, console; its memory and run time limited. \
         dom: the service (dom/1) its __dom(op, ...args) calls, or \"\": none."
        dom_f context_f;
      request 1 "eval"
        "Run code (a script; name: its file, for the stack) in the context: whether it ended without an \
         exception, its value (or the exception, with the stack), and what console printed."
        eval_args eval_reply;
      request 2 "destroy" "Free a context." context_f Wire.unit;
      request 3 "realm"
        "A context in another's runtime (a realm of the same agent: a same-origin frame's, for Ariadne): \
         their objects pass between them (__realmGlobal(id), in each). Its number."
        context_f context_f;
      request 4 "call"
        "Call the context's entry (its global's property of the private name entry, __private's: one no \
         script of a page sees) with the arguments the array literal args makes; replied as eval."
        call_args eval_reply;
      request 5 "sweep"
        "Free the contexts of programs that have ended, and their media at mediad, now (jsd's own main \
         thread asks it once it sees one gone; any request does it at most once a second)."
        Wire.unit Wire.unit;
      request ~safe:true 6 "contexts"
        "How many contexts are open, once those of programs that have ended are freed (0: nobody uses \
         the service: init may put another provider in its place)."
        Wire.unit Wire.int ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    match r with
    | Create d -> case 0; Wire.write w dom_f d
    | Eval (c, code, name) -> case 1; Wire.write w eval_args (c, code, name)
    | Destroy c -> case 2; Wire.write w context_f c
    | Realm c -> case 3; Wire.write w context_f c
    | Call (c, e, a) -> case 4; Wire.write w call_args (c, e, a)
    | Sweep -> case 5; Wire.write w Wire.unit ()
    | Contexts -> case 6; Wire.write w Wire.unit ()

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request (Create (Wire.read r dom_f))
    | 1 -> let c, code, name = Wire.read r eval_args in Request (Eval (c, code, name))
    | 2 -> Request (Destroy (Wire.read r context_f))
    | 3 -> Request (Realm (Wire.read r context_f))
    | 4 -> let c, e, a = Wire.read r call_args in Request (Call (c, e, a))
    | 5 -> Wire.read r Wire.unit; Request Sweep
    | 6 -> Wire.read r Wire.unit; Request Contexts
    | n -> raise (Wire.Error (Printf.sprintf "js: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Create _ -> context_f
    | Eval _ -> eval_reply
    | Destroy _ -> Wire.unit
    | Realm _ -> context_f
    | Call _ -> eval_reply
    | Sweep -> Wire.unit
    | Contexts -> Wire.int
end

module I = Ipc.Make (Protocol)

type t = I.client

let connect () = I.connect "js"
let call = I.call

let contexts ?timeout () =
  let s = I.open_session (connect ()) in
  Fun.protect ~finally:(fun () -> I.close_session s) (fun () -> I.session_call ?timeout s Contexts)

type context = { js : t; id : int }

let create ?js ?(dom = "") () =
  let js = match js with Some j -> j | None -> connect () in
  { js; id = call js (Create dom) }

type result = { ok : bool; value : string; console : string }

let realm c = { js = c.js; id = call c.js (Realm c.id) }

let eval ?(name = "") c code =
  let ok, value, console = call c.js (Eval (c.id, code, name)) in
  { ok; value; console }

let run c entry args =
  let ok, value, console = call c.js (Call (c.id, entry, args)) in
  { ok; value; console }

(* (busy: the service has as many requests waiting as it can have, as when a
   page of twenty frames closes: asked again, or nobody ever frees it, nor the
   runtime it shares with its page, mynos-lqqb) *)
let rec destroy c =
  match call c.js (Destroy c.id) with
  | () | exception Ipc.Remote_error _ -> ()
  | exception Mynos.Error (_, code) when Mynos.error_name code = "busy" -> Mynos.sleep 0.1; destroy c
