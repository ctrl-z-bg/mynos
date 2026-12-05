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
  mutable answer : Approvals.answer option;
}

let lock = Mutex.create ()
let table : waiting list ref = ref []       (* oldest first *)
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

let ask (caller : Ipc.caller) asker task action timeout =
  let w = with_lock (fun () ->
      let w = { p = { Approvals.id = !next_id; asker; task; action; since = Mynos.time () };
                pid = caller.Ipc.pid; answer = None } in
      incr next_id;
      table := !table @ [ w ];
      w) in
  log "%d: %s asks: %s" w.p.id asker action;
  let deadline = if timeout > 0. then Mynos.uptime () +. timeout else infinity in
  let rec wait () =
    match with_lock (fun () -> w.answer) with
    | Some a -> Some a
    | None when Mynos.uptime () >= deadline || gone w -> None
    | None -> Thread.delay 0.1; wait () in
  let a = wait () in
  with_lock (fun () -> table := List.filter (fun x -> x != w) !table);
  log "%d: %s" w.p.id (match a with Some a -> Approvals.answer_name a | None -> "no answer");
  a

let rec wait_new after timeout =
  match List.filter (fun (p : Approvals.pending) -> p.id > after) (pending ()) with
  | [] when timeout > 0. ->
    Thread.delay 0.1; wait_new after (timeout -. 0.1)
  | ps -> ps

let answer id a =
  with_lock (fun () ->
      match List.find_opt (fun w -> w.p.Approvals.id = id && w.answer = None) !table with
      | Some w -> w.answer <- Some a
      | None -> failwith (Printf.sprintf "no question %d waits (answered, given up, or never asked)" id))

let () =
  log "service approvals";
  Approvals.serve ~spawn:(fun f -> ignore (Thread.create f ())) "approvals"
    { Approvals.handle = fun (type a) caller (r : a Approvals.request) : a ->
          match r with
          | Approvals.Ask (asker, task, action, timeout) -> ask caller asker task action timeout
          | Approvals.Pending -> pending ()
          | Approvals.Wait (after, timeout) -> wait_new after (Float.min timeout 300.)
          | Approvals.Answer (id, a) -> answer id a }
