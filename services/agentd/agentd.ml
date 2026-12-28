(* agentd: this machine's agent as a service (protocol agent/1, module
   Agents; mynos-hhmr.9, doc/decisions/agents.md), registered as "agent".
   Another machine hands it a task through the IPC bridge ("pi400/agent"):
   it runs here, with this machine's tools and model (module Agent).

     agentd.byte

   What holds, whoever asks:
   - a budget is needed (tokens or money): a task without one is refused;
   - only this machine's programs, or machines whose keys the bridge
     proved (Ipc.remote), may give tasks;
   - what changes things is confirmed by this machine's owner: its
     approvalsd's questions (approve, the Approvals window, the page,
     Telegram); a local caller alone may give a task pre-authorized;
   - a task lives while its asker follows it: Events or Status at least
     every lease seconds, else it stops (the asker gone, the link down);
   - cancelled, a task stops at its next step (a model's answer, a tool,
     a question);
   - a task from another machine uses this machine's models on that
     machine's account: llmd counts it as its use, and holds it to its
     limit (Llm.Chat_for);
   - a task handed on more than Agents.max_depth times is refused.

   Between peers (mynos-hhmr.10): a call for offers (Call) is answered
   by the owner's rules, in /etc/agent.env (read at each call):

     AGENT_TASKS=3           tasks at once, offers held counted
     AGENT_LEND=all          the profiles other machines' tasks may use:
                             all, none, or names (claude,local)
     AGENT_SERVICES=net      the typed services whose requests its tasks
                             get as tools (none: a model call carries
                             less; mynos-xz8z)

   then by what fits: a model that calls tools, that sees if the task
   needs it, with prices if its budget is money, and today's limits of
   llmd (the profile's, all the profiles') leaving room for the budget;
   the cheapest for the budget. An offer is held 60 s, for its caller
   only. Stop (stop everything) cancels every task and offer here,
   refuses new ones for 30 s, and is passed on to every other machine's
   agent reachable from here, once.

     agentd.byte [CONFIG]    the service; CONFIG: /etc/agent.env
     agentd.byte tasks       the tasks here
     agentd.byte stop        stop everything, here and on the peers

   The board (mynos-hhmr.12): with AGENT_BOARD=SERVICE in its rules
   ("board", or another machine's, "pc/board"), agentd takes, while it
   has room, the open tasks there that fit its rules and models (as for
   an offer: their author's account, its limits), the oldest first;
   renews them while they run, posts what came of them. Its tasks then
   have the board's tools too, and the notes written under a task reach
   its model, as agent/1's tell does for a task handed here. Stop
   everything drops the board's tasks too. *)

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("agentd: " ^ s ^ "\n")) fmt

exception Cancelled

type job = {
  jid : int;
  task : Agents.task;
  asker : string;
  events : Agents.event Dynarray.t;
  mutable state : Agents.state;
  mutable renewed : float;               (* the asker's last news *)
  mutable cancelled : bool;
  mutable tokens : int * int;
  inbox : string Queue.t;                (* messages for it, under the lock *)
  board_id : int;                        (* its task on the board; 0: none *)
  counted_by : (string * int) option;    (* given against an offer: the asker and its
                                            process, which count it themselves *)
}

type held = {
  oid : int;
  for_asker : string;
  for_pid : int;                         (* its process; 0 from another machine, whose asker
                                            says the program, and the pid is the bridge's *)
  call : Agents.call;
  profile : string;
  until : float;
}

let lock = Mutex.create ()
let jobs : job list ref = ref []
let next = ref 1
let offers : held list ref = ref []
let next_offer = ref 1
let stops : string list ref = ref []     (* the stops seen, passed on once *)
let quiet_until = ref 0.                 (* new tasks refused until then *)
let hold_time = 60.
let quiet_time = 30.

let with_lock f = Mutex.protect lock f

let find id =
  match with_lock (fun () -> List.find_opt (fun j -> j.jid = id) !jobs) with
  | Some j -> j
  | None -> failwith (Printf.sprintf "not_found: no task %d here" id)

let status j =
  { Agents.id = j.jid; goal_of = j.task.Agents.goal; asker = j.asker; state = j.state;
    tokens_in = fst j.tokens; tokens_out = snd j.tokens }

let machine_name () =
  match In_channel.with_open_bin "/etc/ipc/name" In_channel.input_all with
  | n -> String.trim n
  | exception Sys_error _ -> ""

let card () =
  let profiles = match Llm.call (Llm.connect ()) Llm.Models with
    | ms -> List.map (fun (m : Llm.profile) -> (m.name, m.images)) ms
    | exception _ -> [] in
  { Agents.machine = machine_name (); processor = Machine.name ();
    profiles; running = with_lock (fun () ->
        List.length (List.filter (fun j -> j.state = Agents.Running) !jobs));
    free_mb = (Mynos.stats ()).Mynos.free_pages / 256 }

(* --- the owner's rules: /etc/agent.env --- *)

let config_path =
  match List.tl (Array.to_list Sys.argv) with
  | [ p ] when p <> "tasks" && p <> "stop" -> p
  | _ -> "/etc/agent.env"

let vars () =
  match In_channel.with_open_bin config_path In_channel.input_all with
    | exception Sys_error _ -> []
    | text -> List.filter_map (fun l ->
        let l = String.trim l in
        if l = "" || l.[0] = '#' then None
        else match String.index_opt l '=' with
          | Some i -> Some (String.trim (String.sub l 0 i),
                            String.trim (String.sub l (i + 1) (String.length l - i - 1)))
          | None -> None) (String.split_on_char '\n' text)

let policy () =
  let vars = vars () in
  let tasks = match Option.bind (List.assoc_opt "AGENT_TASKS" vars) int_of_string_opt with
    | Some n when n >= 0 -> n | _ -> 3 in
  let lend = match List.assoc_opt "AGENT_LEND" vars with
    | None | Some ("" | "all") -> `All
    | Some "none" -> `None
    | Some l -> `Only (List.map String.trim (String.split_on_char ',' (String.lowercase_ascii l))) in
  (tasks, lend)

(* the typed services whose requests its tasks get as tools: none unless
   said (mynos-xz8z: net's 17 tools were half of what every model call
   carried; run_command's fetch and run_ocaml's Net do the same) *)
let task_services () =
  match List.assoc_opt "AGENT_SERVICES" (vars ()) with
  | Some s -> List.filter (fun s -> s <> "") (List.map String.trim (String.split_on_char ',' s))
  | None -> []

let board_service () =
  match List.assoc_opt "AGENT_BOARD" (vars ()) with Some s when s <> "" -> Some s | _ -> None

let lent lend name = match lend with
  | `All -> true | `None -> false | `Only l -> List.mem name l

(* who asks: "here", or a machine its key proved: (asker, machine) *)
let asker_of (caller : Ipc.caller) =
  match Ipc.remote caller with
  | Some r -> (Printf.sprintf "%s (%s)" r.Ipc.machine r.Ipc.program, r.Ipc.machine)
  | None when Ipc.bridged caller ->
    failwith "not_allowed: a machine that proved no key may not give tasks here"
  | None -> ("here", "")

let busy () =
  let now = Mynos.uptime () in
  with_lock (fun () ->
      List.length (List.filter (fun j -> j.state = Agents.Running) !jobs)
      + List.length (List.filter (fun o -> o.until > now) !offers))

let quiet () =
  let left = !quiet_until -. Mynos.uptime () in
  if left > 0. then Some (Printf.sprintf "everything was stopped here: new tasks refused for %.0f s more" left)
  else None

(* the profiles that fit a task from [machine] ("": this one): each with
   what its budget may cost, cheapest first; or why none *)
let fitting ~machine ~sees ~tokens ~cost =
  let _, lend = policy () in
  let ms = try Llm.call (Llm.connect ()) Llm.Models with _ -> [] in
  let usage = try Llm.call (Llm.connect ()) Llm.Usage with _ -> [] in
  let line name = List.find_opt (fun (u : Llm.usage) -> u.u_profile = name) usage in
  let estimate (m : Llm.profile) =
    if cost > 0. then cost else float tokens *. Float.max m.price_in m.price_out /. 1e6 in
  let room (m : Llm.profile) =
    let e = estimate m in
    let fits = function
      | Some (u : Llm.usage) ->
        (u.limit_cost <= 0. || u.spent +. e <= u.limit_cost)
        && (u.limit_tokens <= 0 || cost > 0. || u.tokens_in + u.tokens_out + tokens <= u.limit_tokens)
      | None -> true in
    fits (line m.name) && fits (line "")
    && (machine = "" || fits (line (m.name ^ "@" ^ machine))) in
  let why = ref "no model here calls tools" in
  let ok = List.filter (fun (m : Llm.profile) ->
      if not m.tools then false
      else if machine <> "" && not (lent lend m.name) then
        (why := "this machine lends no model to other machines' tasks"; false)
      else if sees && not m.images then (why := "no model here sees pictures"; false)
      else if cost > 0. && m.price_in = 0. && m.price_out = 0. then
        (why := "no model here has prices, for a budget in money"; false)
      else if not (room m) then (why := "today's limits here leave no room for this budget"; false)
      else true) ms in
  if ms = [] then Error "no language model service here"
  else match List.stable_sort (fun a b -> compare (estimate a) (estimate b)) ok with
    | [] -> Error !why
    | l -> Ok (List.map (fun m -> (m, estimate m)) l)

(* a question for this machine's owner, given up if the task is cancelled *)
let ask_owner j what =
  match Approvals.connect () with
  | exception Mynos.Error _ -> Agent.No             (* no one to ask: no *)
  | ap ->
    let id = Approvals.call ap (Approvals.Post (Printf.sprintf "agentd task %d, for %s" j.jid j.asker,
                                                j.task.goal, what)) in
    let rec wait () =
      if j.cancelled then begin
        (try Approvals.call ap (Approvals.Withdraw id) with _ -> ());
        raise Cancelled
      end;
      match Approvals.call ap (Approvals.Result (id, 2.)) with
      | Some (a, note) ->
        let a = match a with
          | Approvals.Yes -> Agent.Yes | Approvals.No -> Agent.No | Approvals.All -> Agent.All in
        if note = "" then a else Agent.Noted (a, note)
      | None -> wait () in
    wait ()

(* a task's /tmp: a folder of /tmp, made now or this user's already (an agentd of
   before counted from 1 too). The name can be guessed: one that somebody else
   made first is left, whatever it is. tmpfs would keep us out of it (commands
   that do not run), but not a program of the system's: an agentd under sudo *)
let own_tmp j =
  let user = (Identity.of_pid 0).user in
  let name = Printf.sprintf "task-%d-%d" user j.jid in
  let ours p = match Unix.lstat p with
    | { Unix.st_kind = S_DIR; st_uid; _ } -> st_uid = user
    | _ | exception Unix.Unix_error _ -> false in
  let rec go k =
    if k > 9 then failwith (Printf.sprintf "no /tmp for this task: /tmp/%s, and eight more names, are somebody else's" name);
    let task = if k = 1 then name else Printf.sprintf "%s-%d" name k in
    match Unix.mkdir ("/tmp/" ^ task) 0o700 with
    | () -> task
    | exception Unix.Unix_error _ -> if ours ("/tmp/" ^ task) then task else go (k + 1) in
  go 1

let run j machine =
  let add e = with_lock (fun () -> Dynarray.add_last j.events e) in
  (* for a recording of the machines (trace -m): where a task starts and
     ends, on its thread *)
  Tracer.mark (Printf.sprintf "task %d for %s: %s" j.jid j.asker
                 (String.map (fun c -> if c < ' ' then ' ' else c) j.task.goal));
  let agent = ref None in
  (match
     (* it may hand parts on in turn: a call for offers, a delegation,
        within what its budget has left (in tokens) *)
     let left () = match !agent with
       | Some a when j.task.max_tokens > 0 ->
         let i, o = Agent.tokens a in j.task.max_tokens - i - o
       | _ -> 0 in
     (* confined (mynos-ewyy.4, doc/decisions/filesystem.md, proposal A):
        its own folder read-write and its own /tmp (/tmp/task-USER-N there:
        /tmp is one for all the users, whose agents each have a task 1),
        the system and /etc read-only, each secret asked; more is a bind
        asked of a person *)
     (* (whose agentd this is: who started it, and who asks it. Nobody else's
        programs find it; other machines' tasks have their files there too) *)
     let agents = Filename.concat (Users.home ()) "agents" in
     let project = Printf.sprintf "%s/task-%d" agents j.jid in
     let task = own_tmp j in
     List.iter (fun d -> try Sys.mkdir d 0o755 with Sys_error _ -> ())
       [ agents; project ];
     let a = Agent.create ~profile:j.task.profile ~services:(task_services ()) ~record:false
         ~confine:("task", [ "PROJECT", project; "TASK", task ])
         ~max_tokens:j.task.max_tokens ~max_cost:j.task.max_cost
         ~yes_to_all:j.task.pre_authorized ~machine:(Machine.name ()) ~on_behalf:machine
         ~extra:(Agents.tools ~depth:j.task.depth ~left ()
                 @ (match board_service () with
                     | Some service -> Board.tools ~service ~task:j.board_id ~left ()
                     | None -> []))
         ~warn:(fun m -> add (Agents.Note m)) () in
     agent := Some a;
     (* what each of its model calls carries before the conversation *)
     let parts = Agent.context a in
     log "task %d: context %d bytes, %d tools" j.jid
       (List.fold_left (fun acc (_, n) -> acc + n) 0 parts) (List.length parts - 1);
     let emit e =
       if j.cancelled then raise Cancelled;
       match e with
       | Agent.Task _ -> ()
       | Said s -> add (Agents.Said s)
       | Action s -> add (Agents.Action s)
       | Result { text; error } -> add (Agents.Result (text, error))
       | Note s -> add (Agents.Note s) in
     let inbox () = with_lock (fun () ->
         let l = List.of_seq (Queue.to_seq j.inbox) in Queue.clear j.inbox; l) in
     Agent.run ~inbox a ~emit ~confirm:(fun what -> ask_owner j what) j.task.goal
   with
   | 0 -> j.state <- Agents.Done
   | _ -> j.state <- Agents.Stopped
   | exception Cancelled -> add (Agents.Note "cancelled"); j.state <- Agents.Cancelled
   | exception (Failure m | Ipc.Remote_error (_, m)) -> add (Agents.Note m); j.state <- Agents.Stopped
   | exception e -> add (Agents.Note (Printexc.to_string e)); j.state <- Agents.Stopped);
  (* what it used, however it ended: for the measures (trace measure) *)
  let cost, (read, written) = match !agent with
    | Some a -> j.tokens <- Agent.tokens a; (Agent.cost a, Agent.cached a)
    | None -> (0., (0, 0)) in
  (* two marks: one has 56 bytes at most *)
  Tracer.mark (Printf.sprintf "task %d cache %d read %d written" j.jid read written);
  Tracer.mark (Printf.sprintf "task %d %s, %d tokens, %g" j.jid (Agents.state_name j.state)
                 (fst j.tokens + snd j.tokens) cost);
  log "task %d (%s): %s" j.jid j.asker (Agents.state_name j.state)

(* a task taken: [held], the offer it was given against (already counted
   among the busy) *)
let rec start ?held (caller : Ipc.caller) (t : Agents.task) =
  let asker, machine = asker_of caller in
  if t.max_tokens <= 0 && t.max_cost <= 0. then
    failwith "a task needs a budget: max_tokens or max_cost";
  if t.pre_authorized && asker <> "here" then
    failwith "not_allowed: only this machine's programs may give a task pre-authorized";
  if t.depth > Agents.max_depth then
    failwith (Printf.sprintf "not_allowed: a task handed on more than %d times" Agents.max_depth);
  Option.iter failwith (quiet ());
  let t = match held with
    | Some h -> { t with profile = h.profile }
    | None ->
      let tasks, lend = policy () in
      if busy () >= tasks then
        failwith (Printf.sprintf "busy: %d task(s) at once here (AGENT_TASKS)" tasks);
      if machine = "" then t
      else if t.profile <> "" then
        (if lent lend (String.lowercase_ascii t.profile) then t
         else failwith (Printf.sprintf "not_allowed: profile %s is not lent to other machines \
                                        (AGENT_LEND)" t.profile))
      else
        match fitting ~machine ~sees:false ~tokens:t.max_tokens ~cost:t.max_cost with
        | Ok ((m, _) :: _) -> { t with profile = m.Llm.name }
        | Ok [] -> t
        | Error why -> failwith why in
  (launch ?counted_by:(Option.map (fun h -> (h.for_asker, h.for_pid)) held) ~asker ~machine t).jid

and launch ?(board_id = 0) ?counted_by ~asker ~machine (t : Agents.task) =
  let j = with_lock (fun () ->
      let j = { jid = !next; task = { t with lease = (if t.lease > 0. then t.lease else 60.) };
                asker; events = Dynarray.create (); state = Agents.Running;
                renewed = Mynos.uptime (); cancelled = false; tokens = (0, 0);
                inbox = Queue.create (); board_id; counted_by } in
      incr next;
      jobs := j :: !jobs;
      j) in
  log "task %d, for %s: %s" j.jid asker t.goal;
  ignore (Thread.create (fun () -> run j machine) ());
  j

let drop_expired () =
  let now = Mynos.uptime () in
  with_lock (fun () -> offers := List.filter (fun o -> o.until > now) !offers)

let call_offer caller (c : Agents.call) =
  drop_expired ();
  match asker_of caller with
  | exception Failure m -> Agents.Decline m
  | asker, machine ->
    let tasks, _ = policy () in
    let its = (asker, if machine = "" then caller.Ipc.pid else 0) in
    if c.budget_tokens <= 0 && c.budget_cost <= 0. then Agents.Decline "no budget"
    else match quiet () with
      | Some why -> Agents.Decline why
      | None ->
        let n = busy () in
        if n >= tasks then Agents.Decline (Printf.sprintf "busy: %d of %d" n tasks)
        else match fitting ~machine ~sees:c.sees ~tokens:c.budget_tokens ~cost:c.budget_cost with
          | Error why -> Agents.Decline why
          | Ok [] -> Agents.Decline "nothing fits"
          | Ok ((m, price) :: _) ->
            (* counted and held at once: calls that come together (an
               asker's parts called for in parallel, agentbench) made more
               offers than AGENT_TASKS while each looked (mynos-hhmr.14) *)
            let now = Mynos.uptime () in
            match with_lock (fun () ->
                let running = List.filter (fun j -> j.state = Agents.Running) !jobs in
                let held = List.filter (fun o -> o.until > now) !offers in
                let n = List.length running + List.length held in
                if n >= tasks then Error n
                else begin
                  let o = { oid = !next_offer; for_asker = asker; for_pid = snd its; call = c; profile = m.Llm.name;
                            until = now +. hold_time } in
                  incr next_offer;
                  offers := o :: !offers;
                  (* the load said: the tasks running and the offers held, but
                     this program's own against an offer, which it counts
                     itself (Agents.best). Its offers came in a random order
                     when it called for parts together (mynos-hhmr.15); its
                     tasks already started were counted twice, by it and
                     here, and the next part went elsewhere (mynos-0ffz) *)
                  Ok (o, List.length (List.filter (fun j -> j.counted_by <> Some its) running)
                         + List.length (List.filter (fun x -> (x.for_asker, x.for_pid) <> its) held))
                end) with
            | Error n -> Agents.Decline (Printf.sprintf "busy: %d of %d" n tasks)
            | Ok (o, n) ->
              log "offer %d to %s: %s (%g)" o.oid asker m.Llm.name price;
              Agents.Offer { Agents.offer_id = o.oid; by = machine_name (); model = m.Llm.name;
                             sees_pictures = m.Llm.images; price; load = n;
                             memory = (Mynos.stats ()).Mynos.free_pages / 256; held = hold_time }

let accept caller oid (t : Agents.task) =
  drop_expired ();
  let asker, _ = asker_of caller in
  (* the budget: no larger than called for, in what was called for *)
  let fits (c : Agents.call) =
    not ((c.budget_tokens > 0 || t.max_tokens > 0)
         && (t.max_tokens <= 0 || t.max_tokens > c.budget_tokens)
         || (c.budget_cost > 0. || t.max_cost > 0.)
            && (t.max_cost <= 0. || t.max_cost > c.budget_cost)) in
  let o = with_lock (fun () ->
      match List.find_opt (fun o -> o.oid = oid && o.for_asker = asker) !offers with
      | Some o when fits o.call -> offers := List.filter (fun x -> x != o) !offers; o
      | Some _ -> failwith "not_allowed: a budget other than the one called for"
      | None -> failwith (Printf.sprintf "not_found: no offer %d held for %s (expired?)" oid asker)) in
  start ~held:o caller t

let reject caller oid =
  let asker, _ = try asker_of caller with Failure _ -> ("", "") in
  with_lock (fun () ->
      offers := List.filter (fun o -> not (o.oid = oid && o.for_asker = asker)) !offers)

(* stop everything, and pass it on: once for each stop's id *)
let stop caller id =
  let asker, _ = asker_of caller in
  let first = with_lock (fun () ->
      if List.mem id !stops then false
      else (stops := id :: (List.filteri (fun i _ -> i < 63) !stops); true)) in
  if not first then 0
  else begin
    quiet_until := Mynos.uptime () +. quiet_time;
    let n = with_lock (fun () ->
        offers := [];
        List.fold_left (fun n j ->
            if j.state = Agents.Running && not j.cancelled then (j.cancelled <- true; n + 1) else n)
          0 !jobs) in
    log "stop %s, from %s: %d task(s) stopped; passed on" id asker n;
    Option.iter (fun service ->
        ignore (Thread.create (fun () ->
            try ignore (Board.call (Board.connect ~service ()) (Board.Stop ()))
            with e -> log "stop passed on to %s: %s" service (Printexc.to_string e)) ()))
      (board_service ());
    List.iter (fun s ->
        if s <> "agent" then ignore (Thread.create (fun () ->
            try ignore (Agents.call (Agents.connect ~service:s ()) (Agents.Stop id))
            with e -> log "stop passed on to %s: %s" s (Printexc.to_string e)) ()))
      (List.filter_map (fun (n, _, _) ->
           if String.ends_with ~suffix:"/agent" n then Some n else None)
          (try Mynos.registered () with _ -> []));
    n
  end

let renew j = j.renewed <- Mynos.uptime ()

let rec events j n timeout =
  renew j;
  let evs = with_lock (fun () ->
      let len = Dynarray.length j.events in
      if n >= len then [] else List.init (len - n) (fun i -> Dynarray.get j.events (n + i))) in
  if evs = [] && j.state = Agents.Running && timeout > 0. then begin
    Thread.delay 0.2; events j n (timeout -. 0.2)
  end else (evs, j.state)

(* the leases: a running task nobody follows any more is cancelled *)
let rec leases () =
  Thread.delay 2.;
  let now = Mynos.uptime () in
  with_lock (fun () ->
      offers := List.filter (fun o -> o.until > now) !offers;
      List.iter (fun j ->
          if j.state = Agents.Running && not j.cancelled && now -. j.renewed > j.task.lease then begin
            j.cancelled <- true;
            log "task %d: its lease ran out (%.0f s without news from %s)" j.jid j.task.lease j.asker
          end) !jobs);
  leases ()

(* --- agent/1's tell: a message for a task, given to its model --- *)

let tell caller id text =
  let asker, _ = asker_of caller in
  let j = find id in
  if j.state <> Agents.Running then failwith (Printf.sprintf "task %d has ended" id);
  with_lock (fun () -> Queue.add (Printf.sprintf "from %s: %s" asker text) j.inbox)

(* --- the board (mynos-hhmr.12): what fits is taken --- *)

let last_words j =
  with_lock (fun () ->
      let r = ref "" in
      Dynarray.iter (function
          | Agents.Said s -> r := s
          | Agents.Note s when !r = "" -> r := s
          | _ -> ()) j.events;
      !r)

(* a task taken from the board, followed: its lease renewed, the notes
   under it passed to its model, a drop obeyed; its result posted. From
   [since], a version of the board's before the task was taken: a note
   written as soon as it was, before this thread had its connection, is
   among the changes (read from the board as it was then, it was lost) *)
let follow_board service b ~since (it : Board.item) j =
  let rec go v =
    if j.state = Agents.Running then begin
      j.renewed <- Mynos.uptime ();
      (try Board.call b (Board.Renew it.id) with e -> log "board #%d: %s" it.id (Printexc.to_string e));
      match Board.call b (Board.Changes (v, 5.)) with
      | items, v ->
        List.iter (fun (x : Board.item) ->
            if x.kind = Board.Note && x.parent = it.id then
              with_lock (fun () -> Queue.add (Printf.sprintf "from %s (on the board): %s" x.author x.text)
                            j.inbox)
            else if x.id = it.id && x.state = Board.Dropped then j.cancelled <- true) items;
        go v
      | exception e -> log "board %s: %s" service (Printexc.to_string e); Thread.delay 5.; go v
    end in
  go since;
  let words = last_words j in
  (try ignore (Board.call b (Board.Finish (it.id, words, j.state <> Agents.Done,
                                           fst j.tokens + snd j.tokens)))
   with e -> log "board #%d: its result not posted: %s" it.id (Printexc.to_string e))

let rec board_depth items id =
  match List.find_opt (fun (x : Board.item) -> x.id = id) items with
  | Some x when x.kind = Board.Task && x.parent > 0 -> 1 + board_depth items x.parent
  | _ -> 0

(* why the board gave nothing, logged when it changes (not every 2 s) *)
let board_why = ref ""
let board_log why =
  if why <> !board_why then begin
    board_why := why;
    if why <> "" then log "board: %s" why
  end

(* the board's tasks, taken (mynos-hhmr.15): its changes followed (a
   subscription: since the last version, waiting 2 s at most), and while
   there is room the oldest open task that fits, one at a time, with a
   pause after each of a second for each task running here, so that a
   machine with less to do (or farther from the board: its news come
   later) takes the next one; a machine alone takes them a second or two
   apart. It took one every 2 s and
   read the whole board each time: parts posted together started 2 s
   apart, and the messages grew with the board *)
let take_one service b ~since items =
  let tasks, _ = policy () in
  if quiet () <> None || busy () >= tasks then false
  else begin
    let all = Hashtbl.fold (fun _ x acc -> x :: acc) items [] in
    let me = match machine_name () with "" -> "here" | n -> n in
    let local = not (String.contains service '/') in
    let rec try_ = function
      | [] -> false
      | (it : Board.item) :: rest ->
        (* whose account: its author's, unless it is this machine *)
        let machine = if it.author = me || (local && it.author = "here") then "" else it.author in
        match fitting ~machine ~sees:it.sees ~tokens:it.budget ~cost:0. with
        | Ok ((m, _) :: _) ->
          (match Board.call b (Board.Take (it.id, 30.)) with
           | () ->
             board_log "";
             Hashtbl.replace items it.id { it with state = Board.Taken };
             let t = { Agents.goal = it.text; profile = m.Llm.name; max_tokens = it.budget;
                       max_cost = 0.; pre_authorized = false; lease = 60.;
                       depth = board_depth all it.id } in
             let asker = Printf.sprintf "board #%d, for %s" it.id it.author in
             let j = launch ~board_id:it.id ~asker ~machine t in
             ignore (Thread.create (fun () ->
                 (* a connection of its own: the worker's is the worker's *)
                 match Board.connect ~service () with
                 | fb -> follow_board service fb ~since it j
                 | exception e -> log "board #%d: %s" it.id (Printexc.to_string e)) ());
             true
           | exception e ->               (* another took it first? *)
             board_log (Printf.sprintf "#%d not taken: %s" it.id (Printexc.to_string e));
             Hashtbl.replace items it.id { it with state = Board.Taken };
             try_ rest)
        | Ok [] -> try_ rest
        | Error why -> board_log (Printf.sprintf "#%d does not fit: %s" it.id why); try_ rest in
    try_ (List.sort (fun (a : Board.item) (b : Board.item) -> compare a.id b.id)
            (List.filter (fun (x : Board.item) -> x.kind = Board.Task && x.state = Board.Open) all))
  end

let board_worker () =
  (* the board followed: its service, a connection, its items, its version *)
  let conn = ref None in
  let rec loop () =
    (match board_service () with
     | None -> conn := None; Thread.delay 2.
     | Some service ->
       (match !conn with
        | Some (s, _, _, _) when s = service -> ()
        | _ ->
          conn := None;
          match Board.connect ~service () with
          | exception e -> board_log (service ^ ": " ^ Printexc.to_string e); Thread.delay 2.
          | b ->
            match Board.call b (Board.Changes (0, 0.)) with
            | items, v ->
              let t = Hashtbl.create 64 in
              List.iter (fun (x : Board.item) -> Hashtbl.replace t x.id x) items;
              conn := Some (service, b, t, ref v)
            | exception e -> board_log (service ^ ": " ^ Printexc.to_string e); Thread.delay 2.);
       match !conn with
       | None -> ()
       | Some (_, b, items, v) ->
         if take_one service b ~since:!v items then Thread.delay (float (busy ()))
         else
           match Board.call b (Board.Changes (!v, 2.)) with
           | changed, v' ->
             List.iter (fun (x : Board.item) -> Hashtbl.replace items x.id x) changed;
             v := v'
           | exception e ->
             board_log (service ^ ": " ^ Printexc.to_string e); conn := None; Thread.delay 2.);
    loop () in
  loop ()

let print_tasks () =
  match Agents.call (Agents.connect ()) Agents.Tasks with
  | [] -> print_endline "no tasks"
  | ts -> List.iter (fun (s : Agents.status) ->
      Printf.printf "%d %s, for %s, %d tokens: %s\n" s.id (Agents.state_name s.state) s.asker
        (s.tokens_in + s.tokens_out) s.goal_of) ts
  | exception e -> prerr_endline ("agentd: " ^ Printexc.to_string e); exit 1

let () =
  (match List.tl (Array.to_list Sys.argv) with
   | [ "tasks" ] -> print_tasks (); exit 0
   | [ "stop" ] ->
     (match Agents.stop () with
      | n -> Printf.printf "stopped: %d task(s) here; passed on to the peers\n" n; exit 0
      | exception e -> prerr_endline ("agentd: " ^ Printexc.to_string e); exit 1)
   | [] | [ _ ] -> ()
   | _ -> prerr_endline "usage: agentd.byte [CONFIG | tasks | stop]"; exit 2);
  ignore (Thread.create leases ());
  ignore (Thread.create board_worker ());
  log "service agent";
  Agents.serve ~spawn:(fun f -> ignore (Thread.create f ())) "agent"
    { Agents.handle = fun (type a) caller (r : a Agents.request) : a ->
          match r with
          | Agents.Card -> card ()
          | Agents.Delegate t -> start caller t
          | Agents.Events (id, n, timeout) -> events (find id) n (Float.min timeout 60.)
          | Agents.Status id -> let j = find id in renew j; status j
          | Agents.Tasks -> with_lock (fun () -> List.rev_map status !jobs)
          | Agents.Cancel id -> (find id).cancelled <- true
          | Agents.Call c -> call_offer caller c
          | Agents.Accept (o, t) -> accept caller o t
          | Agents.Reject o -> reject caller o
          | Agents.Stop id -> stop caller id
          | Agents.Tell (id, text) -> tell caller id text }
