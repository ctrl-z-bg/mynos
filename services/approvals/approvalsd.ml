(* approvalsd: confirmations as a service (protocol approvals/1, module
   Approvals; mynos-hhmr.7, doc/decisions/llm.md). Registered as
   "approvals". An agent asks before it changes things (Ask) and waits;
   a person sees what waits (Pending, Wait) and answers (Answer), from
   the command approve, from another machine through the IPC bridge, later
   from a window, a page, a Telegram bot.

     approvalsd.byte

   Each connection is served by a thread of its own, so that an Ask can
   wait for its answer while other requests come and go. A question whose
   asker has ended (a local process: Ipc.caller) is dropped. No privilege.

   An answer is taken from a person only (mynos-tvlq): from a program that
   shows the question to one ([answerers]), started from init, a person's
   shell or the session, with no other program among those that started it
   ([links]). A program that asks (an agent, one that wants a USB device)
   and runs "approve 1 y" itself, or by sh -c, is found among them. *)

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("approvalsd: " ^ s ^ "\n")) fmt

(* the times a process has become another program (execve) *)
external execs : int -> int = "caml_mynos_execs"

(* who puts a question to a person and brings the answer: the command and
   the window; the page behind its key; the paired phone *)
let answerers = [ "approve"; "approvals"; "httpd"; "telegramd" ]

(* what may stand between them and init: the console's shell, the session
   and the programs of it that start a terminal or the window, ssh's server.
   Each runs only what its person types or clicks *)
let links = [ "sh"; "gui"; "displayd"; "welcome"; "agents"; "terminal"; "nettools" ]

(* init: this service's parent *)
let init_pid =
  let me = Mynos.getpid () in
  match List.find_opt (fun (p : Mynos.process) -> p.p_pid = me) (Mynos.processes ()) with
  | Some p -> p.parent
  | None -> -1

(* why process [pid] may not answer; None: it may. The names are the
   kernel's, given by who started each; a program that became another
   (execve) chose its own, and one whose parent has ended (parent 0) hides
   who started it: neither may *)
let refused pid =
  let ps = Mynos.processes () in
  let find p = List.find_opt (fun (x : Mynos.process) -> x.p_pid = p) ps in
  let rec from_person pid depth =
    if pid = init_pid then None
    else if pid <= 0 then Some "a program that has ended"
    else match find pid with
      | None -> Some "a program that has ended"
      | Some _ when depth > 64 -> Some "too many parents"
      | Some p when execs pid <> 0 -> Some (p.name ^ ", which was another program")
      | Some p when List.mem p.name links -> from_person p.parent (depth + 1)
      | Some p -> Some p.name in
  if pid = init_pid then None
  else match find pid with
    | None -> Some "a program that ended"
    | Some p when execs pid <> 0 -> Some (p.name ^ ", which was another program")
    | Some p when List.mem p.name answerers ->
      Option.map (fun by -> Printf.sprintf "%s, started by %s" p.name by) (from_person p.parent 0)
    | Some p -> Some p.name

type waiting = {
  p : Approvals.pending;
  pid : int;                                 (* the asker's process, 0: not known *)
  key : string;                              (* its machine's key, "": this machine *)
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

let key_of caller = match Ipc.remote caller with Some r -> r.Ipc.key | None -> ""

let post (caller : Ipc.caller) asker task action =
  let key = key_of caller in
  let asker = asker_of caller asker in
  let w = with_lock (fun () ->
      let w = { p = { Approvals.id = !next_id; asker; task; action; since = Mynos.time () };
                pid = caller.Ipc.pid; key; answer = None } in
      incr next_id;
      table := !table @ [ w ];
      w) in
  log "%d: %s asks: %s" w.p.id asker action;
  w.p.id

let find id = List.find_opt (fun w -> w.p.Approvals.id = id) !table
let drop w = table := List.filter (fun x -> x != w) !table

(* a question's answer, and taking it back, are its asker's: another that
   took them would leave the asker with none *)
let own (caller : Ipc.caller) id =
  match with_lock (fun () -> find id) with
  | Some w when w.pid <> caller.pid || w.key <> key_of caller ->
    failwith (Printf.sprintf "denied: question %d is another program's" id)
  | _ -> ()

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

(* an answer from another machine: from a person's program there, as its
   key and its bridge prove, and not to a question of that machine's own
   (there, only that machine could tell who answers) *)
let may_answer (caller : Ipc.caller) id =
  let no =
    if Ipc.bridged caller then
      match Ipc.remote caller with
      | None -> Some "another machine, not verified"
      | Some r when not (List.mem r.Ipc.program answerers) ->
        Some (Printf.sprintf "%s on %s" r.Ipc.program r.Ipc.machine)
      | Some r ->
        match with_lock (fun () -> find id) with
        | Some w when w.key = r.Ipc.key -> Some (r.Ipc.machine ^ ", which asks")
        | _ -> None
    else refused caller.pid in
  Option.iter (fun who ->
      log "%d: an answer refused, from %s (pid %d)" id who caller.pid;
      failwith (Printf.sprintf "denied: only a person answers, with approve in a shell or the \
                                Approvals window; this came from %s" who)) no

let answer caller id a note =
  may_answer caller id;
  with_lock (fun () ->
      match find id with
      | Some w when w.answer = None ->
        w.answer <- Some (a, note);
        log "%d: %s%s" id (Approvals.answer_name a) (if note = "" then "" else ": " ^ note)
      | _ -> failwith (Printf.sprintf "no question %d waits (answered, given up, or never asked)" id))

let withdraw caller id = own caller id; with_lock (fun () -> Option.iter drop (find id))

let () =
  log "service approvals";
  Approvals.serve ~spawn:(fun f -> ignore (Thread.create f ())) "approvals"
    { Approvals.handle = fun (type a) caller (r : a Approvals.request) : a ->
          match r with
          | Approvals.Ask (asker, task, action, timeout) -> ask caller asker task action timeout
          | Approvals.Pending -> pending ()
          | Approvals.Wait (after, timeout) -> wait_new after (Float.min timeout 300.)
          | Approvals.Answer (id, a, note) -> answer caller id a note
          | Approvals.Post (asker, task, action) -> post caller asker task action
          | Approvals.Result (id, timeout) -> own caller id; result id timeout
          | Approvals.Withdraw id -> withdraw caller id }
