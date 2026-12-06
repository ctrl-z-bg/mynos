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
   by the owner's rules, in /disk/agent.env (read at each call):

     AGENT_TASKS=3           tasks at once, offers held counted
     AGENT_LEND=all          the profiles other machines' tasks may use:
                             all, none, or names (claude,local)

   then by what fits: a model that calls tools, that sees if the task
   needs it, with prices if its budget is money, and today's limits of
   llmd (the profile's, all the profiles') leaving room for the budget;
   the cheapest for the budget. An offer is held 60 s, for its caller
   only. Stop (stop everything) cancels every task and offer here,
   refuses new ones for 30 s, and is passed on to every other machine's
   agent reachable from here, once.

     agentd.byte tasks       the tasks here
     agentd.byte stop        stop everything, here and on the peers *)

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
}

type held = {
  oid : int;
  for_asker : string;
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
  match In_channel.with_open_bin "/disk/ipc/name" In_channel.input_all with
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

(* --- the owner's rules: /disk/agent.env --- *)

let policy () =
  let vars = match In_channel.with_open_bin "/disk/agent.env" In_channel.input_all with
    | exception Sys_error _ -> []
    | text -> List.filter_map (fun l ->
        let l = String.trim l in
        if l = "" || l.[0] = '#' then None
        else match String.index_opt l '=' with
          | Some i -> Some (String.trim (String.sub l 0 i),
                            String.trim (String.sub l (i + 1) (String.length l - i - 1)))
          | None -> None) (String.split_on_char '\n' text) in
  let tasks = match Option.bind (List.assoc_opt "AGENT_TASKS" vars) int_of_string_opt with
    | Some n when n >= 0 -> n | _ -> 3 in
  let lend = match List.assoc_opt "AGENT_LEND" vars with
    | None | Some ("" | "all") -> `All
    | Some "none" -> `None
    | Some l -> `Only (List.map String.trim (String.split_on_char ',' (String.lowercase_ascii l))) in
  (tasks, lend)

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

let run j machine =
  let add e = with_lock (fun () -> Dynarray.add_last j.events e) in
  (match
     (* it may hand parts on in turn: a call for offers, a delegation,
        within what its budget has left (in tokens) *)
     let agent = ref None in
     let left () = match !agent with
       | Some a when j.task.max_tokens > 0 ->
         let i, o = Agent.tokens a in j.task.max_tokens - i - o
       | _ -> 0 in
     let a = Agent.create ~profile:j.task.profile ~services:[ "net" ] ~record:false
         ~max_tokens:j.task.max_tokens ~max_cost:j.task.max_cost
         ~yes_to_all:j.task.pre_authorized ~machine:(Machine.name ()) ~on_behalf:machine
         ~extra:(Agents.tools ~depth:j.task.depth ~left ())
         ~warn:(fun m -> add (Agents.Note m)) () in
     agent := Some a;
     let emit e =
       if j.cancelled then raise Cancelled;
       match e with
       | Agent.Task _ -> ()
       | Said s -> add (Agents.Said s)
       | Action s -> add (Agents.Action s)
       | Result { text; error } -> add (Agents.Result (text, error))
       | Note s -> add (Agents.Note s) in
     let code = Agent.run a ~emit ~confirm:(fun what -> ask_owner j what) j.task.goal in
     j.tokens <- Agent.tokens a;
     code
   with
   | 0 -> j.state <- Agents.Done
   | _ -> j.state <- Agents.Stopped
   | exception Cancelled -> add (Agents.Note "cancelled"); j.state <- Agents.Cancelled
   | exception (Failure m | Ipc.Remote_error (_, m)) -> add (Agents.Note m); j.state <- Agents.Stopped
   | exception e -> add (Agents.Note (Printexc.to_string e)); j.state <- Agents.Stopped);
  log "task %d (%s): %s" j.jid j.asker (Agents.state_name j.state)

(* a task taken: [held], the offer it was given against (already counted
   among the busy) *)
let start ?held (caller : Ipc.caller) (t : Agents.task) =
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
  let j = with_lock (fun () ->
      let j = { jid = !next; task = { t with lease = (if t.lease > 0. then t.lease else 60.) };
                asker; events = Dynarray.create (); state = Agents.Running;
                renewed = Mynos.uptime (); cancelled = false; tokens = (0, 0) } in
      incr next;
      jobs := j :: !jobs;
      j) in
  log "task %d, for %s: %s" j.jid asker t.goal;
  ignore (Thread.create (fun () -> run j machine) ());
  j.jid

let drop_expired () =
  let now = Mynos.uptime () in
  with_lock (fun () -> offers := List.filter (fun o -> o.until > now) !offers)

let call_offer caller (c : Agents.call) =
  drop_expired ();
  match asker_of caller with
  | exception Failure m -> Agents.Decline m
  | asker, machine ->
    let tasks, _ = policy () in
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
            let o = with_lock (fun () ->
                let o = { oid = !next_offer; for_asker = asker; call = c; profile = m.Llm.name;
                          until = Mynos.uptime () +. hold_time } in
                incr next_offer;
                offers := o :: !offers;
                o) in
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
   | [] -> ()
   | _ -> prerr_endline "usage: agentd.byte [tasks | stop]"; exit 2);
  ignore (Thread.create leases ());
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
          | Agents.Stop id -> stop caller id }
