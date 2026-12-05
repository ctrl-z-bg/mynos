(* Agents that work together: see agents.mli. The service is agentd
   (services/agentd/agentd.ml). *)

type task = {
  goal : string;
  profile : string;
  max_tokens : int;
  max_cost : float;
  pre_authorized : bool;
  lease : float;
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

type _ request =
  | Card : card request
  | Delegate : task -> int request
  | Events : int * int * float -> (event list * state) request
  | Status : int -> status request
  | Tasks : status list request
  | Cancel : int -> unit request

let task_codec =
  Wire.(conv
          (fun t -> ((t.goal, t.profile), (t.max_tokens, t.max_cost), (t.pre_authorized, t.lease)))
          (fun ((goal, profile), (max_tokens, max_cost), (pre_authorized, lease)) ->
             { goal; profile; max_tokens; max_cost; pre_authorized; lease })
          (triple (pair (field "goal" string) (field "profile" string))
             (pair (field "max_tokens" int) (field "max_cost" float))
             (pair (field "pre_authorized" bool) (field "lease" float))))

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
      request 5 "cancel" "A task stopped." id_f Wire.unit ]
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

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Card
    | 1 -> Request (Delegate (Wire.read r task_codec))
    | 2 -> let i, n, s = Wire.read r events_args in Request (Events (i, n, s))
    | 3 -> Request (Status (Wire.read r id_f))
    | 4 -> Request Tasks
    | 5 -> Request (Cancel (Wire.read r id_f))
    | n -> raise (Wire.Error (Printf.sprintf "agent: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Card -> card_codec
    | Delegate _ -> Wire.int
    | Events _ -> events_reply
    | Status _ -> status_codec
    | Tasks -> Wire.list status_codec
    | Cancel _ -> Wire.unit
end

module I = Ipc.Make (Protocol)

type t = I.client

let connect ?(service = "agent") () = I.connect service
let call = I.call

let state_name = function
  | Running -> "running" | Done -> "done" | Stopped -> "stopped" | Cancelled -> "cancelled"

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

let serve ~spawn name h = I.serve_sessions ~spawn name h

(* ---- an agent's tools to work with others ---- *)

let peers () =
  let names =
    "agent" :: (match Mynos.registered () with
        | l -> List.filter_map (fun (n, _, _) ->
            if String.ends_with ~suffix:"/agent" n then Some n else None) l
        | exception _ -> []) in
  List.filter_map (fun service ->
      match call (connect ~service ()) Card with
      | c -> Some ((if service = "agent" then "here" else Filename.dirname service), c)
      | exception _ -> None) names

let delegate ?(service = "agent") ?(max_tokens = 20000) ?(max_cost = 0.) ?(profile = "")
    ?(lease = 60.) ?(on_event = fun _ -> ()) goal =
  let a = connect ~service () in
  let id = call a (Delegate { goal; profile; max_tokens; max_cost; pre_authorized = false; lease }) in
  let last = ref "" in
  let rec follow n =
    let evs, state = call a (Events (id, n, 20.)) in
    List.iter (fun e -> (match e with Said s -> last := s | _ -> ()); on_event e) evs;
    if state = Running then follow (n + List.length evs) else state in
  let state = follow 0 in
  (state, !last)

let arg input name =
  match Json.(member name (of_string input)) with
  | Json.String s -> s
  | _ -> ""
  | exception Json.Error _ -> ""

let tools () = [
  { Agent.tool = { Llm.name = "peers";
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
                                  tokens it may use (20000 if empty).";
                   schema = Agent.string_schema [ "machine", "\"here\" or a machine's name";
                                                  "task", "the task, in plain words";
                                                  "budget", "tokens, or empty" ] };
    run = (fun ~emit ~confirm input ->
        let m = arg input "machine" and task = arg input "task" in
        let service = if m = "" || m = "here" then "agent" else m ^ "/agent" in
        let max_tokens = match int_of_string_opt (arg input "budget") with
          | Some n when n > 0 -> n | _ -> 20000 in
        if not (confirm (Printf.sprintf "delegate to %s (%d tokens): %s" m max_tokens task)) then
          ("The user did not allow this delegation.", true)
        else
          match delegate ~service ~max_tokens
                  ~on_event:(function
                      | Action a -> emit (Agent.Action (m ^ ": " ^ a))
                      | Note n -> emit (Agent.Note (m ^ ": " ^ n))
                      | _ -> ()) task with
          | Done, words -> (Printf.sprintf "%s finished: %s" m words, false)
          | state, words -> (Printf.sprintf "%s %s: %s" m (state_name state) words, true)
          | exception (Ipc.Remote_error (_, e) | Failure e) -> (m ^ ": " ^ e, true)
          | exception Mynos.Error _ -> (m ^ ": no agent there (agentd)", true)) } ]
