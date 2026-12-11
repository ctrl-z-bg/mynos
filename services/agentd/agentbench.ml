(* agentbench: the same task given out in the three ways the agents of
   several machines have (mynos-hhmr.14, doc/decisions/agents.md), to
   compare them:

     agentbench.byte [-n PARTS] [-m MACHINES] [-b TOKENS] [-B BOARD]
                     [-w SECONDS] delegate|contract|board|model TASK...

   TASK (its words, quoted or not: trace runs a command with sh -c; or
   @FILE, the text of a file) is given PARTS times (4; "%n" in it: the part's number), each with a
   budget of TOKENS (5000):
   - delegate: each part to a machine of MACHINES in turn ("here,pc";
     every agent reachable by default), as a coordinator does; a machine
     busy is asked again every 2 s; one that cannot be reached, or falls
     while it works, has its part given to the next (Agents.delegate_to);
   - contract: each part announced (Agents.announce): offers called for
     among MACHINES, the best one accepted; with no offer (everyone busy)
     the call is made again every 2 s;
   - model: this machine's agent carries TASK out itself, with the tools
     to hand work on (peers, delegate, offers, accept_offer, results):
     how the work is shared out is its model's choice (PARTS is 1);
   - board: every part posted on the board (BOARD: "board", or
     "pc/board"), taken by whichever machine's agentd has room, followed
     until each ends (a lease run out leaves it open for another).
   The parts go out at once (a thread each), and the bench waits for them
   all, SECONDS at most (300). It marks the recording "bench: WAY, N
   parts" and "bench end: ...", from which trace measure measures:

     trace -m pc -o /home/user/b.trace agentbench.byte -m here,pc delegate TASK
     trace measure /home/user/b.trace

   What a part's actions need confirmed is confirmed by the owner of the
   machine that runs it, as always. *)

let usage () =
  prerr_endline "usage: agentbench.byte [-n PARTS] [-m MACHINES] [-b TOKENS] [-B BOARD] \
                 [-w SECONDS] delegate|contract|board|model TASK...";
  exit 2

let parts = ref 4 and machines = ref [] and budget = ref 5000 and board = ref "board"
and wait = ref 300.

let rec opts = function
  | "-n" :: n :: rest -> parts := int_of_string n; opts rest
  | "-m" :: m :: rest -> machines := List.filter (( <> ) "") (String.split_on_char ',' m); opts rest
  | "-b" :: n :: rest -> budget := int_of_string n; opts rest
  | "-B" :: b :: rest -> board := b; opts rest
  | "-w" :: s :: rest -> wait := float_of_string s; opts rest
  | way :: (_ :: _ as words) -> (way, String.concat " " words)
  | _ -> usage ()

let way, task =
  try opts (List.tl (Array.to_list Sys.argv)) with Failure _ -> usage ()

(* "@FILE": the task is the file's text (quotes and ";" that sh would take) *)
let task =
  if String.length task > 1 && task.[0] = '@' then
    match In_channel.with_open_bin (String.sub task 1 (String.length task - 1)) In_channel.input_all with
    | t -> String.trim t
    | exception Sys_error e -> prerr_endline ("agentbench: " ^ e); exit 2
  else task

let me = Tracing.own_name ()
let named m = if m = "here" then me else m
let service_of m = if m = "here" || m = me then "agent" else m ^ "/agent"

let goal i =
  let b = Buffer.create 64 in
  let n = String.length task in
  let rec go k =
    if k >= n then ()
    else if k + 1 < n && task.[k] = '%' && task.[k + 1] = 'n' then
      (Buffer.add_string b (string_of_int i); go (k + 2))
    else (Buffer.add_char b task.[k]; go (k + 1)) in
  go 0;
  Buffer.contents b

let started = Mynos.uptime ()
let deadline = started +. !wait
let lock = Mutex.create ()
let say fmt = Printf.ksprintf (fun s -> Mutex.protect lock (fun () -> print_endline ("agentbench: " ^ s))) fmt

let text e = match e with
  | Ipc.Remote_error (_, m) | Failure m -> m
  | Mynos.Error (f, c) -> f ^ ": " ^ Mynos.error_name c
  | e -> Printexc.to_string e

let contains s sub =
  let n = String.length sub in
  let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in
  go 0

let one_line s = String.map (fun c -> if c < ' ' then ' ' else c) s

(* a part's last words, or its state when its model said nothing *)
let said state words = if words = "" then Agents.state_name state else words

(* a part's outcome: where it ran, whether it was done, how long it
   waited to start (if known) and took, its last words *)
type outcome = { where : string; ok : bool; waited : float; took : float; words : string }

let report i o =
  say "part %d on %s: %s in %.2f s%s: %s" i o.where (if o.ok then "done" else "failed") o.took
    (if Float.is_finite o.waited then Printf.sprintf " (waited %.2f s)" o.waited else "")
    (one_line o.words)

(* again every 2 s, while [retry] says so of the failure, until the deadline *)
let rec again ~retry f =
  match f () with
  | r -> r
  | exception e when retry (text e) && Mynos.uptime () +. 2. < deadline ->
    Thread.delay 2.; again ~retry f

let delegate i =
  let ms = match !machines with
    | [] -> List.map fst (Agents.peers ())
    | l -> l in
  if ms = [] then failwith "no agent answers (agentd.byte)";
  let m = List.nth ms ((i - 1) mod List.length ms) in
  let t0 = Mynos.uptime () in
  (* a machine that cannot be reached, or falls while it works, has its
     part given to the next one (mynos-hhmr.15) *)
  let after = List.filteri (fun k _ -> k >= (i - 1) mod List.length ms) ms in
  let instead = List.map (fun m -> if m = "here" || m = me then "here" else m)
      (after @ List.filter (fun x -> not (List.mem x after)) ms) in
  match again ~retry:(fun why -> contains why "busy")
          (fun () -> Agents.delegate_to ~instead ~max_tokens:!budget ~lease:30.
              ~on_event:(function Agents.Note n when contains n "instead" -> say "part %d: %s" i n
                                | _ -> ())
              (if m = me then "here" else m) (goal i)) with
  | m, state, words ->
    { where = named m; ok = state = Agents.Done; waited = nan; took = Mynos.uptime () -. t0;
      words = said state words }
  | exception e ->
    { where = named m; ok = false; waited = nan; took = Mynos.uptime () -. t0; words = text e }

let contract i =
  let among = match !machines with [] -> None | l -> Some l in
  let t0 = Mynos.uptime () in
  match again ~retry:(fun why -> contains why "no offer")
          (fun () -> Agents.announce ?among ~max_tokens:!budget ~lease:30. (goal i)) with
  | m, state, words ->
    { where = named m; ok = state = Agents.Done; waited = nan; took = Mynos.uptime () -. t0;
      words = said state words }
  | exception e ->
    { where = "nobody"; ok = false; waited = nan; took = Mynos.uptime () -. t0; words = text e }

let by_threads f =
  let results = Array.make !parts None in
  let ts = List.init !parts (fun k ->
      Thread.create (fun () ->
          let o = try f (k + 1) with e ->
            { where = "?"; ok = false; waited = nan; took = 0.; words = text e } in
          report (k + 1) o;
          results.(k) <- Some o) ()) in
  List.iter Thread.join ts;
  Array.to_list (Array.map Option.get results)

(* the board: every part posted, then the board's changes followed until
   each has ended *)
let on_board () =
  let b = Board.connect ~service:!board () in
  let posted = Array.init !parts (fun k ->
      (Board.call b (Board.Post (Board.task ~budget:!budget (goal (k + 1)))), Mynos.uptime ())) in
  let ids = Array.to_list (Array.map fst posted) in
  let taken = Hashtbl.create 8 and ended = Hashtbl.create 8 in
  let rec follow v =
    if Hashtbl.length ended < !parts && Mynos.uptime () < deadline then begin
      let items, v = Board.call b (Board.Changes (v, 2.)) in
      let now = Mynos.uptime () in
      List.iter (fun (it : Board.item) ->
          if List.mem it.id ids then
            match it.state with
            | Board.Taken -> if not (Hashtbl.mem taken it.id) then Hashtbl.replace taken it.id now
            | Board.Done | Board.Failed | Board.Dropped ->
              if not (Hashtbl.mem ended it.id) then begin
                let k = List.length (List.filter (fun x -> x < it.id) ids) in
                let t0 = snd posted.(k) in
                let words = match List.find_opt (fun (x : Board.item) ->
                    x.kind = Board.Result && x.parent = it.id) (Board.thread b it.id) with
                  | Some r -> r.text | None -> Board.state_name it.state in
                let o = { where = (if it.taker = "" then "nobody" else it.taker);
                          ok = it.state = Board.Done;
                          waited = (match Hashtbl.find_opt taken it.id with
                              | Some t -> t -. t0 | None -> nan);
                          took = now -. t0; words } in
                report (k + 1) o;
                Hashtbl.replace ended it.id o
              end
            | Board.Open -> Hashtbl.remove taken it.id) items;
      follow v
    end in
  follow 0;
  List.map (fun id -> match Hashtbl.find_opt ended id with
      | Some o -> o
      | None -> { where = "?"; ok = false; waited = nan; took = Mynos.uptime () -. started;
                  words = "not ended in time" }) ids

(* a model coordinates: this machine's agent, with the tools to hand work
   on (peers, delegate, offers, accept_offer, results), carries TASK out;
   how it shares the work out is its own. One outcome: the whole task *)
let by_model () =
  let a = Agent.create ~services:[] ~record:false ~yes_to_all:true ~max_tokens:(!budget * 10)
      ~extra:(Agents.tools ()) () in
  let last = ref "" in
  let emit = function
    | Agent.Said s -> last := s
    | Agent.Action s -> say "the model: %s" (one_line s)
    | _ -> () in
  let t0 = Mynos.uptime () in
  let code = Agent.run a ~emit ~confirm:(fun _ -> Agent.Yes) task in
  let i, o = Agent.tokens a in
  [ { where = me; ok = code = 0; waited = nan; took = Mynos.uptime () -. t0;
      words = Printf.sprintf "%s (the coordinator used %d tokens)" !last (i + o) } ]

let () =
  if !parts < 1 then usage ();
  let run = match way with
    | "delegate" -> fun () -> by_threads delegate
    | "contract" -> fun () -> by_threads contract
    | "board" -> on_board
    | "model" -> parts := 1; by_model
    | _ -> usage () in
  Tracer.mark (Printf.sprintf "bench: %s, %d parts" way !parts);
  say "%s, %d parts, %d tokens each%s" way !parts !budget
    (match way, !machines with
     | "board", _ -> ", on " ^ !board
     | "model", _ -> ", handed on by this machine's model as it chooses"
     | _, [] -> ", among every agent reachable"
     | _, l -> ", among " ^ String.concat ", " (List.map named l));
  let outcomes = try run () with e -> say "FAIL %s" (text e); exit 1 in
  let ok = List.length (List.filter (fun o -> o.ok) outcomes) in
  let took = Mynos.uptime () -. started in
  Tracer.mark (Printf.sprintf "bench end: %d done, %d failed" ok (!parts - ok));
  let where = List.sort_uniq compare (List.map (fun o -> o.where) outcomes) in
  say "%d done, %d failed, in %.2f s; %s" ok (!parts - ok) took
    (String.concat ", " (List.map (fun m ->
         Printf.sprintf "%s %d" m (List.length (List.filter (fun o -> o.where = m) outcomes)))
         where));
  exit (if ok = !parts then 0 else 1)
