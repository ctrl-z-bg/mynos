(* The board: see board.mli. The service is boardd (services/board). *)

type kind = Task | Result | Note

type state = Open | Taken | Done | Failed | Dropped

type item = {
  id : int;
  kind : kind;
  parent : int;
  author : string;
  text : string;
  sees : bool;
  budget : int;
  state : state;
  taker : string;
  tokens : int;
  version : int;
}

type post = {
  p_kind : kind;
  p_parent : int;
  p_text : string;
  p_sees : bool;
  p_budget : int;
}

type _ request =
  | Post : post -> int request
  | Changes : int * float -> (item list * int) request
  | Item : int -> item request
  | Take : int * float -> unit request
  | Renew : int -> unit request
  | Finish : int * string * bool * int -> int request
  | Release : int -> unit request
  | Stop : unit -> int request

let max_depth = 3

let kind_codec =
  Wire.(variant [
      case ~name:"task" 0 unit (fun () -> Task) (function Task -> Some () | _ -> None);
      case ~name:"result" 1 unit (fun () -> Result) (function Result -> Some () | _ -> None);
      case ~name:"note" 2 unit (fun () -> Note) (function Note -> Some () | _ -> None) ])

let state_codec =
  Wire.(variant [
      case ~name:"open" 0 unit (fun () -> Open) (function Open -> Some () | _ -> None);
      case ~name:"taken" 1 unit (fun () -> Taken) (function Taken -> Some () | _ -> None);
      case ~name:"done" 2 unit (fun () -> Done) (function Done -> Some () | _ -> None);
      case ~name:"failed" 3 unit (fun () -> Failed) (function Failed -> Some () | _ -> None);
      case ~name:"dropped" 4 unit (fun () -> Dropped) (function Dropped -> Some () | _ -> None) ])

let item_codec =
  Wire.(conv
          (fun i -> ((i.id, i.kind, i.parent), (i.author, i.text, i.sees),
                     ((i.budget, i.state), (i.taker, i.tokens, i.version))))
          (fun ((id, kind, parent), (author, text, sees), ((budget, state), (taker, tokens, version))) ->
             { id; kind; parent; author; text; sees; budget; state; taker; tokens; version })
          (triple (triple (field "id" int) (field "kind" kind_codec) (field "parent" int))
             (triple (field "author" string) (field "text" string) (field "sees" bool))
             (pair (pair (field "budget" int) (field "state" state_codec))
                (triple (field "taker" string) (field "tokens" int) (field "version" int)))))

let post_codec =
  Wire.(conv
          (fun p -> ((p.p_kind, p.p_parent, p.p_text), (p.p_sees, p.p_budget)))
          (fun ((p_kind, p_parent, p_text), (p_sees, p_budget)) ->
             { p_kind; p_parent; p_text; p_sees; p_budget })
          (pair (triple (field "kind" kind_codec) (field "parent" int) (field "text" string))
             (pair (field "sees" bool) (field "budget" int))))

let changes_args = Wire.(pair (field "since" int) (field "timeout" float))
let changes_reply = Wire.(pair (field "items" (list item_codec)) (field "version" int))
let take_args = Wire.(pair (field "id" int) (field "lease" float))
let finish_args =
  Wire.(pair (pair (field "id" int) (field "text" string))
          (pair (field "failed" bool) (field "tokens" int)))
let id_f = Wire.(field "id" int)

module Protocol = struct
  let id = "board/1"
  let summary =
    "The board (boardd): tasks, results and notes shared by the agents of a network \
     of machines; whoever fits takes an open task, holds it by a lease, posts its result."
  let requests = Ipc.[
      request 0 "post" "An item written (a task with its budget, a note): its id."
        post_codec Wire.int;
      request ~safe:true 1 "changes"
        "The items changed after a version, waiting at most timeout seconds for one; \
         the board's version now."
        changes_args changes_reply;
      request ~safe:true 2 "item" "An item." id_f item_codec;
      request 3 "take" "An open task taken, held while renewed within its lease." take_args Wire.unit;
      request 4 "renew" "A task taken, its lease renewed." id_f Wire.unit;
      request 5 "finish" "A task taken, ended: its result posted (its id)." finish_args Wire.int;
      request 6 "release" "A task taken, open again." id_f Wire.unit;
      request 7 "stop" "Stop everything: every open or taken task dropped; how many."
        Wire.unit Wire.int ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Post p -> Wire.write w Wire.int 0; Wire.write w post_codec p
    | Changes (s, t) -> Wire.write w Wire.int 1; Wire.write w changes_args (s, t)
    | Item i -> Wire.write w Wire.int 2; Wire.write w id_f i
    | Take (i, l) -> Wire.write w Wire.int 3; Wire.write w take_args (i, l)
    | Renew i -> Wire.write w Wire.int 4; Wire.write w id_f i
    | Finish (i, t, f, n) -> Wire.write w Wire.int 5; Wire.write w finish_args ((i, t), (f, n))
    | Release i -> Wire.write w Wire.int 6; Wire.write w id_f i
    | Stop () -> Wire.write w Wire.int 7

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request (Post (Wire.read r post_codec))
    | 1 -> let s, t = Wire.read r changes_args in Request (Changes (s, t))
    | 2 -> Request (Item (Wire.read r id_f))
    | 3 -> let i, l = Wire.read r take_args in Request (Take (i, l))
    | 4 -> Request (Renew (Wire.read r id_f))
    | 5 -> let (i, t), (f, n) = Wire.read r finish_args in Request (Finish (i, t, f, n))
    | 6 -> Request (Release (Wire.read r id_f))
    | 7 -> Request (Stop ())
    | n -> raise (Wire.Error (Printf.sprintf "board: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Post _ -> Wire.int
    | Changes _ -> changes_reply
    | Item _ -> item_codec
    | Take _ -> Wire.unit
    | Renew _ -> Wire.unit
    | Finish _ -> Wire.int
    | Release _ -> Wire.unit
    | Stop () -> Wire.int
end

module I = Ipc.Make (Protocol)

type t = I.client

let connect ?service () =
  let service = match service with
    | Some s -> s
    | None -> match Sys.getenv_opt "MYNOS_BOARD" with Some s when s <> "" -> s | _ -> "board" in
  I.connect service

let call = I.call

let kind_name = function Task -> "task" | Result -> "result" | Note -> "note"
let state_name = function
  | Open -> "open" | Taken -> "taken" | Done -> "done" | Failed -> "failed" | Dropped -> "dropped"

let task ?(parent = 0) ?(sees = false) ~budget text =
  { p_kind = Task; p_parent = parent; p_text = text; p_sees = sees; p_budget = budget }

let task_post parent sees budget text =
  { p_kind = Task; p_parent = parent; p_text = text; p_sees = sees; p_budget = budget }

let note ?(parent = 0) text =
  { p_kind = Note; p_parent = parent; p_text = text; p_sees = false; p_budget = 0 }

let all b = fst (call b (Changes (0, 0.)))

let thread b id =
  let items = all b in
  let rec under acc = function
    | [] -> acc
    | i :: rest ->
      let kids = List.filter (fun x -> x.parent = i && x.id <> i) items in
      under (acc @ kids) (rest @ List.map (fun x -> x.id) kids) in
  let top = List.filter (fun x -> x.id = id) items in
  List.sort (fun a b -> compare a.id b.id) (under top [ id ])

let show i =
  let one_line s = String.map (fun c -> if c = '\n' then ' ' else c) s in
  match i.kind with
  | Task ->
    Printf.sprintf "#%d task %s%s, by %s, %d tokens%s%s: %s" i.id (state_name i.state)
      (if i.taker = "" then "" else " (" ^ i.taker ^ ")") i.author i.budget
      (if i.sees then ", sees" else "")
      (if i.parent > 0 then Printf.sprintf ", part of #%d" i.parent else "")
      (one_line i.text)
  | Result ->
    Printf.sprintf "#%d result of #%d, by %s, %d tokens: %s" i.id i.parent i.author i.tokens
      (one_line i.text)
  | Note ->
    Printf.sprintf "#%d note%s, by %s: %s" i.id
      (if i.parent > 0 then Printf.sprintf " on #%d" i.parent else "") i.author (one_line i.text)

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

let serve ~spawn name h = I.serve_sessions ~spawn name h

(* ---- an agent's tools ---- *)

let arg input name =
  match Json.(member name (of_string input)) with
  | Json.String s -> s
  | _ -> ""
  | exception Json.Error _ -> ""

let error_text = function
  | Ipc.Remote_error (_, m) | Failure m -> m
  | Mynos.Error _ -> "no board (boardd)"
  | e -> Printexc.to_string e

let tools ?service ?(task = 0) ?(left = fun () -> max_int) () =
  let b () = connect ?service () in
  let posted = ref 0 in                 (* tokens given to the parts posted *)
  [ { Agent.tool = { Llm.name = "board_read";
                     description = "The board shared by the agents of the network: with an \
                                    empty task, the open tasks and the latest items; with a \
                                    task's number, that task and everything under it (its \
                                    parts, results, notes).";
                     schema = Agent.string_schema [ "task", "a task's number, or empty" ] };
      run = (fun ~emit ~confirm:_ input ->
          emit (Agent.Action "board_read");
          match b () with
          | exception e -> (error_text e, true)
          | b ->
            match int_of_string_opt (arg input "task") with
            | Some id ->
              (match thread b id with
               | [] -> (Printf.sprintf "No item #%d on the board." id, true)
               | items -> (String.concat "\n" (List.map show items), false)
               | exception e -> (error_text e, true))
            | None ->
              match all b with
              | exception e -> (error_text e, true)
              | items ->
                let opens = List.filter (fun i -> i.kind = Task && i.state = Open) items in
                let recent = List.filteri (fun k _ -> k < 10)
                    (List.sort (fun a b -> compare b.version a.version) items) in
                ((if opens = [] then "No open task." else
                    "Open tasks:\n" ^ String.concat "\n" (List.map show opens))
                 ^ (if recent = [] then "" else
                      "\nLatest:\n" ^ String.concat "\n" (List.map show recent)), false)) };
    { Agent.tool = { Llm.name = "board_post";
                     description = "Write on the board. kind \"task\": a task for whichever \
                                    agent fits it to take (its budget in tokens, never more \
                                    than yours has left; pictures \"yes\" if it needs a model \
                                    that sees); kind \"note\": a fact for the others, or a \
                                    message to a task's agent (under that task). under: the \
                                    task it belongs to; empty: for a task, the one you work \
                                    on, if any; for a note, none. Its number.";
                     schema = Agent.string_schema [ "kind", "\"task\" or \"note\"";
                                                    "text", "the task or the note, in plain words";
                                                    "under", "a task's number, or empty";
                                                    "pictures", "\"yes\" or \"no\"";
                                                    "budget", "tokens, for a task" ] };
      run = (fun ~emit ~confirm input ->
          let under = int_of_string_opt (arg input "under") in
          let parent = match under with Some n -> n | None -> task in
          let text = arg input "text" in
          match arg input "kind" with
          | "task" ->
            let budget = match int_of_string_opt (arg input "budget") with
              | Some n when n > 0 -> n | _ -> 20000 in
            let budget = min budget (left () - !posted) in
            if budget <= 0 then ("No tokens left in this task's budget to hand on.", true)
            else if not (confirm (Printf.sprintf "post a task (%d tokens): %s" budget text)) then
              ("The user did not allow this task to be posted.", true)
            else begin
              match call (b ()) (Post (task_post parent (arg input "pictures" = "yes") budget text)) with
              | id -> posted := !posted + budget; emit (Agent.Action (Printf.sprintf "posted task #%d" id));
                (Printf.sprintf "Task #%d posted." id, false)
              | exception e -> (error_text e, true)
            end
          | _ ->
            emit (Agent.Action "a note on the board");
            match call (b ()) (Post (note ~parent:(Option.value under ~default:0) text)) with
            | id -> (Printf.sprintf "Note #%d posted." id, false)
            | exception e -> (error_text e, true)) };
    { Agent.tool = { Llm.name = "board_wait";
                     description = "Wait for the tasks under a task (empty: yours) to end, at \
                                    most seconds (60 if empty): their results, and those still \
                                    running.";
                     schema = Agent.string_schema [ "task", "a task's number, or empty";
                                                    "seconds", "at most, or empty" ] };
      run = (fun ~emit ~confirm:_ input ->
          let id = match int_of_string_opt (arg input "task") with Some n -> n | None -> task in
          let seconds = match float_of_string_opt (arg input "seconds") with
            | Some s when s > 0. -> Float.min s 600. | _ -> 60. in
          emit (Agent.Action (Printf.sprintf "board_wait #%d" id));
          match b () with
          | exception e -> (error_text e, true)
          | b ->
            let parts () = List.filter (fun i -> i.kind = Task && i.parent = id) (all b) in
            let deadline = Mynos.uptime () +. seconds in
            let rec wait version =
              let ps = parts () in
              let running = List.filter (fun i -> i.state = Open || i.state = Taken) ps in
              if running = [] || Mynos.uptime () >= deadline then ps
              else
                let _, v = call b (Changes (version, Float.min 10. (deadline -. Mynos.uptime ()))) in
                wait v in
            match wait (snd (call b (Changes (0, 0.)))) with
            | exception e -> (error_text e, true)
            | [] -> (Printf.sprintf "No task under #%d." id, false)
            | ps ->
              let items = all b in
              (String.concat "\n" (List.map (fun p ->
                   show p ^ String.concat "" (List.filter_map (fun r ->
                       if r.kind = Result && r.parent = p.id then Some ("\n  " ^ show r) else None)
                       items)) ps), false)) } ]
