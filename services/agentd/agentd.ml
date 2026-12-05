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
     a question). *)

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

let lock = Mutex.create ()
let jobs : job list ref = ref []
let next = ref 1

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

let run j =
  let add e = with_lock (fun () -> Dynarray.add_last j.events e) in
  (match
     let a = Agent.create ~profile:j.task.profile ~services:[ "net" ] ~record:false
         ~max_tokens:j.task.max_tokens ~max_cost:j.task.max_cost
         ~yes_to_all:j.task.pre_authorized ~machine:(Machine.name ())
         ~warn:(fun m -> add (Agents.Note m)) () in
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

let delegate (caller : Ipc.caller) (t : Agents.task) =
  let asker = match Ipc.remote caller with
    | Some r -> Printf.sprintf "%s (%s)" r.Ipc.machine r.Ipc.program
    | None when Ipc.bridged caller ->
      failwith "not_allowed: a machine that proved no key may not give tasks here"
    | None -> "here" in
  if t.max_tokens <= 0 && t.max_cost <= 0. then
    failwith "a task needs a budget: max_tokens or max_cost";
  if t.pre_authorized && asker <> "here" then
    failwith "not_allowed: only this machine's programs may give a task pre-authorized";
  let j = with_lock (fun () ->
      let j = { jid = !next; task = { t with lease = (if t.lease > 0. then t.lease else 60.) };
                asker; events = Dynarray.create (); state = Agents.Running;
                renewed = Mynos.uptime (); cancelled = false; tokens = (0, 0) } in
      incr next;
      jobs := j :: !jobs;
      j) in
  log "task %d, for %s: %s" j.jid asker t.goal;
  ignore (Thread.create run j);
  j.jid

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
      List.iter (fun j ->
          if j.state = Agents.Running && not j.cancelled && now -. j.renewed > j.task.lease then begin
            j.cancelled <- true;
            log "task %d: its lease ran out (%.0f s without news from %s)" j.jid j.task.lease j.asker
          end) !jobs);
  leases ()

let () =
  ignore (Thread.create leases ());
  log "service agent";
  Agents.serve ~spawn:(fun f -> ignore (Thread.create f ())) "agent"
    { Agents.handle = fun (type a) caller (r : a Agents.request) : a ->
          match r with
          | Agents.Card -> card ()
          | Agents.Delegate t -> delegate caller t
          | Agents.Events (id, n, timeout) -> events (find id) n (Float.min timeout 60.)
          | Agents.Status id -> let j = find id in renew j; status j
          | Agents.Tasks -> with_lock (fun () -> List.rev_map status !jobs)
          | Agents.Cancel id -> (find id).cancelled <- true }
