(* Agents that work together: see agents.mli. The service is agentd
   (services/agentd/agentd.ml). *)

type task = {
  goal : string;
  profile : string;
  max_tokens : int;
  max_cost : float;
  pre_authorized : bool;
  lease : float;
  depth : int;
}

type event = Said of string | Action of string | Result of string * bool | Note of string

type state = Running | Done | Stopped | Cancelled

type status = {
  id : int;
  goal_of : string;
  asker : string;
  state : state;
  tokens_in : int;
  tokens_out : int;
}

type card = {
  machine : string;
  processor : string;
  profiles : (string * bool) list;
  running : int;
  free_mb : int;
}

type call = {
  need : string;
  sees : bool;
  budget_tokens : int;
  budget_cost : float;
}

type offer = {
  offer_id : int;
  by : string;
  model : string;
  sees_pictures : bool;
  price : float;
  load : int;
  memory : int;
  held : float;
}

type bid = Offer of offer | Decline of string

type _ request =
  | Card : card request
  | Delegate : task -> int request
  | Events : int * int * float -> (event list * state) request
  | Status : int -> status request
  | Tasks : status list request
  | Cancel : int -> unit request
  | Call : call -> bid request
  | Accept : int * task -> int request
  | Reject : int -> unit request
  | Stop : string -> int request
  | Tell : int * string -> unit request

let task_codec =
  Wire.(conv
          (fun t -> ((t.goal, t.profile), (t.max_tokens, t.max_cost),
                     (t.pre_authorized, t.lease, t.depth)))
          (fun ((goal, profile), (max_tokens, max_cost), (pre_authorized, lease, depth)) ->
             { goal; profile; max_tokens; max_cost; pre_authorized; lease; depth })
          (triple (pair (field "goal" string) (field "profile" string))
             (pair (field "max_tokens" int) (field "max_cost" float))
             (triple (field "pre_authorized" bool) (field "lease" float) (field "depth" int))))

let event_codec =
  Wire.(variant [
      case ~name:"said" 0 string (fun s -> Said s) (function Said s -> Some s | _ -> None);
      case ~name:"action" 1 string (fun s -> Action s) (function Action s -> Some s | _ -> None);
      case ~name:"result" 2 (pair (field "text" string) (field "error" bool))
        (fun (t, e) -> Result (t, e)) (function Result (t, e) -> Some (t, e) | _ -> None);
      case ~name:"note" 3 string (fun s -> Note s) (function Note s -> Some s | _ -> None) ])

let state_codec =
  Wire.(variant [
      case ~name:"running" 0 unit (fun () -> Running) (function Running -> Some () | _ -> None);
      case ~name:"done" 1 unit (fun () -> Done) (function Done -> Some () | _ -> None);
      case ~name:"stopped" 2 unit (fun () -> Stopped) (function Stopped -> Some () | _ -> None);
      case ~name:"cancelled" 3 unit (fun () -> Cancelled) (function Cancelled -> Some () | _ -> None) ])

let status_codec =
  Wire.(conv
          (fun s -> ((s.id, s.goal_of, s.asker), (s.state, s.tokens_in, s.tokens_out)))
          (fun ((id, goal_of, asker), (state, tokens_in, tokens_out)) ->
             { id; goal_of; asker; state; tokens_in; tokens_out })
          (pair (triple (field "id" int) (field "goal" string) (field "asker" string))
             (triple (field "state" state_codec) (field "tokens_in" int) (field "tokens_out" int))))

let card_codec =
  Wire.(conv
          (fun c -> ((c.machine, c.processor), (c.profiles, c.running, c.free_mb)))
          (fun ((machine, processor), (profiles, running, free_mb)) ->
             { machine; processor; profiles; running; free_mb })
          (pair (pair (field "machine" string) (field "processor" string))
             (triple (field "profiles" (list (pair (field "name" string) (field "images" bool))))
                (field "running" int) (field "free_mb" int))))

let call_codec =
  Wire.(conv
          (fun c -> ((c.need, c.sees), (c.budget_tokens, c.budget_cost)))
          (fun ((need, sees), (budget_tokens, budget_cost)) -> { need; sees; budget_tokens; budget_cost })
          (pair (pair (field "need" string) (field "sees" bool))
             (pair (field "budget_tokens" int) (field "budget_cost" float))))

let offer_codec =
  Wire.(conv
          (fun o -> ((o.offer_id, o.by, o.model), (o.sees_pictures, o.price),
                     (o.load, o.memory, o.held)))
          (fun ((offer_id, by, model), (sees_pictures, price), (load, memory, held)) ->
             { offer_id; by; model; sees_pictures; price; load; memory; held })
          (triple (triple (field "offer" int) (field "by" string) (field "model" string))
             (pair (field "sees" bool) (field "price" float))
             (triple (field "load" int) (field "free_mb" int) (field "held" float))))

let bid_codec =
  Wire.(variant [
      case ~name:"offer" 0 offer_codec (fun o -> Offer o) (function Offer o -> Some o | _ -> None);
      case ~name:"decline" 1 string (fun s -> Decline s) (function Decline s -> Some s | _ -> None) ])

let accept_args = Wire.(pair (field "offer" int) (field "task" task_codec))

let tell_args = Wire.(pair (field "id" int) (field "text" string))

let events_args = Wire.(triple (field "id" int) (field "from" int) (field "timeout" float))
let events_reply = Wire.(pair (field "events" (list event_codec)) (field "state" state_codec))
let id_f = Wire.(field "id" int)

module Protocol = struct
  let id = "agent/1"
  let summary =
    "A machine's agent (agentd): tasks given to it, carried out there with its tools and \
     model, within a budget; its actions confirmed by its owner."
  let requests = Ipc.[
      request ~safe:true 0 "card" "What this machine offers: its name, processor, models, \
                                   tasks running, free memory." Wire.unit card_codec;
      request 1 "delegate" "A task to carry out here (a budget is needed): its id."
        task_codec Wire.int;
      request ~safe:true 2 "events"
        "A task's events from the nth, waiting at most timeout seconds for one, and its \
         state; asking renews its lease."
        events_args events_reply;
      request ~safe:true 3 "status" "A task's state and cost; asking renews its lease."
        id_f status_codec;
      request ~safe:true 4 "tasks" "The tasks here, of every asker." Wire.unit (Wire.list status_codec);
      request 5 "cancel" "A task stopped." id_f Wire.unit;
      request ~safe:true 6 "call"
        "A call for offers (a contract net): what a task needs and its budget; this \
         machine's offer, held a while (its model, what the budget may cost here, its \
         load), or why it declines."
        call_codec bid_codec;
      request 7 "accept" "A task given against an offer of this machine's, its budget no \
                          larger than called for: its id."
        accept_args Wire.int;
      request ~safe:true 8 "reject" "An offer not taken." id_f Wire.unit;
      request 9 "stop"
        "Stop everything: every task here cancelled, offers dropped, new ones refused a \
         while; passed on to every machine's agent reachable, once (the stop's id). \
         The tasks stopped here."
        Wire.(field "stop" string) Wire.int;
      request 10 "tell" "A message for a running task: given to its model with its next \
                         tool's result."
        tell_args Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Card -> Wire.write w Wire.int 0
    | Delegate t -> Wire.write w Wire.int 1; Wire.write w task_codec t
    | Events (i, n, s) -> Wire.write w Wire.int 2; Wire.write w events_args (i, n, s)
    | Status i -> Wire.write w Wire.int 3; Wire.write w id_f i
    | Tasks -> Wire.write w Wire.int 4
    | Cancel i -> Wire.write w Wire.int 5; Wire.write w id_f i
    | Call c -> Wire.write w Wire.int 6; Wire.write w call_codec c
    | Accept (o, t) -> Wire.write w Wire.int 7; Wire.write w accept_args (o, t)
    | Reject o -> Wire.write w Wire.int 8; Wire.write w id_f o
    | Stop s -> Wire.write w Wire.int 9; Wire.write w Wire.string s
    | Tell (i, t) -> Wire.write w Wire.int 10; Wire.write w tell_args (i, t)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Card
    | 1 -> Request (Delegate (Wire.read r task_codec))
    | 2 -> let i, n, s = Wire.read r events_args in Request (Events (i, n, s))
    | 3 -> Request (Status (Wire.read r id_f))
    | 4 -> Request Tasks
    | 5 -> Request (Cancel (Wire.read r id_f))
    | 6 -> Request (Call (Wire.read r call_codec))
    | 7 -> let o, t = Wire.read r accept_args in Request (Accept (o, t))
    | 8 -> Request (Reject (Wire.read r id_f))
    | 9 -> Request (Stop (Wire.read r Wire.string))
    | 10 -> let i, t = Wire.read r tell_args in Request (Tell (i, t))
    | n -> raise (Wire.Error (Printf.sprintf "agent: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Card -> card_codec
    | Delegate _ -> Wire.int
    | Events _ -> events_reply
    | Status _ -> status_codec
    | Tasks -> Wire.list status_codec
    | Cancel _ -> Wire.unit
    | Call _ -> bid_codec
    | Accept _ -> Wire.int
    | Reject _ -> Wire.unit
    | Stop _ -> Wire.int
    | Tell _ -> Wire.unit
end

module I = Ipc.Make (Protocol)

type t = I.client

let connect ?(service = "agent") () = I.connect service
let call = I.call

let state_name = function
  | Running -> "running" | Done -> "done" | Stopped -> "stopped" | Cancelled -> "cancelled"

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

let serve ~spawn name h = I.serve_sessions ~spawn name h

(* ---- working with others ---- *)

let max_depth = 3

(* the agents reachable: this machine's, and each one imported *)
let services () =
  "agent" :: (match Mynos.registered () with
      | l -> List.filter_map (fun (n, _, _) ->
          if String.ends_with ~suffix:"/agent" n then Some n else None) l
      | exception _ -> [])

let name_of service = if service = "agent" then "here" else Filename.dirname service

let service_of name = if name = "" || name = "here" then "agent" else name ^ "/agent"

let peers () =
  List.filter_map (fun service ->
      match call (connect ~service ()) Card with
      | c -> Some (name_of service, c)
      | exception _ -> None) (services ())

let error_text = function
  | Ipc.Remote_error (_, m) | Failure m -> m
  | Mynos.Error _ -> "no agent there (agentd)"
  | e -> Printexc.to_string e

(* the calls at once, each in a domain of its own (a small minor heap:
   the agent's memory is counted; no threads.cma in agent.byte); who has
   not answered within [wait] seconds is left out (its offer, held there
   a while, is dropped) *)
let call_for_offers ?among ?(wait = 5.) c =
  let names = match among with Some l -> List.map service_of l | None -> services () in
  let lock = Mutex.create () in
  let bids = ref [] in
  let ask service =
    Gc.set { (Gc.get ()) with Gc.minor_heap_size = 32768 };
    let b = match call (connect ~service ()) (Call c) with
      | b -> b
      | exception e -> Decline (error_text e) in
    Mutex.protect lock (fun () -> bids := (name_of service, b) :: !bids) in
  List.iter (fun s -> ignore (Domain.spawn (fun () -> ask s))) names;
  let deadline = Mynos.uptime () +. wait in
  let rec gather () =
    let n = Mutex.protect lock (fun () -> List.length !bids) in
    if n < List.length names && Mynos.uptime () < deadline then (Mynos.sleep 0.05; gather ()) in
  gather ();
  let got = Mutex.protect lock (fun () -> !bids) in
  List.map (fun s -> let n = name_of s in
             (n, Option.value (List.assoc_opt n got) ~default:(Decline "no answer in time")))
    names

let reject_others ?keep offers =
  List.iter (fun (m, b) -> match b with
      | Offer o when keep <> Some (m, o.offer_id) ->
        (try call (connect ~service:(service_of m) ()) (Reject o.offer_id) with _ -> ())
      | _ -> ()) offers

let follow a id on_event =
  let last = ref "" in
  let rec go n =
    let evs, state = call a (Events (id, n, 20.)) in
    List.iter (fun e -> (match e with Said s -> last := s | _ -> ()); on_event e) evs;
    if state = Running then go (n + List.length evs) else state in
  let state = go 0 in
  let s = call a (Status id) in
  (state, !last, s.tokens_in + s.tokens_out)

let task_of ?(max_tokens = 0) ?(max_cost = 0.) ?(profile = "") ?(lease = 60.) ?(depth = 0) goal =
  { goal; profile; max_tokens; max_cost; pre_authorized = false; lease; depth }

(* the machine or its agent cannot be reached, or went away while the
   task ran: not a refusal, nor the task's own end (mynos-hhmr.15) *)
let lost = function
  | Mynos.Error _ -> true
  | Ipc.Remote_error (_, m) ->
    not (List.exists (fun p -> String.starts_with ~prefix:p m)
           [ "busy"; "not_allowed"; "invalid"; "everything was stopped" ])
  | _ -> false

let delegate_to ?(instead = []) ?(max_tokens = 20000) ?(max_cost = 0.) ?(profile = "")
    ?(lease = 60.) ?(depth = 0) ?(on_event = fun _ -> ()) machine goal =
  let rec go = function
    | [] -> assert false
    | m :: rest ->
      match
        let a = connect ~service:(service_of m) () in
        let id = call a (Delegate (task_of ~max_tokens ~max_cost ~profile ~lease ~depth goal)) in
        follow a id on_event
      with
      | state, words, _ -> (m, state, words)
      | exception e when rest <> [] && lost e ->
        on_event (Note (Printf.sprintf "%s: %s; handed to %s instead" m (error_text e)
                          (List.hd rest)));
        go rest in
  go (machine :: List.filter (( <> ) machine) instead)

let delegate ?(service = "agent") ?max_tokens ?max_cost ?profile ?lease ?depth ?on_event goal =
  let _, state, words =
    delegate_to ?max_tokens ?max_cost ?profile ?lease ?depth ?on_event (name_of service) goal in
  (state, words)

(* the tasks this program gave each machine against an offer, not
   ended yet: counted with the machine's load when it chooses again, so
   that parts called for together spread (mynos-hhmr.15: they all saw
   the same loads, and went where the most memory was free). agentd
   leaves them out of the load it says to this program, so that each is
   counted once, started or not (mynos-0ffz) *)
let pending : (string, int) Hashtbl.t = Hashtbl.create 8
let pending_lock = Mutex.create ()

let given m = Option.value (Hashtbl.find_opt pending m) ~default:0

let count_given m = Mutex.protect pending_lock (fun () -> Hashtbl.replace pending m (given m + 1))

let given_back m =
  Mutex.protect pending_lock (fun () -> Hashtbl.replace pending m (max 0 (given m - 1)))

(* the task given and followed, by who has counted it *)
let accept_counted ?(lease = 60.) ?(depth = 0) ?(on_event = fun _ -> ()) machine (o : offer) c =
  let a = connect ~service:(service_of machine) () in
  let id = call a (Accept (o.offer_id, task_of ~max_tokens:c.budget_tokens
                                          ~max_cost:c.budget_cost ~lease ~depth c.need)) in
  follow a id on_event

let accept ?lease ?depth ?on_event m o c =
  count_given m;
  Fun.protect ~finally:(fun () -> given_back m) (fun () -> accept_counted ?lease ?depth ?on_event m o c)

(* the asker's choice among offers: the cheapest for the budget, then
   the least loaded (with what this program gave it already), then the
   most free memory *)
let choose offers =
  let os = List.filter_map (fun (m, b) -> match b with Offer o -> Some (m, o) | _ -> None) offers in
  match List.sort (fun (m, a) (n, b) ->
      compare (a.price, a.load + given m, - a.memory) (b.price, b.load + given n, - b.memory)) os with
  | [] -> None
  | x :: _ -> Some x

let best offers = Mutex.protect pending_lock (fun () -> choose offers)

(* chosen and counted at once *)
let take_best offers =
  Mutex.protect pending_lock (fun () ->
      match choose offers with
      | Some (m, _) as x -> Hashtbl.replace pending m (given m + 1); x
      | None -> None)

let declines offers =
  String.concat "; " (List.filter_map (fun (m, b) -> match b with
      | Decline why -> Some (m ^ ": " ^ why) | Offer _ -> None) offers)

(* a machine that declined as busy, asked again if the best offer comes
   from one with more of this program's tasks. A machine holds no more
   offers than the tasks it may run: of parts called for together the
   last finds it full of offers for the others, most of them dropped a
   moment later, and was left with the machine that had the most
   (mynos-0ffz). Twice at most: it may be busy with others' work *)
let ask_again c offers =
  let rec go n offers =
    let fewer = Mutex.protect pending_lock (fun () ->
        match choose offers with
        | None -> []
        | Some (m, o) ->
          List.filter_map (fun (x, b) -> match b with
              | Decline why when String.starts_with ~prefix:"busy" why
                              && given x < o.load + given m -> Some x
              | _ -> None) offers) in
    if n = 0 || fewer = [] then offers
    else begin
      Mynos.sleep 0.2;
      let news = call_for_offers ~among:fewer c in
      go (n - 1) (List.map (fun (m, b) -> (m, Option.value (List.assoc_opt m news) ~default:b)) offers)
    end in
  go 2 offers

let announce ?among ?(sees = false) ?(max_tokens = 20000) ?(max_cost = 0.) ?lease ?depth
    ?(on_event = fun _ -> ()) goal =
  let c = { need = goal; sees; budget_tokens = max_tokens; budget_cost = max_cost } in
  let offers = ask_again c (call_for_offers ?among c) in
  match take_best offers with
  | None -> failwith ("no offer: " ^ declines offers)
  | Some (m, o) ->
    reject_others ~keep:(m, o.offer_id) offers;
    let state, words, _ =
      Fun.protect ~finally:(fun () -> given_back m) (fun () ->
          accept_counted ?lease ?depth ~on_event m o c) in
    (m, state, words)

let stop ?(service = "agent") () =
  let id = Printf.sprintf "%s-%.6f" (match In_channel.with_open_bin "/etc/ipc/name"
                                         In_channel.input_all with
                                    | n -> (match String.trim n with "" -> "stop" | n -> n)
                                    | exception Sys_error _ -> "stop")
      (Mynos.uptime ()) in
  call (connect ~service ()) (Stop id)

(* ---- an agent's tools to work with others ---- *)

let arg input name =
  match Json.(member name (of_string input)) with
  | Json.String s -> s
  | _ -> ""
  | exception Json.Error _ -> ""

let offer_text m (o : offer) =
  Printf.sprintf "%s: offer %d, model %s%s, %s, %d task(s) running, %d MB free" m o.offer_id o.model
    (if o.sees_pictures then " (sees)" else "")
    (if o.price > 0. then Printf.sprintf "the budget costs at most %g there" o.price
     else "no price said")
    (o.load + Mutex.protect pending_lock (fun () -> given m)) o.memory

let tools ?(depth = 0) ?(left = fun () -> max_int) () =
  (* tokens the tasks handed on used; those still running count for their
     whole budget (it only narrows: mynos-hhmr.15's parts at once) *)
  let handed = ref 0 and lock = Mutex.create () in
  let add n = Mutex.protect lock (fun () -> handed := !handed + n) in
  let budget_of input =
    let asked = match int_of_string_opt (arg input "budget") with
      | Some n when n > 0 -> n | _ -> 20000 in
    min asked (left () - Mutex.protect lock (fun () -> !handed)) in
  (* the tasks handed on without waiting, until results reports them:
     the machine, its task, and its result once it ended *)
  let running : (string * string * (string * bool) option ref) list ref = ref [] in
  let ended_note = Condition.create () in
  let deeper what =
    if depth >= max_depth then
      Some (Printf.sprintf "Not %s: this task was already handed on %d times, the most." what depth)
    else None in
  let round : (string * bid) list ref = ref [] and round_call = ref None in
  let watch m = function
    | Action a -> fun emit -> emit (Agent.Action (m ^ ": " ^ a))
    | Note n -> fun emit -> emit (Agent.Note (m ^ ": " ^ n))
    | _ -> fun _ -> () in
  let ended m (state, words, used) =
    add used;
    match state with
    | Done -> (Printf.sprintf "%s finished: %s" m words, false)
    | state -> (Printf.sprintf "%s %s: %s" m (state_name state) words, true) in
  (* a task handed on: followed by a domain of its own (its lease
     renewed), its budget counted meanwhile, its result kept for results *)
  let in_background ?(ended_too = fun () -> ()) m task budget id =
    let result = ref None in
    add budget;
    Mutex.protect lock (fun () -> running := !running @ [ (m, task, result) ]);
    ignore (Domain.spawn (fun () ->
        Gc.set { (Gc.get ()) with Gc.minor_heap_size = 32768 };
        let r = match follow (connect ~service:(service_of m) ()) id (fun _ -> ()) with
          | r -> add (- budget); ended m r     (* ended adds what it used *)
          | exception e -> add (- budget); (m ^ ": " ^ error_text e, true) in
        ended_too ();
        Mutex.protect lock (fun () -> result := Some r; Condition.broadcast ended_note)));
    (Printf.sprintf "%s: task %d handed on (%d tokens); call results to wait for it." m id budget,
     false) in
  [ { Agent.tool = { Llm.name = "peers";
                     description = "The agents you may hand work to: this machine's (\"here\") \
                                    and other machines' (through the IPC bridge), each with its \
                                    processor, models (and whether they see pictures), tasks \
                                    running and free memory.";
                     schema = Agent.string_schema [] };
      run = (fun ~emit ~confirm:_ _ ->
          emit (Agent.Action "peers");
          let ps = peers () in
          (String.concat "\n" (List.map (fun (m, c) ->
               Printf.sprintf "%s: %s, models %s, %d task(s) running, %d MB free" m c.processor
                 (String.concat ", " (List.map (fun (p, sees) ->
                      p ^ (if sees then " (sees)" else "")) c.profiles))
                 c.running c.free_mb) ps)
           ^ (if ps = [] then "no agent answers (start agentd.byte)" else ""), false)) };
    { Agent.tool = { Llm.name = "delegate";
                     description = "Hand a task to an agent (one of peers': \"here\", or a \
                                    machine's name), and wait for it to end: its final words. \
                                    It runs there with that machine's tools and model; that \
                                    machine's owner confirms what changes things. budget: the \
                                    tokens it may use (20000 if empty; never more than this \
                                    task has left).";
                     schema = Agent.string_schema [ "machine", "\"here\" or a machine's name";
                                                    "task", "the task, in plain words";
                                                    "budget", "tokens, or empty";
                                                    "wait", "\"no\" to hand it on and go on \
                                                             (results waits for it); else \
                                                             wait for it here" ] };
      run = (fun ~emit ~confirm input ->
          let m = match arg input "machine" with "" -> "here" | m -> m
          and task = arg input "task" and budget = budget_of input in
          match deeper "delegated" with
          | Some why -> (why, true)
          | None when budget <= 0 -> ("No tokens left in this task's budget to hand on.", true)
          | None ->
            if not (confirm (Printf.sprintf "delegate to %s (%d tokens): %s" m budget task)) then
              ("The user did not allow this delegation.", true)
            else
              let a = connect ~service:(service_of m) () in
              match call a (Delegate (task_of ~max_tokens:budget ~depth:(depth + 1) task)) with
              | id when arg input "wait" = "no" -> in_background m task budget id
              | id -> ended m (follow a id (fun e -> watch m e emit))
              | exception e -> (m ^ ": " ^ error_text e, true)) };
    { Agent.tool = { Llm.name = "offers";
                     description = "Call for offers for a task (a contract net): every agent \
                                    reachable answers with an offer (its model, what the \
                                    budget may cost there, its load) or why it declines. Then \
                                    accept_offer one of them; the others are dropped. \
                                    pictures: \"yes\" if the task needs a model that sees. \
                                    budget: tokens (20000 if empty; never more than this task \
                                    has left).";
                     schema = Agent.string_schema [ "task", "the task, in plain words";
                                                    "pictures", "\"yes\" or \"no\"";
                                                    "budget", "tokens, or empty" ] };
      run = (fun ~emit ~confirm:_ input ->
          let budget = budget_of input in
          match deeper "called for" with
          | Some why -> (why, true)
          | None when budget <= 0 -> ("No tokens left in this task's budget to hand on.", true)
          | None ->
            emit (Agent.Action "a call for offers");
            reject_others !round;
            let c = { need = arg input "task"; sees = arg input "pictures" = "yes";
                      budget_tokens = budget; budget_cost = 0. } in
            round := call_for_offers c;
            round_call := Some c;
            (String.concat "\n" (List.map (fun (m, b) -> match b with
                 | Offer o -> offer_text m o
                 | Decline why -> m ^ ": declines: " ^ why) !round), false)) };
    { Agent.tool = { Llm.name = "accept_offer";
                     description = "Accept an offer of the last call for offers: the task \
                                    called for goes to that machine, and you wait for it to \
                                    end (its final words), unless wait is \"no\". The other \
                                    offers are dropped.";
                     schema = Agent.string_schema [ "machine", "the machine that offered";
                                                    "offer", "its offer's number";
                                                    "wait", "\"no\" to go on (results waits \
                                                             for it); else wait for it here" ] };
      run = (fun ~emit ~confirm input ->
          let m = arg input "machine" and n = int_of_string_opt (arg input "offer") in
          match !round_call, List.assoc_opt m !round, n with
          | Some c, Some (Offer o), Some n when o.offer_id = n ->
            if not (confirm (Printf.sprintf "accept %s's offer %d (%d tokens, model %s): %s"
                               m n c.budget_tokens o.model c.need)) then
              ("The user did not allow this delegation.", true)
            else begin
              reject_others ~keep:(m, n) !round;
              round := []; round_call := None;
              if arg input "wait" = "no" then begin
                count_given m;
                match call (connect ~service:(service_of m) ())
                        (Accept (o.offer_id, task_of ~max_tokens:c.budget_tokens
                                   ~max_cost:c.budget_cost ~depth:(depth + 1) c.need)) with
                | id -> in_background ~ended_too:(fun () -> given_back m) m c.need c.budget_tokens id
                | exception e -> given_back m; (m ^ ": " ^ error_text e, true)
              end else
              match accept ~depth:(depth + 1) ~on_event:(fun e -> watch m e emit) m o c with
              | r -> ended m r
              | exception e -> (m ^ ": " ^ error_text e, true)
            end
          | _ -> ("No such offer in the last call for offers (call offers first).", true)) };
    { Agent.tool = { Llm.name = "results";
                     description = "Wait for the tasks you handed on without waiting \
                                    (delegate or accept_offer with wait \"no\") to end: \
                                    each one's machine and final words.";
                     schema = Agent.string_schema [] };
      run = (fun ~emit:_ ~confirm:_ _ ->
          let done_ = Mutex.protect lock (fun () ->
              while List.exists (fun (_, _, r) -> !r = None) !running do
                Condition.wait ended_note lock
              done;
              let l = !running in running := []; l) in
          if done_ = [] then ("Nothing was handed on without waiting.", false)
          else
            (String.concat "\n" (List.map (fun (_, task, r) ->
                 let text, _ = Option.get !r in text ^ " (task: " ^ task ^ ")") done_),
             List.exists (fun (_, _, r) -> snd (Option.get !r)) done_)) } ]
