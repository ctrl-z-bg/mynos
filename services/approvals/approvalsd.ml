(* approvalsd: confirmations as a service (protocol approvals/1, module
   Approvals; mynos-hhmr.7, doc/decisions/llm.md). Registered as
   "approvals". An agent asks before it changes things (Ask) and waits;
   a person sees what waits (Pending, Wait) and answers (Answer), from
   the command approve, from another machine through the IPC bridge, later
   from a window, a page, a Telegram bot.

     approvalsd.byte

   Each connection is served by a thread of its own, so that an Ask can
   wait for its answer while other requests come and go. A question whose
   asker has ended (a local process: Ipc.caller) is dropped. No privilege. *)

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("approvalsd: " ^ s ^ "\n")) fmt

type waiting = {
  p : Approvals.pending;
  pid : int;                                 (* the asker's process, 0: not known *)
  mutable answer : Approvals.reply option;
}

let lock = Mutex.create ()
let table : waiting list ref = ref []       (* oldest first; answered ones until taken *)
let next_id = ref 1

let with_lock f = Mutex.protect lock f

(* a local asker that ended takes its question with it *)
let gone w = w.pid > 0 && match Mynos.process_info w.pid with
  | Some i -> not i.Mynos.alive
  | None -> true
  | exception Mynos.Error _ -> true

let pending () =
  with_lock (fun () ->
      table := List.filter (fun w -> not (gone w)) !table;
      List.map (fun w -> w.p) (List.filter (fun w -> w.answer = None) !table))

(* who asks, as it says; from another machine, that machine's name as its
   key proved it (mynos-3vfk.4), or a warning that none was proved *)
let asker_of (caller : Ipc.caller) asker =
  match Ipc.remote caller with
  | Some r -> Printf.sprintf "%s, from %s (%s on it, its key verified)" asker r.Ipc.machine r.Ipc.program
  | None when Ipc.bridged caller -> asker ^ ", from another machine (not verified)"
  | None -> asker

let post (caller : Ipc.caller) asker task action =
  let asker = asker_of caller asker in
  let w = with_lock (fun () ->
      let w = { p = { Approvals.id = !next_id; asker; task; action; since = Mynos.time () };
                pid = caller.Ipc.pid; answer = None } in
      incr next_id;
      table := !table @ [ w ];
      w) in
  log "%d: %s asks: %s" w.p.id asker action;
  w.p.id

let find id = List.find_opt (fun w -> w.p.Approvals.id = id) !table
let drop w = table := List.filter (fun x -> x != w) !table

(* the answer to question [id], waiting at most [timeout] seconds (0.:
   as long as it takes); taken from the table once given *)
let result id timeout =
  match with_lock (fun () -> find id) with
  | None -> failwith (Printf.sprintf "no question %d (answered and taken, withdrawn, or never asked)" id)
  | Some w ->
    let deadline = if timeout > 0. then Mynos.uptime () +. timeout else infinity in
    let rec wait () =
      match with_lock (fun () -> w.answer) with
      | Some a -> with_lock (fun () -> drop w); Some a
      | None when gone w -> with_lock (fun () -> drop w); None
      (* withdrawn by its asker: whoever waited for it is let go *)
      | None when not (with_lock (fun () -> List.memq w !table)) -> None
      | None when Mynos.uptime () >= deadline -> None
      | None -> Thread.delay 0.1; wait () in
    wait ()

let ask caller asker task action timeout =
  let id = post caller asker task action in
  let r = result id timeout in
  (* given up: not left in the list *)
  if r = None then with_lock (fun () -> Option.iter drop (find id));
  r

let rec wait_new after timeout =
  match List.filter (fun (p : Approvals.pending) -> p.id > after) (pending ()) with
  | [] when timeout > 0. ->
    Thread.delay 0.1; wait_new after (timeout -. 0.1)
  | ps -> ps

let answer id a note =
  with_lock (fun () ->
      match find id with
      | Some w when w.answer = None ->
        w.answer <- Some (a, note);
        log "%d: %s%s" id (Approvals.answer_name a) (if note = "" then "" else ": " ^ note)
      | _ -> failwith (Printf.sprintf "no question %d waits (answered, given up, or never asked)" id))

let withdraw id = with_lock (fun () -> Option.iter drop (find id))

let () =
  log "service approvals";
  Approvals.serve ~spawn:(fun f -> ignore (Thread.create f ())) "approvals"
    { Approvals.handle = fun (type a) caller (r : a Approvals.request) : a ->
          match r with
          | Approvals.Ask (asker, task, action, timeout) -> ask caller asker task action timeout
          | Approvals.Pending -> pending ()
          | Approvals.Wait (after, timeout) -> wait_new after (Float.min timeout 300.)
          | Approvals.Answer (id, a, note) -> answer id a note
          | Approvals.Post (asker, task, action) -> post caller asker task action
          | Approvals.Result (id, timeout) -> result id timeout
          | Approvals.Withdraw id -> withdraw id }
