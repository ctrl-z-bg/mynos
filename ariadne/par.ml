(* Ariadne's worker domains (mynos-3a9g.70): pure work shared out over the
   processors. A few domains, started at the first batch and kept; a batch
   of tasks is taken by them and by its caller, task by task, and its
   caller waits for the last (its systhread asleep: the main domain's other
   threads run meanwhile).

   Tasks must not touch what another task or thread may change: they run
   at the same time, in other domains. Their results come back in order;
   a task's exception is raised by [run] (the first task's, by index) once
   all have ended.

   How many: ARIADNE_DOMAINS (worker domains, 0: none, everything run by
   its caller), else the processors less two (one for the main domain,
   one for the services: jsd, fontd, imaged), at most 3. One or two
   processors: none (OCaml's domains, more than processors, wait for each
   other's minor collections: mynos-c6a). *)

type batch = {
  task : int -> unit;
  n : int;
  next : int Atomic.t;     (* the next task to take *)
  left : int Atomic.t;     (* tasks not yet ended *)
  bm : Mutex.t;
  bc : Condition.t;        (* the last task ended *)
}

let size = lazy (
  match Option.bind (Sys.getenv_opt "ARIADNE_DOMAINS") int_of_string_opt with
  | Some n -> max 0 n
  | None -> max 0 (min 3 (Domain.recommended_domain_count () - 2)))

(* everything run by its callers, for now (a check: the same work without
   the workers, to compare) *)
let sequential = ref false

let workers () = if !sequential then 0 else Lazy.force size

let lock = Mutex.create ()
let wake = Condition.create ()
let queue : batch Queue.t = Queue.create ()
let started = ref false

(* the tasks of [b] taken and run, until none is left to take *)
let rec take b =
  let i = Atomic.fetch_and_add b.next 1 in
  if i < b.n then begin
    b.task i;
    if Atomic.fetch_and_add b.left (-1) = 1 then Mutex.protect b.bm (fun () -> Condition.broadcast b.bc);
    take b
  end

let worker () =
  while true do
    let b = Mutex.protect lock (fun () ->
        while Queue.is_empty queue do Condition.wait wake lock done;
        Queue.peek queue) in
    take b;
    (* (all taken: out of the queue, by whoever sees it first) *)
    Mutex.protect lock (fun () -> if not (Queue.is_empty queue) && Queue.peek queue == b then ignore (Queue.pop queue))
  done

let start () =
  if not !started then begin
    started := true;
    for _ = 1 to workers () do ignore (Domain.spawn worker) done
  end

let run (tasks : (unit -> 'a) array) : 'a array =
  let n = Array.length tasks in
  if n <= 1 || workers () = 0 then Array.map (fun f -> f ()) tasks
  else begin
    let results = Array.make n None in
    let b = { task = (fun i -> results.(i) <- Some (try Ok (tasks.(i) ()) with e -> Error (e, Printexc.get_raw_backtrace ())));
              n; next = Atomic.make 0; left = Atomic.make n; bm = Mutex.create (); bc = Condition.create () } in
    Mutex.protect lock (fun () -> start (); Queue.push b queue; Condition.broadcast wake);
    take b;
    Mutex.protect b.bm (fun () -> while Atomic.get b.left > 0 do Condition.wait b.bc b.bm done);
    Array.map (function
        | Some (Ok v) -> v
        | Some (Error (e, bt)) -> Printexc.raise_with_backtrace e bt
        | None -> assert false) results
  end

let map f l = Array.to_list (run (Array.of_list (List.map (fun x () -> f x) l)))
