(* boardd: the board shared by the agents of a network of machines
   (protocol board/1, module Board; mynos-hhmr.12, doc/decisions/agents.md),
   registered as "board". Other machines reach it through the IPC bridge
   ("pc/board").

     boardd.byte

   Tasks, results and notes; nobody assigns anything. Whoever fits an
   open task takes it (one taker) and holds it by a lease, renewed; a
   lease run out leaves the task open again, for another machine. The
   author and the taker of an item are named by the board: a machine
   whose key the bridge proved, by its name; this machine's programs, by
   this machine's name (/disk/ipc/name; "here" without one). A machine
   that proved no key may only read. A task needs a budget, no larger
   than its parent task's, and is at most Board.max_depth deep. Kept in
   memory (the latest 1000 items). *)

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("boardd: " ^ s ^ "\n")) fmt

type entry = {
  mutable item : Board.item;
  mutable lease : float;
  mutable renewed : float;
}

let lock = Mutex.create ()
let entries : (int, entry) Hashtbl.t = Hashtbl.create 64
let next = ref 1
let version = ref 0
let keep = 1000

let with_lock f = Mutex.protect lock f

let own_name =
  lazy (match In_channel.with_open_bin "/disk/ipc/name" In_channel.input_all with
      | n when String.trim n <> "" -> String.trim n
      | _ | exception Sys_error _ -> "here")

let who ?(write = true) (caller : Ipc.caller) =
  match Ipc.remote caller with
  | Some r -> r.Ipc.machine
  | None when Ipc.bridged caller ->
    if write then failwith "not_allowed: a machine that proved no key may only read the board"
    else "?"
  | None -> Lazy.force own_name

(* under the lock: an item changed *)
let touch e (f : Board.item -> Board.item) =
  incr version;
  e.item <- { (f e.item) with Board.version = !version }

let get id =
  match Hashtbl.find_opt entries id with
  | Some e -> e
  | None -> failwith (Printf.sprintf "not_found: no item #%d" id)

let rec depth id =
  match Hashtbl.find_opt entries id with
  | Some { item = { Board.kind = Board.Task; parent; _ }; _ } when parent > 0 -> 1 + depth parent
  | _ -> 0

let add (it : Board.item) =
  incr version;
  let it = { it with Board.id = !next; version = !version } in
  incr next;
  Hashtbl.replace entries it.id { item = it; lease = 0.; renewed = 0. };
  (* the oldest ended items go first *)
  if Hashtbl.length entries > keep then begin
    let ended = Hashtbl.fold (fun id e acc ->
        if e.item.state = Board.Open || e.item.state = Board.Taken then acc else id :: acc)
        entries [] in
    let excess = Hashtbl.length entries - keep in
    List.iteri (fun i id -> if i < excess then Hashtbl.remove entries id) (List.sort compare ended)
  end;
  it.id

let post caller (p : Board.post) =
  let author = who caller in
  with_lock (fun () ->
      let parent = if p.p_parent > 0 then Some (get p.p_parent) else None in
      match p.p_kind with
      | Board.Result -> failwith "a result is posted by finish"
      | Board.Note ->
        add { Board.id = 0; kind = Note; parent = p.p_parent; author; text = p.p_text; sees = false;
              budget = 0; state = Done; taker = ""; tokens = 0; version = 0 }
      | Board.Task ->
        if p.p_budget <= 0 then failwith "a task needs a budget (tokens)";
        (match parent with
         | Some { item = { kind = Board.Task; budget; _ }; _ } when p.p_budget > budget ->
           failwith (Printf.sprintf "not_allowed: a part's budget (%d) larger than its task's (%d)"
                       p.p_budget budget)
         | _ -> ());
        if p.p_parent > 0 && 1 + depth p.p_parent > Board.max_depth then
          failwith (Printf.sprintf "not_allowed: a task more than %d deep" Board.max_depth);
        let id = add { Board.id = 0; kind = Task; parent = p.p_parent; author; text = p.p_text;
                       sees = p.p_sees; budget = p.p_budget; state = Open; taker = ""; tokens = 0;
                       version = 0 } in
        log "task #%d, by %s, %d tokens" id author p.p_budget;
        id)

let changed since =
  with_lock (fun () ->
      let l = Hashtbl.fold (fun _ e acc -> if e.item.version > since then e.item :: acc else acc)
          entries [] in
      (List.sort (fun (a : Board.item) b -> compare a.id b.id) l, !version))

let rec changes since timeout =
  match changed since with
  | [], _ when timeout > 0. -> Thread.delay 0.2; changes since (timeout -. 0.2)
  | r -> r

(* under the lock; [me]: who caller, asked before (it may ask the bridge) *)
let taken_by me id =
  let e = get id in
  if e.item.state <> Board.Taken || e.item.taker <> me then
    failwith (Printf.sprintf "not_allowed: task #%d is not taken by %s" id me);
  e

let take caller id lease =
  let me = who caller in
  with_lock (fun () ->
      let e = get id in
      if e.item.kind <> Board.Task || e.item.state <> Board.Open then
        failwith (Printf.sprintf "not_open: task #%d is %s" id (Board.state_name e.item.state));
      e.lease <- Float.max 5. lease;
      e.renewed <- Mynos.uptime ();
      touch e (fun it -> { it with state = Taken; taker = me }));
  log "task #%d taken by %s" id me

let finish caller id text failed tokens =
  let me = who caller in
  with_lock (fun () ->
      let e = taken_by me id in
      touch e (fun it -> { it with state = (if failed then Failed else Done); tokens });
      let r = add { Board.id = 0; kind = Result; parent = id; author = e.item.taker; text;
                    sees = false; budget = 0; state = Done; taker = ""; tokens; version = 0 } in
      log "task #%d %s by %s (%d tokens)" id (if failed then "failed" else "done") e.item.taker tokens;
      r)

let stop () =
  let n = with_lock (fun () ->
      Hashtbl.fold (fun _ e n ->
          if e.item.kind = Board.Task && (e.item.state = Open || e.item.state = Taken) then
            (touch e (fun it -> { it with state = Dropped }); n + 1)
          else n) entries 0) in
  log "stop everything: %d task(s) dropped" n;
  n

(* the leases: a taker gone silent leaves its task open again *)
let rec leases () =
  Thread.delay 1.;
  let now = Mynos.uptime () in
  with_lock (fun () ->
      Hashtbl.iter (fun _ e ->
          if e.item.state = Board.Taken && now -. e.renewed > e.lease then begin
            log "task #%d: %s's lease ran out, open again" e.item.id e.item.taker;
            touch e (fun it -> { it with state = Open; taker = "" })
          end) entries);
  leases ()

let () =
  ignore (Thread.create leases ());
  log "service board";
  Board.serve ~spawn:(fun f -> ignore (Thread.create f ())) "board"
    { Board.handle = fun (type a) caller (r : a Board.request) : a ->
          match r with
          | Board.Post p -> post caller p
          | Board.Changes (since, timeout) -> changes since (Float.min timeout 60.)
          | Board.Item id -> with_lock (fun () -> (get id).item)
          | Board.Take (id, lease) -> take caller id lease
          | Board.Renew id ->
            let me = who caller in
            with_lock (fun () -> (taken_by me id).renewed <- Mynos.uptime ())
          | Board.Finish (id, text, failed, tokens) -> finish caller id text failed tokens
          | Board.Release id ->
            let me = who caller in
            with_lock (fun () ->
                let e = taken_by me id in
                touch e (fun it -> { it with state = Open; taker = "" }))
          | Board.Stop () -> ignore (who caller); stop () }
