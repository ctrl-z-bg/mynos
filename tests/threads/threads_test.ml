(* OCaml's systhreads on MyNOS (mynos-09i): threads in one domain, Mutex,
   Condition, Event, Thread.delay; and a thread that waits in a MyNOS call
   (sleep, an IPC receive) while the others run: the stubs that block give
   the runtime lock up. Typed IPC's sessions (mynos-85zk.4): a service
   that serves each connection in a thread of its own. *)

(* a counting service, for the sessions: add to a total, the caller's pid,
   a request that fails *)
type _ request = Add : int -> int request | Who : int request | Fail : unit request

module Count = struct
  let id = "count/1"
  let summary = "A total, for the tests of typed IPC's sessions."
  let requests = Ipc.[
      request 0 "add" "Add to the total: the total." Wire.int Wire.int;
      request 1 "who" "The caller's pid, as the service saw it." Wire.unit Wire.int;
      request 2 "fail" "Fails." Wire.unit Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed
  let write_request (type a) w (r : a request) =
    match r with
    | Add n -> Wire.write w Wire.int 0; Wire.write w Wire.int n
    | Who -> Wire.write w Wire.int 1; Wire.write w Wire.unit ()
    | Fail -> Wire.write w Wire.int 2; Wire.write w Wire.unit ()
  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request (Add (Wire.read r Wire.int))
    | 1 -> Wire.read r Wire.unit; Request Who
    | 2 -> Wire.read r Wire.unit; Request Fail
    | n -> raise (Wire.Error (Printf.sprintf "count: unknown request %d" n))
  let reply : type a. a request -> a Wire.t = function
    | Add _ -> Wire.int | Who -> Wire.int | Fail -> Wire.unit
end

module C = Ipc.Make (Count)

let check what ok =
  Printf.printf "threads: %-46s %s\n%!" what (if ok then "ok" else "FAIL");
  ok

let () =
  let ok = ref true in
  let ( &&& ) r b = r := !r && b in
  (* a counter, three threads, a mutex *)
  let m = Mutex.create () and n = ref 0 in
  let worker () = for _ = 1 to 1000 do Mutex.lock m; incr n; Mutex.unlock m; Thread.yield () done in
  let ts = List.init 3 (fun _ -> Thread.create worker ()) in
  List.iter Thread.join ts;
  ok &&& check "three threads, a mutex: 3000" (!n = 3000);
  (* a condition: a producer and a consumer *)
  let c = Condition.create () and q = Queue.create () in
  let sum = ref 0 in
  let cons = Thread.create (fun () ->
      for _ = 1 to 10 do
        Mutex.lock m;
        while Queue.is_empty q do Condition.wait c m done;
        sum := !sum + Queue.pop q;
        Mutex.unlock m
      done) () in
  for i = 1 to 10 do
    Mutex.lock m; Queue.push i q; Condition.signal c; Mutex.unlock m;
    Thread.delay 0.01
  done;
  Thread.join cons;
  ok &&& check "a condition: producer and consumer (55)" (!sum = 55);
  (* Event: a synchronous channel *)
  let ch = Event.new_channel () in
  let t = Thread.create (fun () -> Event.sync (Event.send ch "over the channel")) () in
  let got = Event.sync (Event.receive ch) in
  Thread.join t;
  ok &&& check "Event: a message between threads" (got = "over the channel");
  (* Thread.delay *)
  let t0 = Mynos.uptime () in
  Thread.delay 0.2;
  ok &&& check "Thread.delay 0.2" (Mynos.uptime () -. t0 >= 0.18);
  (* a MyNOS call that waits must not stop the other threads: one sleeps
     (Mynos.sleep), one waits for a message that never comes (Mynos.recv
     with a timeout); meanwhile the main thread counts *)
  let count_while f =
    let busy = ref true and k = ref 0 in
    let t = Thread.create (fun () -> f (); busy := false) () in
    while !busy do incr k; Thread.yield () done;
    Thread.join t;
    !k in
  let k = count_while (fun () -> Mynos.sleep 0.3) in
  ok &&& check "Mynos.sleep lets the other threads run" (k > 100);
  let port = Mynos.alloc_port () in
  let k = count_while (fun () ->
      (* a channel to ourselves: connect in a thread, listen here *)
      let lt = Thread.create (fun () -> try ignore (Mynos.listen port) with _ -> ()) () in
      let chn = Mynos.connect port in
      (try ignore (Mynos.recv ~timeout:0.3 chn) with Mynos.Error _ -> ());
      Thread.join lt) in
  ok &&& check "Mynos connect, listen, recv let the others run" (k > 100);
  (* typed IPC's sessions: the service in a thread, each connection in a
     thread of its own (counted as they start and end) *)
  let total = ref 0 and started = ref 0 and ended = ref 0 in
  let spawn f = incr started; ignore (Thread.create (fun () -> f (); incr ended) ()) in
  ignore (Thread.create (fun () ->
      C.serve_sessions ~spawn "count-test" { C.handle = fun (type a) caller (r : a request) : a ->
          match r with
          | Add n -> total := !total + n; !total
          | Who -> caller.Ipc.pid
          | Fail -> failwith "as asked" }) ());
  Thread.delay 0.1;
  let c = C.connect "count-test" in
  let s = C.open_session c in
  let a = C.session_call s (Add 1) in
  let b = C.session_call s (Add 2) in
  let d = C.session_call s (Add 3) in
  ok &&& check "session: three calls, one channel" (a = 1 && b = 3 && d = 6 && !started = 1);
  ok &&& check "session: the caller, as the kernel says" (C.session_call s Who = Mynos.getpid ());
  let failed = match C.session_call s Fail with () -> false | exception Ipc.Remote_error (_, m) -> m = "as asked" in
  ok &&& check "session: an error reply, the session goes on"
    (failed && C.session_call s (Add 4) = 10 && !started = 1);
  ok &&& check "session: a call's client served too" (C.call c (Add 5) = 15 && !started = 2);
  C.close_session s;
  let rec wait_ended n tries = if !ended >= n || tries = 0 then !ended >= n else (Thread.delay 0.05; wait_ended n (tries - 1)) in
  ok &&& check "session: closed, its thread ends" (wait_ended 2 40);
  ok &&& check "session: a call after close opens another"
    (C.session_call s (Add 6) = 21 && !started = 3);
  C.close_session s;
  (* each thread's processor time and name (mynos-85zk.5): one spins about
     300 ms, one sleeps as long; both listed while alive *)
  let finish = ref false and m2 = Mutex.create () and c2 = Condition.create () in
  let wait_finish () = Mutex.lock m2; while not !finish do Condition.wait c2 m2 done; Mutex.unlock m2 in
  let spun = ref false in
  let spinner = Thread.create (fun () ->
      Thread_info.set_name "spinner";
      let t0 = Mynos.uptime () and x = ref 0 in
      while Mynos.uptime () -. t0 < 0.3 do incr x done;
      spun := !x > 0;
      wait_finish ()) () in
  let sleeper = Thread.create (fun () ->
      Thread_info.set_name "sleeper"; Mynos.sleep 0.3; wait_finish ()) () in
  Thread.delay 0.5;
  let ts = Thread_info.of_process (Mynos.getpid ()) in
  let find n = List.find_opt (fun t -> t.Thread_info.name = n) ts in
  Mutex.lock m2; finish := true; Condition.broadcast c2; Mutex.unlock m2;
  Thread.join spinner; Thread.join sleeper;
  ok &&& check "threads named, as they named themselves"
    (find "spinner" <> None && find "sleeper" <> None);
  ok &&& check "the spinner's processor time (>= 150 ms)"
    (!spun && match find "spinner" with Some t -> t.cpu_ms >= 150 | None -> false);
  ok &&& check "the sleeper's (< 50 ms)"
    (match find "sleeper" with Some t -> t.cpu_ms < 50 | None -> false);
  print_endline (if !ok then "threads: all checks passed" else "threads: some checks failed")
