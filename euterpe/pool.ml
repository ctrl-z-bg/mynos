(* Euterpe's workers (mynos-dchy.32): domains that run a batch of tasks
   side by side, the caller one of them; a task taken by whoever is free
   (tracks cost unevenly). One batch at a time: a second caller (an export
   while playing, a task's own batch) runs its tasks alone, as before.
   Waiting workers spin a little before sleeping: a block's batch comes
   every few milliseconds, and a sleeping domain's waking can cost more.
   EUTERPE_DOMAINS=N sets how many domains (1: none, all in the caller). *)

let size =
  let n = match Option.bind (Sys.getenv_opt "EUTERPE_DOMAINS") int_of_string_opt with
    | Some n when n >= 1 -> n
    | _ -> Domain.recommended_domain_count () in
  max 1 (min 8 n)

(* each domain's minor heap: 32k words (256 KB, within a core's own cache).
   The mix allocates fast (floats boxed in the effects); with the default
   (2 MB a domain) four domains thrashed the Pi 5's caches and mixed slower
   than one (16 tracks: 1.25x real time against 1.82x); with 32k, 4.17x
   against 1.92x (doc/decisions/daw.md, Parallel). Set in every domain of
   Euterpe's (and harmless where it is already so). *)
let minor_words = 32768
let small_heap () =
  let g = Gc.get () in
  if g.Gc.minor_heap_size <> minor_words then Gc.set { g with Gc.minor_heap_size = minor_words }

type batch = { tasks : (unit -> unit) array; next : int Atomic.t; left : int Atomic.t; mutable error : exn option }

let lock = Mutex.create ()
let wake = Condition.create ()
let finished = Condition.create ()
let gen = Atomic.make 0                 (* batches given so far *)
let current : batch option Atomic.t = Atomic.make None
let busy = Mutex.create ()
let on = Atomic.make true               (* (off: every batch in its caller; the tests compare) *)
let started = ref false
let spins = 20000                       (* (some 50 to 200 microseconds) *)

let work b =
  let rec go () =
    let i = Atomic.fetch_and_add b.next 1 in
    if i < Array.length b.tasks then begin
      (try b.tasks.(i) () with e -> b.error <- Some e);
      if Atomic.fetch_and_add b.left (-1) = 1 then Mutex.protect lock (fun () -> Condition.broadcast finished);
      go ()
    end in
  go ()

(* (a worker spins only while batches come close together: an export's,
   automation's 64-frame blocks; playing's come every 43 ms, and spinning
   for them cost a Pi 5 ~5% of a core for nothing, mynos-dchy.39: after a
   spin that found no batch, the next is short, then it sleeps) *)
let cold_spins = 200
let caller_spin = ref spins

let worker () =
  small_heap ();
  let seen = ref (Atomic.get gen) in
  let spin = ref spins in
  while true do
    let k = ref 0 in
    while Atomic.get gen = !seen && !k < !spin do Domain.cpu_relax (); incr k done;
    spin := (if Atomic.get gen <> !seen then spins else cold_spins);
    if Atomic.get gen = !seen then
      Mutex.protect lock (fun () -> while Atomic.get gen = !seen do Condition.wait wake lock done);
    seen := Atomic.get gen;
    match Atomic.get current with Some b -> work b | None -> ()
  done

let run (tasks : (unit -> unit) array) =
  let n = Array.length tasks in
  if size = 1 || n <= 1 || not (Atomic.get on) || not (Mutex.try_lock busy) then Array.iter (fun f -> f ()) tasks
  else
    Fun.protect ~finally:(fun () -> Mutex.unlock busy) (fun () ->
        if not !started then begin
          started := true;
          for _ = 2 to size do ignore (Domain.spawn worker) done
        end;
        let b = { tasks; next = Atomic.make 0; left = Atomic.make n; error = None } in
        Atomic.set current (Some b);
        Mutex.protect lock (fun () -> Atomic.incr gen; Condition.broadcast wake);
        work b;
        let k = ref 0 in
        while Atomic.get b.left > 0 && !k < !caller_spin do Domain.cpu_relax (); incr k done;
        (* (the caller's wait as the workers': long while it pays) *)
        caller_spin := (if Atomic.get b.left = 0 then spins else cold_spins);
        if Atomic.get b.left > 0 then
          Mutex.protect lock (fun () -> while Atomic.get b.left > 0 do Condition.wait finished lock done);
        Atomic.set current None;
        match b.error with Some e -> raise e | None -> ())
